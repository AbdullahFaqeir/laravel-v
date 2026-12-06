module search

import context
import strconv
import time
import laravel.date as civil
import laravel.db
import laravel.event
import laravel.model
import laravel.numeric

// Searchable is a searchable model type, which searchable[T]() and
// searchable_document[T, D]() read: its search attributes, the optional
// methods it has, and how to read and sync its rows. List them in
// laravel.Options.searchable.
pub struct Searchable {
	type_name  string
	short_name string
	table      string
	// named is what search_index returns, or ''.
	named string
	// document is the name of the document struct, or ''.
	document string
	key      SearchField
	// tagged is the name of the struct whose attributes declare the
	// fields: the model's, or the document struct's.
	tagged     string
	fields     []SearchField
	problems   []string
	dimensions int
	// indexed, needs_reindex and embedding_input report whether the
	// model has search_indexed, search_needs_reindex and
	// search_embedding_input.
	indexed         bool
	needs_reindex   bool
	embedding_input bool
	// columns holds the model's columns.
	columns []string
	// field_names maps each column of the struct whose attributes declare
	// the fields to its field's name, for errors that name the field.
	field_names map[string]string
	// read returns the documents of the rows with keys that the index
	// holds, through search_indexed, with the text each row embeds.
	read fn (ctx context.Context, fields []SearchField, keys []db.Value) ![]Readout = unsafe { nil }
	// key_query returns a query of the keys of the rows that the index
	// holds.
	key_query fn () db.Query = unsafe { nil }
	// listeners returns the listeners that sync the model's index after
	// its writes.
	listeners fn (s &Searcher, ix &Indexed) []event.Listener = unsafe { nil }
}

// Readout is a row a sync read: its document, and the text it embeds.
pub struct Readout {
	document SearchDocument
	text     string
}

// IndexNamer is a searchable model that names its index, which is
// otherwise its table, after SEARCH_PREFIX:
//
//	fn (p Post) search_index() string { return 'posts_v2' }
pub interface IndexNamer {
	search_index() string
}

// IndexedRows is a searchable model whose index holds only some of its
// rows, such as the published posts. Searches return only these rows,
// and syncs read rows through it, with its eager loads:
//
//	fn (p Post) search_indexed(q model.Builder[Post]) model.Builder[Post] {
//		return q.where_eq('published', true)
//	}
pub interface IndexedRows[T] {
	search_indexed(q model.Builder[T]) model.Builder[T]
}

// DocumentMaker is a searchable model whose index holds a document of
// its own, a struct whose search attributes declare the index's fields in
// place of the model's, such as an author's name from a relationship.
// List it with searchable_document[T, D]().
pub interface DocumentMaker[D] {
	search_document(ctx context.Context) !D
}

// EmbeddingDimensions is a searchable model that Laravel embeds: its text
// is embedded with laravel.Options.search_embedder each time it syncs,
// into embeddings of that many dimensions, which semantic and hybrid
// searches compare. The database engine stores them in the table's
// embedding column, which the model doesn't map, and the other engines
// in the documents.
pub interface EmbeddingDimensions {
	search_embedding_dimensions() int
}

// EmbeddingInput is a model that Laravel embeds whose text to embed is
// its own, rather than its text fields joined with blank lines.
pub interface EmbeddingInput {
	search_embedding_input() string
}

// ReindexChecker is a searchable model that says whether an update
// changes what its index holds. Without it, an update syncs the model
// when it changes a marked field, or always when the model has
// search_indexed, a document struct or search_embedding_input.
pub interface ReindexChecker[T] {
	search_needs_reindex(e model.Updated[T]) bool
}

// Field marks a field that a searchable model's index holds, with the
// options that say how searches use it, separated by commas:
//
//	title string @[laravel.search.Field('text,weight=3')]
//
// The Go port's search struct tag.
@[attribute]
pub struct Field {
pub:
	options string
}

// searchable declares a searchable model, whose fields marked with the
// Field attribute say what its index holds:
//
//	struct Post {
//		id         i64
//		user_id    i64       @[laravel.search.Field('filterable')]
//		title      string    @[laravel.search.Field('text,weight=3')]
//		body       string    @[laravel.search.Field('fulltext')]
//		published  bool      @[laravel.search.Field('filterable')]
//		created_at time.Time @[laravel.search.Field('filterable,sortable')]
//		updated_at time.Time
//	}
//
//	searchable: [search.searchable[models.Post]()]
//
// The options are text (matched anywhere in the field), prefix (matched
// from the field's start) and fulltext (matched by words, through the
// database's full-text index), which say how a search matches a string
// field; weight=N, which ranks a text field's matches above lighter
// fields' on engines that rank; filterable, for fields a search filters
// by; and sortable, for fields it sorts by. The model's key is always in
// the index, and searches may filter and sort by it without the
// attribute.
pub fn searchable[T]() Searchable {
	mut s := declare[T, T](false)
	$for method in T.methods {
		if method.name == 'search_document' {
			s.problems << 'search: ${s.type_name} has a search_document method, so the index holds the document it returns: list it with search.searchable_document[${s.short_name}, ${s.short_name}Document](), naming the struct search_document returns'
		}
	}
	return s
}

