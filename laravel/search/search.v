// Module search searches models by the text of their fields.
//
// Mark the fields that a search matches, filters or sorts with the Field
// attribute, and list the model in laravel.Options.searchable:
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
// Then search with query, which takes the same filters and orders as a
// model query:
//
//	posts := search.query[models.Post](r.query('q')).where_eq('published', true).paginate(r, r.page(15))!
//
// The options are text (matched anywhere in the field), prefix (matched
// from the field's start) and fulltext (matched by words, through the
// database's full-text index), which say how a search matches a string
// field; weight=N, which ranks a text field's matches above lighter
// fields' on engines that rank; filterable, for fields a search filters
// by; and sortable, for fields it sorts by. Options combine, as in
// @[laravel.search.Field('filterable,sortable')]. The model's key is
// always in the index, and searches may filter and sort by it without
// the attribute. An attribute is written with its module's whole path.
//
// A model may also have these methods:
//
//   - search_embedding_dimensions() int makes Laravel embed the model's
//     text with the Embedder in laravel.Options.search_embedder each time
//     it syncs the model, into embeddings of that many dimensions, which
//     SearchBuilder.semantic and SearchBuilder.hybrid compare. The
//     database engine stores them in the table's embedding column, which
//     the model doesn't map, and the other engines in the documents.
//   - search_index() string names the index, which is otherwise the
//     model's table, after SEARCH_PREFIX.
//   - search_indexed(q model.Builder[Post]) model.Builder[Post] filters
//     the rows the index holds, such as only published posts. Searches
//     return only these rows, and syncs read rows through it, with its
//     eager loads.
//   - search_document(ctx context.Context) !PostDocument returns the
//     document the index holds for the model, a struct whose search
//     attributes declare the index's fields in place of the model's, such
//     as an author's name from a relationship. List such a model with
//     searchable_document[Post, PostDocument]().
//   - search_embedding_input() string returns the text to embed, which is
//     otherwise the text fields joined with blank lines.
//   - search_needs_reindex(e model.Updated[Post]) bool reports whether an
//     update changes what the index holds. Without it, an update syncs
//     the model when it changes a marked field, or always when the model
//     has search_indexed, a document struct or search_embedding_input.
//
// SEARCH_ENGINE selects the engine. The database engine, the default,
// searches each model's table directly. The meilisearch, typesense and
// turbopuffer engines keep an index on their service, which Laravel
// syncs after each model.create, model.update, model.save and
// model.delete commits, as sync describes, and the discard engine keeps
// nothing. An application registers other engines in
// laravel.Options.search_engines, each an Engine.
module search

import context
import time
import laravel.db

// chunk_size is how many keys a bulk sync reads, sends and queues at
// once.
const chunk_size = 500

// SearchConfig configures a Searcher made by new. The laravel module
// builds it from the application's configuration and options.
pub struct SearchConfig {
pub:
	// models lists the searchable model types.
	models []Searchable
	// engine names the engine that answers searches: database, the
	// default, or one of engines.
	engine string
	// engines are the engines that engine may name, by name.
	engines map[string]Engine
	// prefix is prepended to every index name.
	prefix string
	// queue syncs indexes with queued jobs instead of during the write.
	queue bool
	// debounce_for and max_wait debounce the queued sync of each row, as
	// queue.Options describes.
	debounce_for time.Duration
	max_wait     time.Duration
	// embedder embeds the text of models that Laravel embeds, and the
	// terms of semantic and hybrid searches, or is none.
	embedder ?Embedder
}

// Searcher holds an application's searchable models and syncs their
// indexes. laravel.new builds one from laravel.Options.searchable.
@[heap]
pub struct Searcher {
mut:
	cfg     SearchConfig
	indexes []&Indexed
	by_type map[string]&Indexed
	// engine is the engine SEARCH_ENGINE names, which keeps the indexes,
	// or none for the database engine, which searches each model's table.
	engine ?Engine
	// discards reports whether the engine is the discard engine.
	discards bool
}

// Indexed is a searchable model: its attributes' declaration, and the
// optional methods it has.
@[heap]
pub struct Indexed {
	SearchIndex
	// model is what searchable read from the model's type.
	model Searchable
	// columns holds the model's columns.
	columns map[string]bool
}

// embeds reports whether Laravel embeds the model, which it does when
// the model has search_embedding_dimensions.
fn (ix &Indexed) embeds() bool {
	return ix.dimensions > 0
}

// key_column returns the key's column, with the model's table.
fn (ix &Indexed) key_column() string {
	return ix.model.table + '.' + ix.key.column
}

// struct_field returns the name of the field of column in the struct
// whose attributes declare the index: the model, or its document struct.
fn (ix &Indexed) struct_field(column string) ?string {
	return ix.model.field_names[column] or { return none }
}

