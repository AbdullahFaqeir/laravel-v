module model

import context
import time
import laravel.db
import laravel.meta

// Loading is what a read loads into the models it returns: relationships
// now, and counts and other aggregates of related models.
pub struct Loading {
mut:
	loads      []Load
	aggregates []AggregateLoad
}

// Constraint adds a constrained load's clauses to the query of the
// related models, and returns it with what to load into them.
pub type Constraint = fn (q db.Query) Constrained

// Constrained is the query of a constrained load's related models, and
// what to load into them.
pub struct Constrained {
pub:
	q       db.Query
	loading Loading
}

// Load is a relationship to load, by a dotted path such as comments.user,
// and the clauses for the last relationship's models.
struct Load {
	path  string
	query Constraint = unsafe { nil }
	// of names the model of a MorphTo relationship that query is for.
	of string
}

// Group is the loads of one relationship: its clauses, and the loads of
// its models.
struct Group {
	name string
mut:
	query  Constraint = unsafe { nil }
	nested []Load
	// typed are a MorphTo relationship's clauses for each of its models.
	typed map[string]Constraint
}

// groups gathers loads by their first relationship, so comments and
// comments.user load the comments once.
fn groups(loads []Load) []Group {
	mut out := []Group{}
	for l in loads {
		name := l.path.all_before('.')
		mut at := -1
		for i, g in out {
			if g.name == name {
				at = i
			}
		}
		if at < 0 {
			out << Group{
				name: name
			}
			at = out.len - 1
		}
		if l.path.contains('.') {
			out[at].nested << Load{
				path:  l.path.all_after_first('.')
				query: l.query
				of:    l.of
			}
		} else if l.query != unsafe { nil } && l.of != '' {
			out[at].typed[l.of] = l.query
		} else if l.query != unsafe { nil } {
			out[at].query = l.query
		}
	}
	return out
}

// with loads the relationships named into every model the query returns,
// with one query for each relationship, however many models there are:
//
//	posts := model.query[Post]().with(['user', 'comments']).get(r)!
//
// A dot loads a relationship of the related models: comments.user loads
// each post's comments, and each comment's user. A name that isn't one of
// the model's relationships is an error when the query runs.
pub fn (b Builder[T]) with(relations []string) Builder[T] {
	schema := schema_of[T]() or { return b.failed(err.msg()) }
	mut loads := b.loading.loads.clone()
	for relation in relations {
		schema.path(relation) or { return b.failed(err.msg()) }
		loads << Load{
			path: relation
		}
	}
	mut out := b.using(b.q)
	out.loading = Loading{
		loads:      loads
		aggregates: b.loading.aggregates
	}
	return out
}

// load loads relationships into a model you already have, in place of
// what its fields for them hold:
//
//	mut post := model.find[Post](r, r.path_value('post'))!
//	model.load(r, mut post, ['comments.user'])!
pub fn load[T](ctx context.Context, mut m T, relations []string) ! {
	mut models := [m]
	load_many(ctx, mut models, relations)!
	m = models[0]
}

// load_many loads relationships into every model of a list, with one
// query for each relationship.
pub fn load_many[T](ctx context.Context, mut models []T, relations []string) ! {
	schema := schema_of[T]()!
	mut loads := []Load{}
	for relation in relations {
		schema.path(relation)!
		loads << Load{
			path: relation
		}
	}
	load_models(ctx, mut models, Loading{
		loads: loads
	})!
}

// load_models loads what a read asked for into its models.
fn load_models[T](ctx context.Context, mut models []T, l Loading) ! {
	if models.len == 0 {
		return
	}
	// A join-row model's relationships are the model's it embeds.
	$for field in T.fields {
		$if field.is_embed {
			if holds_join_row[T]() {
				load_embedded(ctx, mut models, l, false, field.name, models[0].$(field.name))!
				return
			}
		}
	}
	for g in groups(l.loads) {
		load_relation(ctx, mut models, g)!
	}
	for a in l.aggregates {
		load_aggregate(ctx, mut models, a)!
	}
}