// searchable_document declares a searchable model whose index holds the
// document struct D that its search_document method returns, whose
// search attributes declare the index's fields in place of the model's:
//
//	fn (p Post) search_document(ctx context.Context) !PostDocument {
//		author := model.find[User](ctx, p.user_id)!
//		return PostDocument{id: p.id, title: p.title, author: author.name}
//	}
//
//	searchable: [search.searchable_document[models.Post, models.PostDocument]()]
pub fn searchable_document[T, D]() Searchable {
	return declare[T, D](true)
}

// declare reads the search attributes and the optional methods of T, and
// with documented, of its document struct D.
fn declare[T, D](documented bool) Searchable {
	type_name := typeof[T]().name
	short := type_name.all_after_last('.')
	mut problems := []string{}
	$if T !is $struct {
		return Searchable{
			type_name:  type_name
			short_name: short
			problems:   ['search: laravel.Options.searchable lists ${type_name}, which isn\'t a model: list search.searchable[T]() for each model type, such as search.searchable[models.Post]()']
		}
	}
	holder := []T{len: 1}
	table := model.table_of[T]()
	mut named := ''
	$if T is IndexNamer {
		named = holder[0].search_index()
	}
	mut document := ''
	if documented {
		document = typeof[D]().name
		mut makes := false
		$if T is DocumentMaker[D] {
			makes = true
		}
		if !makes {
			problems << "search: ${type_name}'s search_document has the wrong signature: it's fn (m ${short}) search_document(ctx context.Context) !${document.all_after_last('.')}, returning a struct with search attributes"
		}
	}

	// The key is the model's id column, as package model reads it.
	mut model_facts := []Facts{}
	facts_of(holder[0], mut model_facts)
	model_columns := db.columns_of[T]()
	mut key := SearchField{}
	mut key_field := ''
	for c in model_columns {
		if c.name == 'id' {
			key_field = c.field
		}
	}
	if key_field == '' {
		problems << "search: model: a model's key is its id field, but ${type_name} has no id field"
	} else {
		for f in model_facts {
			if f.name == key_field {
				key = SearchField{
					column:   'id'
					kind:     f.kind
					unsigned: f.unsigned
				}
			}
		}
	}

	mut tagged := type_name
	mut facts := model_facts.clone()
	mut columns := model_columns.clone()
	if documented {
		doc_holder := []D{len: 1}
		tagged = document
		facts = []Facts{}
		facts_of(doc_holder[0], mut facts)
		columns = db.columns_of[D]()
		for f in model_facts {
			if f.tagged {
				problems << "search: ${type_name} has a search_document method, so the index holds ${document}'s marked fields, and ${type_name}.${f.name}'s search attribute does nothing: move it to ${document}"
			}
		}
	}
	mut field_names := map[string]string{}
	for c in columns {
		field_names[c.name] = c.field
	}
	mut fields := []SearchField{}
	for f in facts {
		if !f.tagged {
			continue
		}
		mut column := ''
		for c in columns {
			if c.field == f.name {
				column = c.name
			}
		}
		if column == '' {
			problems << "search: ${tagged}.${f.name} has a search attribute, but it isn't a column: mark a column, such as a string field"
			continue
		}
		// A document struct holds the key under the key's column.
		is_key := (!documented && f.name == key_field) || (documented && column == 'id')
		field := parse_tag(tagged + '.' + f.name, f, column, is_key) or {
			problems << err.msg()
			continue
		}
		fields << field
	}
	if problems.len == 0 && !fields.any(it.matching != .no_match) {
		problems << "search: ${tagged} has no field that a search matches: mark the fields to search with @[laravel.search.Field('text')], @[laravel.search.Field('prefix')] or @[laravel.search.Field('fulltext')], such as a title string field"
	}

	mut s := Searchable{
		type_name:   type_name
		short_name:  short
		table:       table
		named:       named
		document:    document
		key:         key
		tagged:      tagged
		fields:      fields
		columns:     model_columns.map(it.name)
		field_names: field_names
		read:        fn [documented] [T, D](ctx context.Context, fields []SearchField, keys []db.Value) ![]Readout {
			return read_rows[T, D](ctx, documented, fields, keys)
		}
		key_query:   fn [T]() db.Query {
			return indexed_query[T]().select(['id'])
		}
		listeners:   fn [T](s &Searcher, ix &Indexed) []event.Listener {
			return listeners_of[T](s, ix)
		}
	}

	$if T is IndexedRows[T] {
		s.indexed = true
	}
	$if T is EmbeddingDimensions {
		s.dimensions = holder[0].search_embedding_dimensions()
		if s.dimensions < 1 {
			problems << "search: ${type_name}'s search_embedding_dimensions returns ${s.dimensions}, but an embedding has at least 1 dimension; return your embedding model's dimensions, such as 1536"
		}
		if fields.any(it.column == embedding_column) {
			problems << "search: ${tagged} embeds its rows into `${embedding_column}`, so its marked `${embedding_column}` field would be replaced; rename the field's column"
		}
	}
	$if T is EmbeddingInput {
		if s.dimensions == 0 {
			problems << "search: ${type_name} has a search_embedding_input method, but Laravel doesn't embed it; give it a search_embedding_dimensions method that returns your embedding model's dimensions, such as fn (m ${short}) search_embedding_dimensions() int { return 1536 }"
		}
		s.embedding_input = true
	}
	$if T is ReindexChecker[T] {
		s.needs_reindex = true
	}
	// A method with a search name whose signature doesn't match is a
	// mistake, which the Go port finds by reflection.
	mut names := false
	$if T is IndexNamer {
		names = true
	}
	mut measures := false
	$if T is EmbeddingDimensions {
		measures = true
	}
	$for method in T.methods {
		wrong := match method.name {
			'search_index' {
				if names { '' } else { 'fn (m ${short}) search_index() string' }
			}
			'search_indexed' {
				if s.indexed {
					''
				} else {
					'fn (m ${short}) search_indexed(q model.Builder[${short}]) model.Builder[${short}]'
				}
			}
			'search_embedding_dimensions' {
				if measures { '' } else { 'fn (m ${short}) search_embedding_dimensions() int' }
			}
			'search_embedding_input' {
				if s.embedding_input { '' } else { 'fn (m ${short}) search_embedding_input() string' }
			}
			'search_needs_reindex' {
				if s.needs_reindex {
					''
				} else {
					'fn (m ${short}) search_needs_reindex(e model.Updated[${short}]) bool'
				}
			}
			else {
				''
			}
		}
		if wrong != '' {
			problems << "search: ${type_name}'s ${method.name} has the wrong signature: it's ${wrong}"
		}
	}
	s.problems = problems
	return s
}