// new returns a Searcher of cfg's models. It returns an error naming
// each model type that has no search attributes, an option it doesn't
// know, or an optional method with the wrong signature, and when
// cfg.engine names no engine, each problem on a line of its own.
pub fn new(cfg SearchConfig) !&Searcher {
	mut s := &Searcher{
		cfg: cfg
	}
	mut problems := []string{}
	name := cfg.engine
	if name != '' && name != 'database' {
		if engine := cfg.engines[name] {
			s.engine = engine
			s.discards = engine is DiscardEngine
		} else {
			mut names := cfg.engines.keys()
			names.sort()
			problems << 'search: SEARCH_ENGINE is set to "${name}", which isn\'t a search engine: use database, ${names.join(', ')}, or an engine in laravel.Options.search_engines'
		}
	}
	mut index_names := map[string]string{}
	for m in cfg.models {
		if m.problems.len > 0 {
			problems << m.problems
			continue
		}
		if m.type_name in s.by_type {
			problems << 'search: laravel.Options.searchable lists ${m.type_name} twice: list it once'
			continue
		}
		index_name := cfg.prefix + if m.named != '' { m.named } else { m.table }
		if other := index_names[index_name] {
			problems << 'search: ${other} and ${m.type_name} both use the index ${index_name}: give one a search_index method that names another index'
			continue
		}
		index_names[index_name] = m.type_name
		mut columns := map[string]bool{}
		for c in m.columns {
			columns[c] = true
		}
		ix := &Indexed{
			SearchIndex: SearchIndex{
				name:       index_name
				model:      m.type_name
				key:        m.key
				fields:     m.fields
				dimensions: m.dimensions
			}
			model:       m
			columns:     columns
		}
		s.indexes << ix
		s.by_type[m.type_name] = ix
	}
	if problems.len > 0 {
		return error(problems.join('\n'))
	}
	return s
}

const searcher_key = 'laravel.search.searcher'

// with_searcher returns a copy of ctx carrying an application's searcher.
// An application's contexts carry it already.
pub fn with_searcher(ctx context.Context, s &Searcher) context.Context {
	return context.with_value(ctx, searcher_key, context.Any(s))
}

// searcher_of returns the searcher ctx carries, if any.
pub fn searcher_of(ctx context.Context) ?&Searcher {
	if v := ctx.value(searcher_key) {
		if v is &Searcher {
			return v
		}
	}
	return none
}

// from returns the application's searcher, naming function in the panic.
fn from(ctx context.Context, function string) &Searcher {
	return searcher_of(ctx) or {
		panic(function +
			' needs an application with search, but the application has none: build it with laravel.new')
	}
}

// indexless returns the name of the engine when it keeps no indexes,
// which is database or discard, or else ''.
fn (s &Searcher) indexless() string {
	if s.engine == none {
		return 'database'
	}
	if s.discards {
		return 'discard'
	}
	return ''
}

// index_of returns the index of the model type called type_name.
fn (s &Searcher) index_of(type_name string) !&Indexed {
	return s.by_type[type_name] or {
		error("search: ${type_name} isn't searchable: list search.searchable[${type_name.all_after_last('.')}]() in laravel.Options.searchable")
	}
}

// lookup returns the index of the model named name, such as models.Post
// or Post.
fn (s &Searcher) lookup(name string) !&Indexed {
	for ix in s.indexes {
		if ix.model.type_name == name || ix.model.short_name == name {
			return ix
		}
	}
	if s.indexes.len == 0 {
		return error('search: no searchable model is called `${name}`, and no model is listed in `laravel.Options.searchable`')
	}
	names := s.indexes.map('`${it.model.type_name}`')
	return error('search: no searchable model is called `${name}`; the searchable models are ${names.join(', ')}')
}

// SearchResult is what import_rows, flush, sync_indexes or delete_index
// did to an index.
pub struct SearchResult {
pub mut:
	// model is the model's name, such as models.Post, or empty when
	// delete_index deletes an index no searchable model has.
	model string
	// index is the model's index.
	index string
	// rows is how many rows import_rows read from the database.
	rows int
	// queued reports whether import_rows queued the rows' sync instead of
	// sending them to the engine.
	queued bool
	// skipped reports whether the engine keeps no index to change, which
	// is true of the database engine, and of the discard engine.
	skipped bool
	// missing reports whether delete_index found no index to delete.
	missing bool
	// engine names the engine when it keeps no indexes, database or
	// discard, or else is empty.
	engine string
}

// import_rows sends every row of the model named model, such as
// models.Post or Post, that the model's search_indexed returns to its
// index, 500 rows at a time. With fresh, it removes every document from
// the index first. With SEARCH_QUEUE, it queues a job for each 500 rows
// instead. It does nothing on the discard engine, which keeps nothing.
// For a model that Laravel embeds, it embeds every row, and on the
// database engine, that's all it does.
pub fn (s &Searcher) import_rows(ctx context.Context, model string, fresh bool) !SearchResult {
	ix := s.lookup(model)!
	mut imported := SearchResult{
		model:  ix.model.type_name
		index:  ix.name
		queued: s.cfg.queue
		engine: s.indexless()
	}
	if !s.syncs(ix) {
		imported.skipped = true
		return imported
	}
	if fresh {
		if engine := s.engine {
			engine.flush(ctx, &ix.SearchIndex)!
		}
	}
	imported.rows = ix.each_chunk(ctx, ix.model.key_query(), fn [s, ix, ctx] (keys []db.Value) ! {
		s.sync_many(ctx, ix, keys)!
	})!
	return imported
}

