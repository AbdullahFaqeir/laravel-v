module model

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
}

// schema_of reads T's fields. A mistake in a relationship's declaration
// is an error that says how to fix it.
pub fn schema_of[T]() !&Schema {
	name := name_of[T]()
	holder := []T{len: 1}
	mut relations := []&Relation{}
	collect_relations(holder[0], name, mut relations)!
	return &Schema{
		name:      name
		table:     table_of[T]()
		key:       key_column
		columns:   columns_of[T]()
		relations: relations
	}
}

fn collect_relations[T](m T, owner string, mut relations []&Relation) ! {
	$for field in T.fields {
		$if field.is_embed {
			collect_relations(m.$(field.name), owner, mut relations)!
		} $else {
			mark := mark_of(field.attrs)
			if mark != '' {
				kind := marks[mark]
				mut shape := 'other'
				mut source := SchemaSource(unsafe { nil })
				$if field.typ is $option {
					shape, source = related_of(m.$(field.name))
				}
				relations << declare(owner, field.name, mark, kind, field.attrs, shape,
					source)!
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
fn (r &Relation) keys(parent &Schema, related &Schema) !Keys {
	match r.kind {
		.belongs_to {
			return Keys{either(r.foreign_key, r.name + '_id'), related.table + '.' +
				either(r.owner_key, related.key)}
		}
		.has_one, .has_many {
			foreign := either(r.foreign_key, str.snake(parent.name) + '_id')
			return Keys{either(r.local_key, parent.key), related.table + '.' + foreign}
		}
		else {
			return Keys{parent.key, r.join_table(parent, related) + '.' +
				r.parent_column_for(parent)}
		}
	}
}

// join_table returns a BelongsToMany relationship's join table: both
// models' names in snake case, in alphabetical order, joined by _. A
// polymorphic one's is its name made plural, such as taggables.
fn (r &Relation) join_table(parent &Schema, related &Schema) string {
	if r.table != '' {
		return r.table
	}
	if r.morph != '' {
		return str.plural(r.morph)
	}
	mut names := [str.snake(parent.name), str.snake(related.name)]
	names.sort()
	return names.join('_')
}

fn (r &Relation) parent_column_for(parent &Schema) string {
	if r.kind == .morph_to_many {
		return r.morph + '_id'
	}
	return either(r.parent_column, str.snake(parent.name) + '_id')
}

fn (r &Relation) related_column_for(related &Schema) string {
	if r.kind == .morphed_by_many {
		return r.morph + '_id'
	}
	return either(r.related_column, str.snake(related.name) + '_id')
}

// base starts a query of the related table. A query through a join table
// joins it, so its remote column is there to filter by.
fn (r &Relation) base(parent &Schema, related &Schema) !db.Query {
	mut q := db.table(related.table)
	if r.kind.joined() {
		table := r.join_table(parent, related)
		q = q.join(table, table + '.' + r.related_column_for(related), '=', related.table +
			'.' + related.key)
	}
	return q
}

// rows starts a query of the related rows that the relationship holds.
fn (r &Relation) rows(parent &Schema, related &Schema, _ []db.Value) !db.Query {
	return r.base(parent, related)
}

// selected returns the columns a query of the related models selects.
fn (r &Relation) selected(_ &Schema, related &Schema) []string {
	return [related.table + '.*']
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
