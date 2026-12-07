module model

import sync
import time
import laravel.db
import laravel.meta
import laravel.str

// Kind is the kind of a relationship.
pub enum Kind {
	belongs_to
	has_one
	has_many
	belongs_to_many
	morph_to
	morph_one
	morph_many
	morph_to_many
	morphed_by_many
	has_one_through
	has_many_through
}

// marks are the attributes that declare each kind of relationship.
const marks = {
	'BelongsTo':      Kind.belongs_to
	'HasOne':         Kind.has_one
	'HasMany':        Kind.has_many
	'BelongsToMany':  Kind.belongs_to_many
	'MorphTo':        Kind.morph_to
	'MorphOne':       Kind.morph_one
	'MorphMany':      Kind.morph_many
	'MorphToMany':    Kind.morph_to_many
	'MorphedByMany':  Kind.morphed_by_many
	'HasOneThrough':  Kind.has_one_through
	'HasManyThrough': Kind.has_many_through
}

// mark_options are the options each kind's attribute takes, as in
// @[laravel.model.BelongsTo(foreign_key: 'author_id')].
const mark_options = {
	'BelongsTo':      ['foreign_key', 'owner_key', 'scope']
	'HasOne':         ['foreign_key', 'local_key', 'of_many', 'scope']
	'HasMany':        ['foreign_key', 'local_key', 'scope']
	'BelongsToMany':  ['table', 'parent_column', 'related_column', 'scope']
	'MorphTo':        []string{}
	'MorphOne':       ['name', 'local_key', 'of_many', 'scope']
	'MorphMany':      ['name', 'local_key', 'scope']
	'MorphToMany':    ['name', 'table', 'related_column', 'scope']
	'MorphedByMany':  ['name', 'table', 'parent_column', 'scope']
	'HasOneThrough':  ['through', 'of_many', 'scope']
	'HasManyThrough': ['through', 'scope']
}

// mark returns the attribute that declares a kind of relationship.
pub fn (k Kind) mark() string {
	for name, kind in marks {
		if kind == k {
			return name
		}
	}
	return ''
}

// to_many reports whether the kind holds a list of models.
fn (k Kind) to_many() bool {
	return k in [.has_many, .belongs_to_many, .morph_many, .morph_to_many, .morphed_by_many,
		.has_many_through]
}

// joined reports whether the kind links its models through a join table.
fn (k Kind) joined() bool {
	return k in [.belongs_to_many, .morph_to_many, .morphed_by_many]
}

// is_through reports whether the kind reaches its models through another
// model.
fn (k Kind) is_through() bool {
	return k in [.has_one_through, .has_many_through]
}

// Schema is what the model package knows of a model's type: its table,
// its columns and its relationships. Code that has no type to work with,
// such as the query of a relationship's rows, reads it.
@[heap]
pub struct Schema {
pub:
	name      string
	table     string
	key       string
	columns   []string
	relations []&Relation
	// scopes adds the clauses of one of the model's named scopes to a
	// query of its table, or returns none for a name it doesn't have. It
	// is nil for a model without a scope method.
	scopes ScopeSource = unsafe { nil } @[skip]
	// holder is the name of a type that holds a model with its join row,
	// such as ArticleTag for a Tag, whose schema this is; and join_columns
	// are the join row's columns. Both are empty for a model.
	holder       string
	join_columns []string
	// morph is the name that a polymorphic relationship's type column
	// holds for this model: see morph_name.
	morph string
	// route_key is the column a route parameter finds the model by.
	route_key string
}

// shown is the name of the type a schema describes, for a message.
fn (s &Schema) shown() string {
	return if s.holder != '' { s.holder } else { s.name }
}

// ScopeSource adds a model's named scope to a query of its rows.
pub type ScopeSource = fn (name string, q db.Query) ?db.Query

// Scoped is a model that names scopes for the relationships that read
// it, such as `popular ?[]Article @[laravel.model.HasMany(scope: 'popular')]`:
//
//	fn (a Article) scope(name string, q model.Builder[Article]) ?model.Builder[Article] {
//		return match name {
//			'popular' { q.where('votes', '>', 20) }
//			else { none }
//		}
//	}
pub interface Scoped[T] {
	scope(name string, q Builder[T]) ?Builder[T]
}