// flush removes every document from the index of the model named model,
// such as models.Post or Post. It does nothing on the database and
// discard engines, which keep no indexes.
pub fn (s &Searcher) flush(ctx context.Context, model string) !SearchResult {
	ix := s.lookup(model)!
	mut flushed := SearchResult{
		model:  ix.model.type_name
		index:  ix.name
		engine: s.indexless()
	}
	if flushed.engine != '' {
		flushed.skipped = true
		return flushed
	}
	if engine := s.engine {
		engine.flush(ctx, &ix.SearchIndex)!
	}
	return flushed
}

// sync_indexes creates the index of each searchable model when it's
// missing, and sends the settings its attributes derive, in the order
// laravel.Options.searchable lists the models. When models names any,
// such as Post or models.Post, it syncs only their indexes. It does
// nothing on the database and discard engines, which keep no indexes.
pub fn (s &Searcher) sync_indexes(ctx context.Context, models []string) ![]SearchResult {
	mut indexes := s.indexes.clone()
	if models.len > 0 {
		indexes = []&Indexed{}
		for name in models {
			indexes << s.lookup(name)!
		}
	}
	indexless := s.indexless()
	mut results := []SearchResult{cap: indexes.len}
	for ix in indexes {
		result := SearchResult{
			model:   ix.model.type_name
			index:   ix.name
			engine:  indexless
			skipped: indexless != ''
		}
		if !result.skipped {
			if engine := s.engine {
				engine.sync_index(ctx, &ix.SearchIndex) or {
					return SyncIndexesError{
						done:  results
						cause: error('search: index ${ix.name} of ${ix.model.type_name}: ${err.msg()}')
					}
				}
			}
		}
		results << result
	}
	return results
}

// SyncIndexesError is the error of sync_indexes, with the results of the
// indexes it synced before it failed.
pub struct SyncIndexesError {
	Error
pub:
	done  []SearchResult
	cause IError
}

pub fn (e SyncIndexesError) msg() string {
	return e.cause.msg()
}

// delete_index deletes one index: the index of the searchable model
// called name, such as Post or models.Post, or else the index called
// name, such as posts, with SEARCH_PREFIX in front unless name starts
// with it. A missing index isn't an error, so a deploy script that
// deletes an old index may run again. It does nothing on the database
// and discard engines, which keep no indexes.
pub fn (s &Searcher) delete_index(ctx context.Context, name string) !SearchResult {
	mut deleted := SearchResult{
		index:  name
		engine: s.indexless()
	}
	if ix := s.lookup(name) {
		deleted.model = ix.model.type_name
		deleted.index = ix.name
	} else if !name.starts_with(s.cfg.prefix) {
		deleted.index = s.cfg.prefix + name
	}
	if deleted.engine != '' {
		deleted.skipped = true
		return deleted
	}
	if engine := s.engine {
		existed := engine.delete_index(ctx, deleted.index)!
		deleted.missing = !existed
	}
	return deleted
}

// DiscardEngine is an Engine that keeps no documents and finds nothing,
// which SEARCH_ENGINE=discard selects, such as for an environment that
// should write to no search service, or tests that don't search. Laravel
// embeds nothing on it: syncs skip the rows, and a semantic or hybrid
// search finds nothing without embedding its terms or needing an
// embedder.
pub struct DiscardEngine {}

// upsert discards documents.
pub fn (e DiscardEngine) upsert(_ context.Context, _ &SearchIndex, _ []SearchDocument) ! {}

// delete does nothing.
pub fn (e DiscardEngine) delete(_ context.Context, _ &SearchIndex, _ []db.Value) ! {}

// search finds nothing.
pub fn (e DiscardEngine) search(_ context.Context, _ &SearchIndex, _ SearchRequest) !SearchHits {
	return SearchHits{}
}

// flush does nothing.
pub fn (e DiscardEngine) flush(_ context.Context, _ &SearchIndex) ! {}

// sync_index does nothing, and creates no index.
pub fn (e DiscardEngine) sync_index(_ context.Context, _ &SearchIndex) ! {}

// delete_index does nothing, and reports that no index existed.
pub fn (e DiscardEngine) delete_index(_ context.Context, _ string) !bool {
	return false
}

const muted_key = 'laravel.search.muted'

// muted returns a copy of ctx whose model writes don't sync any index,
// such as in a seeder that imports the rows afterward:
//
//	model.create_many(search.muted(ctx), mut posts)!
//
// Other listeners still receive the writes' events. To skip every
// listener, use event.muted, which also skips syncing. sync syncs a
// muted context's rows.
pub fn muted(ctx context.Context) context.Context {
	return context.with_value(ctx, muted_key, context.Any(true))
}

fn is_muted(ctx context.Context) bool {
	if _ := ctx.value(muted_key) {
		return true
	}
	return false
}