// load_relation reads the related models of every model in one query,
// loads their own relationships, and sets each model's field to its
// matches.
fn load_relation[T](ctx context.Context, mut models []T, g Group) ! {
	s := schema_of[T]()!
	r := s.relation(g.name)!
	if r.kind == .morph_to {
		load_morph(ctx, mut models, s, r, g)!
		return
	}
	target := r.related()!
	k := r.keys(s, target)!
	if k.local !in s.columns {
		return error('model: the ${r.name} relationship reads ${s.name}\'s ${k.local} column, but ${s.name} has no field for it')
	}

	// Each model's key, as text, and the distinct keys to look for.
	mut locals := []string{cap: models.len}
	mut held := []bool{cap: models.len}
	mut keys := []db.Value{}
	mut seen := map[string]bool{}
	for m in models {
		values := db.values_of(m)
		value := values[k.local] or { db.null }
		key, has_key := key_string(value)
		locals << key
		held << has_key
		if has_key && key !in seen {
			seen[key] = true
			keys << db.normalize(value)
		}
	}

	// Each row holds a related model and laravel_parent, the key that
	// matches it with its parents.
	mut rows := []db.Row{}
	mut nested := Loading{
		loads: g.nested
	}
	if keys.len > 0 {
		mut columns := r.selected(s, target)
		columns << k.remote + ' as laravel_parent'
		mut q := r.rows(s, target, keys)!.select(...columns).where_in(k.remote, keys).limit_per(k.remote)
		if g.query != unsafe { nil } {
			constrained := g.query(q)
			q = constrained.q
			mut loads := nested.loads.clone()
			loads << constrained.loading.loads
			nested = Loading{
				loads:      loads
				aggregates: constrained.loading.aggregates
			}
		}
		rows = q.rows(ctx)!
	}

	$for field in T.fields {
		if field.name == g.name {
			$if field.typ is $option {
				// The related models get their own relationships before
				// they're copied into their parents, so each relationship
				// is one query.
				found := materialize(ctx, models[0].$(field.name), rows, target.table,
					nested)!
				for i in 0 .. models.len {
					place(mut models[i].$(field.name), found, locals[i], held[i])
				}
			}
		}
	}
}

// materialize builds the related models of a relationship from their
// rows, by the key of the parent each belongs to: a list of models for a
// field of ?[]R, and a reference to the first for a field of ?&R.
fn materialize[B](ctx context.Context, _ ?B, rows []db.Row, table string, nested Loading) !map[string]B {
	holder := []B{len: 1}
	$if B is $array {
		return many_by_parent(ctx, holder[0], rows, table, nested)
	} $else $if B is $pointer {
		return one_by_parent(ctx, holder[0], rows, table, nested)
	}
	return map[string]B{}
}

fn many_by_parent[R](ctx context.Context, _ []R, rows []db.Row, table string, nested Loading) !map[string][]R {
	mut out := map[string][]R{}
	$if R is $struct {
		$if R !is time.Time {
			found, parents := read_related[R](ctx, rows, table, nested)!
			for i, one in found {
				out[parents[i]] << one
			}
		}
	}
	return out
}

fn one_by_parent[R](ctx context.Context, _ &R, rows []db.Row, table string, nested Loading) !map[string]&R {
	mut out := map[string]&R{}
	$if R is $struct {
		$if R !is time.Time {
			found, parents := read_related[R](ctx, rows, table, nested)!
			for i in 0 .. found.len {
				if parents[i] !in out {
					// Parents that share a related model share this one.
					out[parents[i]] = unsafe { &found[i] }
				}
			}
		}
	}
	return out
}

// read_related reads rows as models of R, loads their own relationships,
// and returns them with the parent key of each.
fn read_related[R](ctx context.Context, rows []db.Row, table string, nested Loading) !([]R, []string) {
	mut found := []R{cap: rows.len}
	mut parents := []string{cap: rows.len}
	source := db.Source{
		table:        table
		every_column: true
	}
	for row in rows {
		found << fill_model[R](row, source)!
		parent, _ := key_string(row.get('laravel_parent') or { db.null })
		parents << parent
	}
	load_models[R](ctx, mut found, nested)!
	return found, parents
}

// place sets a model's relationship field to its matches: for a list,
// the models found, or an empty list, and for a reference, the model
// found, or none.
fn place[B](mut dest ?B, found map[string]B, key string, held bool) {
	$if B is $array {
		if held {
			if matched := found[key] {
				dest = matched
				return
			}
		}
		holder := []B{len: 1}
		dest = holder[0]
	} $else $if B is $pointer {
		if held {
			if matched := found[key] {
				dest = matched
				return
			}
		}
		dest = none
	}
}

// Pages reads a model query's rows a page at a time, and loads each
// page's relationships: see chunk_by_id.
pub struct Pages[T] {
mut:
	ctx     context.Context
	rows    db.RowPages
	source  db.Source
	loading Loading
}