// scope_source returns the function that applies T's named scopes, or nil
// when T has none.
fn scope_source[T]() ScopeSource {
	$if T is Scoped[T] {
		return fn [T](name string, q db.Query) ?db.Query {
			holder := []T{len: 1}
			holder[0].scope(name, Builder[T]{
				q: q
			}) or { return none }
			// The scope's conditions go in parentheses, so an `or` among
			// them can't reach past the relationship's own.
			return q.scope(fn [name, holder] [T](inner db.Query) db.Query {
				built := holder[0].scope(name, Builder[T]{
					q: inner
				}) or { return inner }
				return built.q
			})
		}
	}
	return ScopeSource(unsafe { nil })
}

// AggregateField is a field that holds an aggregate of a relationship's
// rows, as `articles_count int @[laravel.model.WithCount]` does: the
// function, the related model's column, which count and exists have none
// of, and the field's name.
pub struct AggregateField {
pub:
	function string
	column   string
	field    string
}

// aggregate_marks are the attributes of aggregate fields, with the
// function each fills its field with.
const aggregate_marks = {
	'WithCount':  'count'
	'WithSum':    'sum'
	'WithAvg':    'avg'
	'WithMin':    'min'
	'WithMax':    'max'
	'WithExists': 'exists'
}

// aggregate_kinds says what kind of field each function fills.
const aggregate_kinds = {
	'count':  'an integer'
	'sum':    'a number'
	'avg':    'a float'
	'min':    'a value'
	'max':    'a value'
	'exists': 'a bool'
}

// Tagged is an aggregate field as its attribute declares it, before its
// relationship is found.
struct Tagged {
	mark     string
	function string
	of       string
	field    string
	kind     string // integer, float, bool, string or other
}

// SchemaSource returns a model's schema. A relationship holds the one of
// its related model, and calls it when it is used: reading it while
// reading the model's own could go round for ever, as a post's user has
// posts.
pub type SchemaSource = fn () !&Schema

// OfMany is the related row that a relationship's of_many option picks:
// the one with the largest value of column, or with desc false the
// smallest, with ties broken by the key in the same direction. An empty
// column picks by the key.
pub struct OfMany {
pub:
	column string
	desc   bool
}

// Relation is a relationship field of a model, which an attribute
// declares, such as `comments ?[]Comment @[laravel.model.HasMany]`. It
// isn't a column. Its name is the field's name.
@[heap]
pub struct Relation {
pub:
	name  string
	kind  Kind
	owner string // the name of the model whose field this is
	// The attribute's options. An empty one takes its default when the
	// relationship is used, since some defaults need the related model.
	foreign_key    string
	owner_key      string
	local_key      string
	table          string
	parent_column  string
	related_column string
	// morph is a polymorphic relationship's name option.
	morph string
	// scope names the related model's scope that keeps the related rows
	// the relationship holds, or is empty.
	scope   string
	of_many ?OfMany
	// through is a through relationship's two relationships: this model's
	// to the model in between, then that model's to the related model.
	through []string
	related SchemaSource = unsafe { nil } @[skip]
	// variants are the models a MorphTo relationship's sum type holds,
	// and morph_type is the sum type's name.
	variants   []Variant
	morph_type string
pub mut:
	// aggregates are the fields that with_count, with_sum, with_avg,
	// with_min, with_max and with_exists fill.
	aggregates []AggregateField
}

// schema_of reads T's fields. A mistake in a relationship's declaration
// is an error that says how to fix it.
pub fn schema_of[T]() !&Schema {
	key := typeof[T]().idx
	mut cache := unsafe { schemas }
	cache.mu.rlock()
	if known := cache.by_type[key] {
		cache.mu.runlock()
		return known
	}
	cache.mu.runlock()
	built := build_schema[T]()!
	cache.mu.lock()
	cache.by_type[key] = built
	cache.mu.unlock()
	return built
}

// Schemas holds the schema of each model type, built once: a type's
// fields don't change while the program runs. A mistake isn't kept, so it
// is reported each time.
@[heap]
struct Schemas {
mut:
	mu      &sync.RwMutex = sync.new_rwmutex()
	by_type map[int]&Schema
}