// Facts are what a struct field's type says about the values an index
// holds for it.
struct Facts {
mut:
	name      string
	type_name string
	tagged    bool
	tag       string
	kind      FieldKind
	indexable bool
	// textual reports whether the field is a string, which a search may
	// match.
	textual  bool
	optional bool
	unsigned bool
}

// facts_of lists the facts of each field of s, and of the fields of the
// structs it embeds.
fn facts_of[S](s S, mut out []Facts) {
	$for field in S.fields {
		$if field.is_embed {
			facts_of(s.$(field.name), mut out)
		} $else {
			mut f := Facts{
				name:      field.name
				type_name: typeof(s.$(field.name)).name
			}
			for attr in field.attrs {
				head := attr.all_before(':').trim_space()
				if head == 'Field' || head.ends_with('search.Field')
					|| head.ends_with('search.Field_options') {
					f.tagged = true
					f.tag = attr.all_after_first(':').trim_space().trim('\'"')
				}
			}
			$if field.typ is $option {
				f.optional = true
			}
			$if field.typ is string || field.typ is ?string {
				f.kind = .text
				f.indexable = true
				f.textual = true
			} $else $if field.typ is bool || field.typ is ?bool {
				f.kind = .boolean
				f.indexable = true
			} $else $if field.typ is f32 || field.typ is f64 || field.typ is ?f32
				|| field.typ is ?f64 {
				f.kind = .float
				f.indexable = true
			} $else $if field.typ is i8 || field.typ is i16 || field.typ is int
				|| field.typ is i64 || field.typ is ?i8 || field.typ is ?i16
				|| field.typ is ?int || field.typ is ?i64 {
				f.kind = .integer
				f.indexable = true
			} $else $if field.typ is u8 || field.typ is u16 || field.typ is u32
				|| field.typ is u64 || field.typ is ?u8 || field.typ is ?u16
				|| field.typ is ?u32 || field.typ is ?u64 {
				f.kind = .integer
				f.indexable = true
				f.unsigned = true
			} $else $if field.typ is time.Time || field.typ is ?time.Time {
				f.kind = .integer
				f.indexable = true
			} $else $if field.typ is civil.Date || field.typ is ?civil.Date
				|| field.typ is numeric.Decimal || field.typ is ?numeric.Decimal {
				f.kind = .text
				f.indexable = true
			} $else $if field.typ is db.TextValue {
				f.kind = .text
				f.indexable = true
			}
			out << f
		}
	}
}