// next returns the next page, or an empty list once every page has been
// read.
pub fn (mut p Pages[T]) next() ![]T {
	rows := p.rows.next()!
	mut models := []T{cap: rows.len}
	for row in rows {
		models << fill_model[T](row, p.source)!
	}
	load_models(p.ctx, mut models, p.loading)!
	return models
}

// Lazy reads a model query's rows one at a time, a page behind the
// scenes: see lazy_by_id.
pub struct Lazy[T] {
mut:
	pages Pages[T]
	page  []T
	at    int
pub mut:
	// row is the model that the last call of next read.
	row T
}

// next reads the next model into row, and reports whether there was one.
pub fn (mut l Lazy[T]) next() !bool {
	if l.at >= l.page.len {
		l.page = l.pages.next()!
		l.at = 0
		if l.page.len == 0 {
			return false
		}
	}
	l.row = l.page[l.at]
	l.at++
	return true
}

// load_missing loads the relationships named whose fields don't hold a
// value yet, and keeps the ones that do, without a query for them:
//
//	model.load_missing(r, mut post, ['user', 'comments.user'])!
//
// A dot loads the nested relationship into every related model whose
// field for it is empty, even when the first relationship was held. A
// BelongsTo or HasOne relationship that found no model is empty too, so
// load_missing reads it again.
pub fn load_missing[T](ctx context.Context, mut m T, relations []string) ! {
	mut models := [m]
	load_many_missing(ctx, mut models, relations)!
	m = models[0]
}

// load_many_missing loads the missing relationships of every model of a
// list, with one query for each relationship, for the models that need
// it.
pub fn load_many_missing[T](ctx context.Context, mut models []T, relations []string) ! {
	schema := schema_of[T]()!
	mut loads := []Load{}
	for relation in relations {
		schema.path(relation)!
		loads << Load{
			path: relation
		}
	}
	load_missing_models(ctx, mut models, loads)!
}

fn load_missing_models[T](ctx context.Context, mut models []T, loads []Load) ! {
	if models.len == 0 {
		return
	}
	$for field in T.fields {
		$if field.is_embed {
			if holds_join_row[T]() {
				load_embedded(ctx, mut models, Loading{
					loads: loads
				}, true, field.name, models[0].$(field.name))!
				return
			}
		}
	}
	for g in groups(loads) {
		mut found := false
		$for field in T.fields {
			$if field.typ is $option {
				if field.name == g.name {
					found = true
					missing_relation(ctx, mut models, g, models[0].$(field.name))!
				}
			}
		}
		if !found {
			s := schema_of[T]()!
			s.relation(g.name)!
		}
	}
}

// is_held reports whether an optional field holds a value.
fn is_held[B](value ?B) bool {
	if _ := value {
		return true
	}
	return false
}

// field_of returns a pointer to a model's optional field called name,
// whose type is ?B: the field a relationship's name and sample came from.
fn field_of[T, B](m &T, name string, _ ?B) &?B {
	$for field in T.fields {
		$if field.typ is $option {
			if field.name == name {
				return unsafe { &?B(voidptr(&m.$(field.name))) }
			}
		}
	}
	panic('model: ${name_of[T]()} has no field ${name}')
}

// missing_relation loads a relationship into the models whose field for
// it is empty, then its nested relationships into every related model.
fn missing_relation[T, B](ctx context.Context, mut models []T, g Group, sample ?B) ! {
	mut missing := []int{}
	for i in 0 .. models.len {
		if !is_held(*field_of(&models[i], g.name, sample)) {
			missing << i
		}
	}
	if missing.len > 0 {
		mut subset := []T{cap: missing.len}
		for i in missing {
			subset << models[i]
		}
		load_relation(ctx, mut subset, Group{
			name: g.name
		})!
		for j, i in missing {
			mut dest := field_of(&models[i], g.name, sample)
			unsafe {
				*dest = *field_of(&subset[j], g.name, sample)
			}
		}
	}
	if g.nested.len > 0 {
		holder := []B{len: 1}
		$if B is $array {
			nested_missing_many(ctx, mut models, g, holder[0])!
		} $else $if B is $pointer {
			nested_missing_one(ctx, mut models, g, holder[0])!
		}
	}
}

// nested_missing_many loads the nested relationships of a list
// relationship's models, held by every model, in one query each.
fn nested_missing_many[T, R](ctx context.Context, mut models []T, g Group, _ []R) ! {
	$if R is $struct {
		$if R !is time.Time {
			sample := ?[]R(none)
			mut flat := []R{}
			mut counts := []int{cap: models.len}
			for i in 0 .. models.len {
				if list := *field_of(&models[i], g.name, sample) {
					flat << list
					counts << list.len
				} else {
					counts << -1
				}
			}
			load_missing_models[R](ctx, mut flat, g.nested)!
			mut at := 0
			for i in 0 .. models.len {
				if counts[i] < 0 {
					continue
				}
				mut dest := field_of(&models[i], g.name, sample)
				unsafe {
					*dest = flat[at..at + counts[i]].clone()
				}
				at += counts[i]
			}
		}
	}
}