const schemas = &Schemas{}

fn build_schema[T]() !&Schema {
	name := name_of[T]()
	holder := []T{len: 1}
	join_field, join_columns := join_row_of(holder[0])
	if join_field != '' {
		return joined_schema_of(holder[0], join_columns)
	}
	mut relations := []&Relation{}
	mut tagged := []Tagged{}
	collect_relations(holder[0], name, mut relations, mut tagged)!
	for a in tagged {
		attach_aggregate(name, a, mut relations)!
	}
	columns := columns_of[T]()
	return &Schema{
		name:      name
		table:     table_of[T]()
		key:       key_column
		columns:   columns
		relations: relations
		scopes:    scope_source[T]()
		morph:     morph_name[T]()
		route_key: route_key_of[T](columns)!
	}
}

// A join-row model holds a related model with its row of the join table
// that links it to its parent, for a BelongsToMany relationship. It embeds
// the model and marks a struct of the join row's columns:
//
//	struct ArticleTag {
//		Tag
//		join Tagging @[laravel.model.Join]
//	}
//
//	struct Tagging {
//		pinned bool
//		note   ?string
//	}
//
// An article's field `taggings ?[]ArticleTag @[laravel.model.BelongsToMany]`
// then loads its tags with their join rows.

// join_row_of returns the name of a type's field marked Join and the join
// row's columns, or '' for a model.
fn join_row_of[T](m T) (string, []string) {
	$for field in T.fields {
		if meta.has(field.attrs, 'Join') {
			$if field.typ is $option {
			} $else $if field.typ is $struct {
				$if field.typ !is time.Time {
					return field.name, join_columns_of(m.$(field.name))
				}
			}
			return field.name, []string{}
		}
	}
	return '', []string{}
}

fn join_columns_of[J](_ J) []string {
	return db.columns_of[J]().map(it.name)
}

// joined_schema_of returns the schema of the model a join-row model
// embeds, with its join row's columns.
fn joined_schema_of[T](m T, columns []string) !&Schema {
	$for field in T.fields {
		$if field.is_embed {
			inner := embedded_schema(m.$(field.name))!
			return &Schema{
				...*inner
				holder:       name_of[T]()
				join_columns: columns
			}
		}
	}
	return error('model: ${name_of[T]()} holds a join row, so it embeds the model it joins, such as Tag, beside its field marked @[laravel.model.Join]')
}

fn embedded_schema[E](_ E) !&Schema {
	return schema_of[E]()
}

// join_holder_of returns the name of the type an optional field holds,
// when that type holds a join row, or ''.
fn join_holder_of[B](_ ?B) string {
	holder := []B{len: 1}
	$if B is $array {
		return join_holder_in(holder[0])
	} $else $if B is $pointer {
		return join_holder_at(holder[0])
	}
	return ''
}

fn join_holder_in[R](_ []R) string {
	$if R is $struct {
		$if R !is time.Time {
			holder := []R{len: 1}
			field, _ := join_row_of(holder[0])
			if field != '' {
				return name_of[R]()
			}
		}
	}
	return ''
}

fn join_holder_at[R](_ &R) string {
	$if R is $struct {
		$if R !is time.Time {
			holder := []R{len: 1}
			field, _ := join_row_of(holder[0])
			if field != '' {
				return name_of[R]()
			}
		}
	}
	return ''
}

