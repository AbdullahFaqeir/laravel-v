module model

import context
import time
import laravel.db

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
}

// Group is the loads of one relationship: its clauses, and the loads of
// its models.
struct Group {
	name string
mut:
	query  Constraint = unsafe { nil }
	nested []Load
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
			}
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
		return error('model: ${s.name}.${r.name} is a MorphTo relationship, which this version can\'t load yet')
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
		found << db.fill[R](row, source)!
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
		models << db.fill[T](row, p.source)!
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