// parse_tag reads the search attribute of the field named name, whose
// column is column. is_key reports whether the field holds the model's
// key, as the id field does, or a document struct's field with the key's
// column.
fn parse_tag(name string, f Facts, column string, is_key bool) !SearchField {
	mut matches := MatchKind.no_match
	mut weight := 1
	mut weighted := false
	mut filter := false
	mut sort := false
	for raw in f.tag.split(',') {
		option := raw.trim_space()
		found := match option {
			'text' {
				MatchKind.contains
			}
			'prefix' {
				MatchKind.prefix
			}
			'fulltext' {
				MatchKind.full_text
			}
			'filterable' {
				filter = true
				continue
			}
			'sortable' {
				sort = true
				continue
			}
			else {
				n := if option.starts_with('weight=') {
					strconv.atoi(option.all_after('weight=')) or { 0 }
				} else {
					0
				}
				if n < 1 {
					return error('search: ${name} has the search option "${option}", which isn\'t one of text, prefix, fulltext, weight=N with N at least 1, filterable, and sortable')
				}
				weight = n
				weighted = true
				continue
			}
		}
		if matches != .no_match {
			return error("search: ${name}'s search attribute has more than one of text, prefix, and fulltext: keep the one that says how the field matches")
		}
		matches = found
	}
	if is_key && matches != .no_match {
		return error("search: ${name} is the model's key, which a search doesn't match as text: remove its text, prefix, or fulltext option, and look a row up by its key in your handler when a query is an ID")
	}
	if weighted && matches == .no_match {
		return error("search: ${name}'s search attribute has a weight but no text, prefix, or fulltext: a weight ranks text matches, such as @[laravel.search.Field('text,weight=3')]")
	}
	if matches != .no_match && !f.textual {
		return error("search: ${name} is marked to match text, but it's a ${f.type_name}: mark a string field")
	}
	if !f.indexable {
		return error("search: ${name} is a ${f.type_name}, which an index can't hold: mark a string, number, bool, or time.Time field")
	}
	return SearchField{
		column:   column
		kind:     f.kind
		optional: f.optional
		matching: matches
		weight:   weight
		filter:   filter
		sort:     sort
		unsigned: f.unsigned
	}
}

// indexed_query returns a model query of the rows that T's
// search_indexed keeps.
fn indexed_query[T]() model.Builder[T] {
	q := model.query[T]()
	$if T is IndexedRows[T] {
		return q.scope(fn [T](q model.Builder[T]) model.Builder[T] {
			holder := []T{len: 1}
			return holder[0].search_indexed(q)
		})
	}
	return q
}

// read_rows reads the rows with keys that T's index holds, through its
// search_indexed with its eager loads, and returns their documents: the
// marked fields of each model, or with documented, of the document its
// search_document returns, with the text each row embeds.
fn read_rows[T, D](ctx context.Context, documented bool, fields []SearchField, keys []db.Value) ![]Readout {
	rows := indexed_query[T]().where_in(model.table_of[T]() + '.id', keys).get(ctx)!
	mut out := []Readout{cap: rows.len}
	for m in rows {
		values := db.values_of(m)
		key := index_value(values['id'] or { db.null })
		mut held := map[string]db.Value{}
		held['id'] = key
		mut tagged := values.clone()
		if documented {
			$if T is DocumentMaker[D] {
				doc := m.search_document(ctx) or {
					return error("search: ${typeof[T]().name}'s search_document for the key ${key_text(key)}: ${err.msg()}")
				}
				tagged = db.values_of(doc)
			}
		}
		for f in fields {
			held[f.column] = index_value(tagged[f.column] or { db.null })
		}
		mut text := ''
		$if T is EmbeddingInput {
			text = m.search_embedding_input()
		} $else {
			mut parts := []string{}
			for f in fields {
				if f.matching == .no_match {
					continue
				}
				value := held[f.column] or { db.null }
				if value is string {
					if value.trim_space() != '' {
						parts << value
					}
				}
			}
			text = parts.join('\n\n')
		}
		out << Readout{
			document: SearchDocument{
				key:    key
				values: held
			}
			text:     text
		}
	}
	return out
}