// attach_aggregate gives an aggregate field to the relationship it reads.
fn attach_aggregate(owner string, a Tagged, mut relations []&Relation) ! {
	mut relation := a.of.all_before('.')
	mut column := if a.of.contains('.') { a.of.all_after_first('.') } else { '' }
	if a.function == 'count' {
		relation = a.field.all_before_last('_count')
		column = ''
		if !a.field.ends_with('_count') || relations.all(it.name != relation) {
			return error('model: ${owner}.${a.field} is a count, so its name is a relationship\'s followed by _count, such as comments_count for comments')
		}
	}
	mut at := -1
	for i, r in relations {
		if r.name == relation {
			at = i
		}
	}
	shown := if a.of == '' { a.mark } else { "${a.mark}(of: '${a.of}')" }
	if at < 0 || (a.function in ['count', 'exists']) != (column == '') {
		return error('model: ${owner}.${a.field} is marked @[laravel.model.${shown}], but an aggregate names a relationship and its model\'s column, as in WithSum(of: \'posts.votes\'), or a relationship alone for exists, as in WithExists(of: \'posts\')')
	}
	if relations[at].kind == .morph_to {
		if a.function == 'count' {
			return error('model: ${owner}.${a.field} counts a MorphTo relationship, which refers to one model, so it has no count: filter with has instead')
		}
		return error('model: ${owner}.${a.field} aggregates a MorphTo relationship, which refers to one model: filter with has instead')
	}
	fits := match a.function {
		'count' { a.kind == 'integer' }
		'sum' { a.kind in ['integer', 'float'] }
		'avg' { a.kind == 'float' }
		'exists' { a.kind == 'bool' }
		else { true }
	}
	if !fits {
		return error('model: ${owner}.${a.field} is marked @[laravel.model.${shown}], so it\'s ${aggregate_kinds[a.function]} or an optional one')
	}
	relations[at].aggregates << AggregateField{
		function: a.function
		column:   column
		field:    a.field
	}
}

// kind_of_value says what kind of value a field holds, for an aggregate.
fn kind_of_value[F](_ F) string {
	$if F is $int {
		return 'integer'
	} $else $if F is $float {
		return 'float'
	} $else $if F is bool {
		return 'bool'
	} $else $if F is string {
		return 'string'
	}
	return 'other'
}

fn kind_of_optional[B](_ ?B) string {
	holder := []B{len: 1}
	return kind_of_value(holder[0])
}

fn collect_relations[T](m T, owner string, mut relations []&Relation, mut tagged []Tagged) ! {
	$for field in T.fields {
		$if field.is_embed {
			collect_relations(m.$(field.name), owner, mut relations, mut tagged)!
		} $else {
			mark := mark_of(field.attrs)
			for aggregate, function in aggregate_marks {
				if meta.has(field.attrs, aggregate) {
					mut kind := ''
					$if field.typ is $option {
						kind = kind_of_optional(m.$(field.name))
					} $else {
						kind = kind_of_value(m.$(field.name))
					}
					tagged << Tagged{
						mark:     aggregate
						function: function
						of:       meta.value(field.attrs, aggregate, 'of') or { '' }
						field:    field.name
						kind:     kind
					}
				}
			}
			if mark != '' {
				kind := marks[mark]
				mut shape := 'other'
				mut source := SchemaSource(unsafe { nil })
				mut joined := ''
				mut variants := []Variant{}
				mut morph_type := ''
				$if field.typ is $option {
					shape, source = related_of(m.$(field.name))
					joined = join_holder_of(m.$(field.name))
					variants, morph_type = variants_of(m.$(field.name))
				}
				if joined != '' && !kind.joined() {
					return error('model: ${owner}.${field.name} is a ${mark} relationship, but ${joined} holds a join row, which only a BelongsToMany relationship has')
				}
				mut declared := declare(owner, field.name, mark, kind, field.attrs, shape,
					source)!
				if kind == .morph_to {
					declared = &Relation{
						...*declared
						variants:   variants
						morph_type: morph_type
					}
					check_variants(morph_type, variants)!
				}
				relations << declared
			}
		}
	}
}

// mark_of returns the relationship attribute among a field's, or ''.
fn mark_of(attrs []string) string {
	for mark, _ in marks {
		if meta.has(attrs, mark) {
			return mark
		}
	}
	return ''
}

// related_of says what an optional field holds, 'many' models for ?[]R
// and 'one' for ?&R, with the source of R's schema.
fn related_of[B](_ ?B) (string, SchemaSource) {
	holder := []B{len: 1}
	$if B is $array {
		source := source_of_list(holder[0])
		if source != unsafe { nil } {
			return 'many', source
		}
	} $else $if B is $pointer {
		source := source_of_reference(holder[0])
		if source != unsafe { nil } {
			return 'one', source
		}
	} $else $if B is $sumtype {
		return 'morph', SchemaSource(unsafe { nil })
	}
	return 'other', SchemaSource(unsafe { nil })
}