// nested_missing_one loads the nested relationships of a single-model
// relationship's models, held by every model, in one query each.
fn nested_missing_one[T, R](ctx context.Context, mut models []T, g Group, _ &R) ! {
	$if R is $struct {
		$if R !is time.Time {
			sample := ?&R(none)
			mut flat := []R{}
			mut owners := []int{}
			for i in 0 .. models.len {
				if one := *field_of(&models[i], g.name, sample) {
					flat << *one
					owners << i
				}
			}
			load_missing_models[R](ctx, mut flat, g.nested)!
			for k, i in owners {
				mut dest := field_of(&models[i], g.name, sample)
				unsafe {
					*dest = &flat[k]
				}
			}
		}
	}
}

// read_set builds models from a query's rows. A result without rows is
// still checked against T's fields, as db's reads check it.
fn read_set[T](set db.RowSet, source db.Source) ![]T {
	if set.rows.len == 0 {
		db.check_fields[T](set.columns, source)!
	}
	mut models := []T{cap: set.rows.len}
	for row in set.rows {
		models << fill_model[T](row, source)!
	}
	return models
}

// fill_model builds a model from a row, with its join row when it holds
// one.
fn fill_model[T](row db.Row, source db.Source) !T {
	mut m := db.fill[T](row, source)!
	if row.columns.any(it.starts_with(join_prefix)) {
		fill_join(mut m, row)!
	}
	return m
}

// join_prefix starts the names a query gives the join row's columns.
const join_prefix = 'laravel_join_'

fn fill_join[T](mut m T, row db.Row) ! {
	$for field in T.fields {
		$if field.typ is $option {
		} $else $if field.typ is $struct {
			$if field.typ !is time.Time {
				if meta.has(field.attrs, 'Join') {
					m.$(field.name) = join_value(m.$(field.name), row)!
				}
			}
		}
	}
}

// join_value reads a join row from the columns a query named for it.
//
// V instantiates it for each struct-like field type that fill_join's
// comptime loop meets, an option of a model in another module among them
// (a relationship such as `user ?&models.User`), where it is never called.
// Such a J has no zero value to fill, so it fails instead of compiling
// db.fill for it.
fn join_value[J](_ J, row db.Row) !J {
	$if J is $option {
		return error('model: a join row can\'t be an option')
	} $else {
		return join_row[J](row)
	}
}

fn join_row[J](row db.Row) !J {
	mut columns := []string{}
	mut values := []db.Value{}
	for i, column in row.columns {
		if column.starts_with(join_prefix) {
			columns << column[join_prefix.len..]
			values << row.values[i]
		}
	}
	return db.fill[J](db.Row{
		columns: columns
		values:  values
		ctx:     row.ctx
	}, db.Source{
		table:        'the join row'
		every_column: true
	})
}

// holds_join_row reports whether T holds a model with its join row.
fn holds_join_row[T]() bool {
	holder := []T{len: 1}
	join_field, _ := join_row_of(holder[0])
	return join_field != ''
}

// embedded_of returns a pointer to a model's embedded struct called name,
// whose type is E.
fn embedded_of[T, E](m &T, name string, _ E) &E {
	$for field in T.fields {
		$if field.is_embed {
			if field.name == name {
				return unsafe { &E(voidptr(&m.$(field.name))) }
			}
		}
	}
	panic('model: ${name_of[T]()} embeds no ${name}')
}

// load_embedded loads relationships into the models that join-row models
// embed, and puts them back.
fn load_embedded[T, E](ctx context.Context, mut models []T, l Loading, missing bool, name string, sample E) ! {
	$if E is $struct {
		$if E !is time.Time {
			mut inner := []E{cap: models.len}
			for i in 0 .. models.len {
				inner << *embedded_of(&models[i], name, sample)
			}
			if missing {
				load_missing_models[E](ctx, mut inner, l.loads)!
			} else {
				load_models[E](ctx, mut inner, l)!
			}
			for i in 0 .. models.len {
				mut dest := embedded_of(&models[i], name, sample)
				unsafe {
					*dest = inner[i]
				}
			}
		}
	}
}