fn source_of_list[R](_ []R) SchemaSource {
	$if R is $struct {
		$if R !is time.Time {
			return fn [R]() !&Schema {
				return schema_of[R]()
			}
		}
	}
	return SchemaSource(unsafe { nil })
}

fn source_of_reference[R](_ &R) SchemaSource {
	$if R is $struct {
		$if R !is time.Time {
			return fn [R]() !&Schema {
				return schema_of[R]()
			}
		}
	}
	return SchemaSource(unsafe { nil })
}

// declare reads a relationship's attribute and checks it against the
// field it is on.
fn declare(owner string, name string, mark string, kind Kind, attrs []string, shape string, source SchemaSource) !&Relation {
	allowed := mark_options[mark]
	for option in meta.keys(attrs, mark) {
		if allowed.len == 0 {
			return error('model: ${owner}.${name}\'s attribute has the option ${option}, but a ${mark} relationship takes no options')
		}
		if option !in allowed || (meta.value(attrs, mark, option) or { '' }) == '' {
			return error('model: ${owner}.${name}\'s attribute has the option ${option}, but a ${mark} relationship takes ${allowed.join(', ')}, each with a value')
		}
	}
	if kind == .morph_to && shape != 'morph' {
		return error('model: ${owner}.${name} is a MorphTo relationship, so it\'s an optional sum type of the models it can hold, such as ?Commentable for `type Commentable = Post | Video`')
	}
	if kind != .morph_to {
		if kind.to_many() && shape != 'many' {
			return error('model: ${owner}.${name} is a ${mark} relationship, so it\'s an optional list of models, such as ?[]Comment')
		}
		if !kind.to_many() && shape != 'one' {
			return error('model: ${owner}.${name} is a ${mark} relationship, so it\'s an optional reference to a model, such as ?&User')
		}
	}
	morph := meta.value(attrs, mark, 'name') or { '' }
	if morph == '' && 'name' in allowed {
		return error('model: ${owner}.${name} is a ${mark} relationship, so its attribute names the MorphTo relationship or the join table\'s columns it reads, as in @[laravel.model.${mark}(name: \'commentable\')]')
	}
	through := (meta.value(attrs, mark, 'through') or { '' }).split('.').filter(it != '')
	if kind.is_through() && through.len != 2 {
		return error('model: ${owner}.${name} is a ${mark} relationship, so its attribute names this model\'s relationship to the model in between and that model\'s relationship to the related model, as in @[laravel.model.${mark}(through: \'environments.deployments\')]')
	}
	mut of_many := ?OfMany(none)
	if picked := meta.value(attrs, mark, 'of_many') {
		of_many = parse_of_many(owner, name, picked)!
	}
	return &Relation{
		name:           name
		kind:           kind
		owner:          owner
		foreign_key:    meta.value(attrs, mark, 'foreign_key') or { '' }
		owner_key:      meta.value(attrs, mark, 'owner_key') or { '' }
		local_key:      meta.value(attrs, mark, 'local_key') or { '' }
		table:          meta.value(attrs, mark, 'table') or { '' }
		parent_column:  meta.value(attrs, mark, 'parent_column') or { '' }
		related_column: meta.value(attrs, mark, 'related_column') or { '' }
		morph:          morph
		scope:          meta.value(attrs, mark, 'scope') or { '' }
		of_many:        of_many
		through:        through
		related:        source
	}
}

// parse_of_many reads an of_many option: latest or oldest, which pick by
// the key, or max:column or min:column.
fn parse_of_many(owner string, name string, value string) !OfMany {
	function := value.all_before(':')
	column := if value.contains(':') { value.all_after(':') } else { '' }
	if value == 'latest' {
		return OfMany{
			desc: true
		}
	}
	if value == 'oldest' {
		return OfMany{}
	}
	if function in ['max', 'min'] && column != '' {
		return OfMany{
			column: column
			desc:   function == 'max'
		}
	}
	return error('model: ${owner}.${name}\'s attribute has the option of_many: ${value}, but of_many is latest, oldest, max:column, or min:column')
}

// relation returns the relationship called name. A model that has none
// by that name is an error that names the ones it has, as a column's is.
pub fn (s &Schema) relation(name string) !&Relation {
	for r in s.relations {
		if r.name == name {
			return r
		}
	}
	if s.relations.len == 0 {
		return error('model: ${s.name} has no relationship "${name}": it has none, so mark a field such as `comments ?[]Comment @[laravel.model.HasMany]`')
	}
	return error('model: ${s.name} has no relationship "${name}": its relationships are ${s.relations.map(it.name).join(', ')}')
}

// path splits a dotted relationship name, such as comments.user, and
// checks each relationship, returning the last one. A MorphTo relationship
// reads a different model for each type, so it can only come last.
pub fn (s &Schema) path(name string) !([]string, &Relation) {
	segments := name.split('.')
	mut current := unsafe { s }
	mut last := &Relation(unsafe { nil })
	for i, segment in segments {
		last = current.relation(segment)!
		if last.kind == .morph_to && i < segments.len - 1 {
			return error('model: ${current.name}\'s ${segment} is a MorphTo relationship, so "${name}" can\'t load past it: load each model\'s relationships with model.with_query')
		}
		if last.kind != .morph_to {
			current = last.related()!
		}
	}
	return segments, last
}

// Keys are the columns that link a model's rows to a relationship's.
pub struct Keys {
pub:
	// local is the parent's column whose value finds the related rows.
	local string
	// remote is the column of the related query, qualified with its
	// table, that holds local's value. A BelongsToMany relationship's is
	// the join table's.
	remote string
}

fn either(first string, second string) string {
	return if first != '' { first } else { second }
}

// keys returns the columns that link the parent's rows to the related
// model's.
fn (r &Relation) keys(parent &Schema, target &Schema) !Keys {
	match r.kind {
		.belongs_to {
			return Keys{either(r.foreign_key, r.name + '_id'), target.table + '.' +
				either(r.owner_key, target.key)}
		}
		.has_one, .has_many {
			foreign := either(r.foreign_key, str.snake(parent.name) + '_id')
			return Keys{either(r.local_key, parent.key), target.table + '.' + foreign}
		}
		.has_one_through, .has_many_through {
			hops := r.hops(parent, target)!
			return hops.first.keys(parent, hops.between)
		}
		.morph_one, .morph_many {
			return Keys{either(r.local_key, parent.key), target.table + '.' + r.morph + '_id'}
		}
		else {
			return Keys{parent.key, r.join_table(parent, target) + '.' +
				r.parent_column_for(parent)}
		}
	}
}

// join_table returns a BelongsToMany relationship's join table: both
// models' names in snake case, in alphabetical order, joined by _. A
// polymorphic one's is its name made plural, such as taggables.
fn (r &Relation) join_table(parent &Schema, target &Schema) string {
	if r.table != '' {
		return r.table
	}
	if r.morph != '' {
		return str.plural(r.morph)
	}
	mut names := [str.snake(parent.name), str.snake(target.name)]
	names.sort()
	return names.join('_')
}

fn (r &Relation) parent_column_for(parent &Schema) string {
	if r.kind == .morph_to_many {
		return r.morph + '_id'
	}
	return either(r.parent_column, str.snake(parent.name) + '_id')
}

fn (r &Relation) related_column_for(target &Schema) string {
	if r.kind == .morphed_by_many {
		return r.morph + '_id'
	}
	return either(r.related_column, str.snake(target.name) + '_id')
}

// base starts a query of the related table. A query through a join table
// joins it, so its remote column is there to filter by.
fn (r &Relation) base(parent &Schema, target &Schema) !db.Query {
	if r.kind.is_through() {
		return r.through_base(parent, target)
	}
	mut q := db.table(target.table)
	if r.kind.joined() {
		table := r.join_table(parent, target)
		q = q.join(table, table + '.' + r.related_column_for(target), '=', target.table + '.' +
			target.key)
		column, name := r.join_morph(parent, target)
		if column != '' {
			q = q.where(table + '.' + column, '=', name)
		}
	}
	if r.kind in [.morph_one, .morph_many] {
		r.check_inverse(parent, target)!
		q = q.where(target.table + '.' + r.morph + '_type', '=', parent.morph)
	}
	return q
}

// join_morph returns a polymorphic join table's type column, and the
// morph name it holds for this relationship's rows.
fn (r &Relation) join_morph(parent &Schema, target &Schema) (string, string) {
	// Statements rather than a match of pairs: V's transform crashed on
	// the concatenation inside a match arm that returns two values.
	column := r.morph + '_type'
	if r.kind == .morph_to_many {
		return column, parent.morph
	}
	if r.kind == .morphed_by_many {
		return column, target.morph
	}
	return '', ''
}

// check_inverse checks that a MorphOne or MorphMany relationship names
// its related model's MorphTo relationship, and that this model is one
// that relationship holds.
fn (r &Relation) check_inverse(parent &Schema, target &Schema) ! {
	inverse := target.relation(r.morph)!
	if inverse.kind != .morph_to {
		return error('model: ${parent.name}\'s ${r.name} names ${target.name}\'s ${r.morph}, which is a ${inverse.kind.mark()} relationship, not MorphTo')
	}
	if inverse.variants.all(it.model != parent.name) {
		return error('model: ${parent.name}\'s ${r.name} reads ${target.name}\'s ${r.morph}, which holds a ${inverse.morph_type}, but ${parent.name} isn\'t one of its models')
	}
}

// rows starts a query of the related rows that the relationship holds:
// the rows that base reaches, the ones its scope keeps, and with of_many,
// the one it picks for each parent. With keys, it picks for the parents
// with those keys only.
fn (r &Relation) rows(parent &Schema, target &Schema, keys ?[]db.Value) !db.Query {
	q := r.scoped(r.base(parent, target)!, target)!
	of := r.of_many or { return q }

	remote := r.keys(parent, target)!.remote
	key := target.table + '.' + target.key
	mut picked := q.select(key)
	if wanted := keys {
		picked = picked.where_in(remote, wanted)
	}
	if of.column != '' {
		column := target.column(of.column)!
		picked = picked.where_not_null(column)
		picked = if of.desc { picked.order_by_desc(column) } else { picked.order_by(column) }
	}
	picked = if of.desc { picked.order_by_desc(key) } else { picked.order_by(key) }
	return q.where_in_sub(key, picked.limit(1).limit_per(remote))
}

// scoped returns q, a query of the relationship's related rows, with the
// clauses of the related model's scope that its scope option names.
fn (r &Relation) scoped(q db.Query, target &Schema) !db.Query {
	if r.scope == '' {
		return q
	}
	hint := 'model: ${r.owner}.${r.name}\'s attribute has the option scope: ${r.scope}, so ${target.name} has the method `fn (m ${target.name}) scope(name string, q model.Builder[${target.name}]) ?model.Builder[${target.name}]` that returns the query for \'${r.scope}\''
	if target.scopes == unsafe { nil } {
		return error(hint)
	}
	return target.scopes(r.scope, q) or { return error(hint) }
}

// Hops are the relationships that a through relationship reaches its
// models through: the parent's relationship to the model in between,
// that model's schema, and its relationship to the related model.
struct Hops {
	first   &Relation
	between &Schema
	second  &Relation
}

fn (r &Relation) hops(parent &Schema, target &Schema) !Hops {
	first := parent.relation(r.through[0])!
	r.check_hop(parent, first)!
	between := first.related()!
	second := between.relation(r.through[1])!
	r.check_hop(between, second)!
	reached := second.related()!
	if reached.name != target.name || reached.table != target.table {
		return error('model: ${r.owner}.${r.name} reads ${target.name} models, but ${between.name}\'s ${second.name} reads ${reached.name} models')
	}
	return Hops{first, between, second}
}

// check_hop refuses a relationship that a through relationship can't
// reach its rows through.
fn (r &Relation) check_hop(s &Schema, hop &Relation) ! {
	if hop.kind in [.has_one, .has_many, .morph_one, .morph_many] {
		if hop.of_many == none {
			return
		}
	}
	return error('model: ${r.owner}.${r.name} reaches its models through ${s.name}\'s ${hop.name}, which is a ${hop.kind.mark()} relationship, but a through relationship reaches them through HasOne, HasMany, MorphOne, or MorphMany relationships without of_many')
}

// through_base starts a query of the related rows of a through
// relationship: the rows of the relationship of the model in between,
// joined to that model's table, so the parent's key is there to filter
// by. It keeps the rows in between that the first relationship holds,
// and the related rows that the second holds.
fn (r &Relation) through_base(parent &Schema, target &Schema) !db.Query {
	hops := r.hops(parent, target)!
	k := hops.second.keys(hops.between, target)!
	q := hops.second.rows(hops.between, target, none)!.join(hops.between.table, hops.between.table +
		'.' + k.local, '=', k.remote)
	return hops.first.scoped(q, hops.between)
}

// read_only refuses a write through a through relationship, which can't
// choose the model in between that a new related model belongs to.
fn (r &Relation) read_only(s &Schema, operation string) ! {
	if !r.kind.is_through() {
		return
	}
	first := s.relation(r.through[0])!
	between := first.related()!
	return error('model: ${operation} writes through ${s.name}\'s ${r.name}, but a through relationship only reads: write through ${between.name}\'s ${r.through[1]} relationship instead')
}

// selected returns the columns a query of the related models selects.
// It adds the join row's columns, as laravel_join_ and the column, when
// the related type holds a join row.
fn (r &Relation) selected(parent &Schema, target &Schema) []string {
	mut columns := [target.table + '.*']
	if target.join_columns.len > 0 {
		table := r.join_table(parent, target)
		for column in target.join_columns {
			columns << table + '.' + column + ' as laravel_join_' + column
		}
	}
	return columns
}

// key_string returns a map key that matches equal values of different
// types, such as an i64 id and the text a driver reads a column of keys
// into, and false for NULL, which matches nothing.
fn key_string(value db.Value) (string, bool) {
	normal := db.normalize(value)
	if normal is db.Null {
		return '', false
	}
	if normal is []u8 {
		return normal.bytestr(), true
	}
	return normal.string_or(''), true
}

// A polymorphic relationship reads models of several types. A MorphTo
// field holds one of them, as a sum type of the models it can hold:
//
//	type Commentable = Post | Video
//
//	struct Comment {
//		commentable_type string
//		commentable_id   i64
//		commentable      ?Commentable @[laravel.model.MorphTo]
//	}
//
// Its columns are the field's name followed by _type and _id. The type
// column holds the model's morph name: its name in snake case, or what a
// morph_name method returns. The models read their comments with
// `comments ?[]Comment @[laravel.model.MorphMany(name: 'commentable')]`.

// MorphNamer is a model that names itself in a polymorphic relationship's
// type column.
pub interface MorphNamer {
	morph_name() string
}

// morph_name returns the name a polymorphic relationship's type column
// holds for a model of type T: its name in snake case, such as
// blog_post, or what its morph_name method returns.
pub fn morph_name[T]() string {
	$if T is MorphNamer {
		holder := []T{len: 1}
		return holder[0].morph_name()
	}
	return str.snake(name_of[T]())
}

// Variant is one of the models a MorphTo relationship holds.
pub struct Variant {
pub:
	morph  string // its morph name
	model  string // its type's name
	source SchemaSource = unsafe { nil } @[skip]
}

// variants_of lists the models an optional sum type holds, and the sum
// type's name.
fn variants_of[B](_ ?B) ([]Variant, string) {
	mut out := []Variant{}
	$if B is $sumtype {
		$for v in B.variants {
			sample := $zero(v.typ)
			out << variant_of(sample)
		}
		return out, typeof[B]().name.all_after_last('.')
	}
	return out, ''
}

fn variant_of[R](_ R) Variant {
	$if R is $struct {
		$if R !is time.Time {
			return Variant{
				morph:  morph_name[R]()
				model:  name_of[R]()
				source: fn [R]() !&Schema {
					return schema_of[R]()
				}
			}
		}
	}
	return Variant{
		model: name_of[R]()
	}
}

// check_variants refuses a sum type whose models can't be told apart by
// their morph names, or that holds something other than models.
fn check_variants(sum string, variants []Variant) ! {
	for i, v in variants {
		if v.source == unsafe { nil } {
			return error('model: ${sum} holds a ${v.model}, but a MorphTo relationship\'s sum type holds models')
		}
		for other in variants[..i] {
			if other.morph == v.morph {
				return error('model: ${other.model} and ${v.model} in ${sum} both have the morph name "${v.morph}": give one a morph_name method')
			}
		}
	}
}
