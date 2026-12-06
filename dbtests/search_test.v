module main

import context
import net.urllib
import os
import sync
import time
import laravel
import laravel.cache
import laravel.config
import laravel.db
import laravel.db.mysql
import laravel.db.postgres
import laravel.db.sqlite
import laravel.event
import laravel.httpclienttest
import laravel.jinja
import laravel.laraveltest
import laravel.log
import laravel.model
import laravel.pagination
import laravel.queuetest
import laravel.schema
import laravel.search

// The Go port's search/search_test.go: searches on the database engine,
// on SQLite and on each server whose URL is set, and syncs to a memory
// engine that keeps each index's documents.

struct SearchAuthor {
pub mut:
	id   i64
	name string
}

fn (a SearchAuthor) table_name() string {
	return 'searchtest_authors'
}

struct SearchPost {
pub mut:
	id         i64
	user_id    i64            @[laravel.search.Field('filterable')]
	title      string         @[laravel.search.Field('text,weight=3')]
	slug       string         @[laravel.search.Field('prefix,filterable')]
	body       string         @[laravel.search.Field('fulltext')]
	published  bool           @[laravel.search.Field('filterable')]
	views      i64
	created_at time.Time      @[laravel.search.Field('filterable,sortable')]
	updated_at time.Time
	user       ?&SearchAuthor @[laravel.model.BelongsTo]
}

fn (p SearchPost) table_name() string {
	return 'searchtest_posts'
}

// PublishedPost is a post whose index holds only the published rows.
struct PublishedPost {
pub mut:
	id         i64
	title      string @[laravel.search.Field('text')]
	published  bool
	views      i64
	created_at time.Time
	updated_at time.Time
}

fn (p PublishedPost) table_name() string {
	return 'searchtest_posts'
}

fn (p PublishedPost) search_index() string {
	return 'published_posts'
}

fn (p PublishedPost) search_indexed(q model.Builder[PublishedPost]) model.Builder[PublishedPost] {
	return q.where_eq('published', true)
}

// CountedPost is a published post that reindexes only when its title
// changes.
struct CountedPost {
pub mut:
	id         i64
	title      string @[laravel.search.Field('text')]
	published  bool
	views      i64
	created_at time.Time
	updated_at time.Time
}

fn (p CountedPost) table_name() string {
	return 'searchtest_posts'
}

fn (p CountedPost) search_index() string {
	return 'counted_posts'
}

fn (p CountedPost) search_indexed(q model.Builder[CountedPost]) model.Builder[CountedPost] {
	return q.where_eq('published', true)
}

fn (p CountedPost) search_needs_reindex(e model.Updated[CountedPost]) bool {
	_ := e.changed('title') or { return false }
	return true
}

struct SearchDatabase {
	name string
	url  string
}

// search_databases are the databases the tests run on: SQLite, and
// PostgreSQL, MySQL and MariaDB when their URLs are set.
fn search_databases() []SearchDatabase {
	dir := os.join_path(os.temp_dir(), 'laravel_searchtest_${os.getpid()}_${time.now().unix_nano()}')
	os.mkdir_all(dir) or { panic(err) }
	return [SearchDatabase{'sqlite', 'sqlite://' + os.join_path(dir, 'database.sqlite')},
		SearchDatabase{'postgres', os.getenv('LARAVEL_TEST_POSTGRES_URL')},
		SearchDatabase{'mysql', os.getenv('LARAVEL_TEST_MYSQL_URL')},
		SearchDatabase{'mariadb', os.getenv('LARAVEL_TEST_MARIADB_URL')}]
}

fn sqlite_search_database() SearchDatabase {
	return search_databases()[0]
}

const search_drivers = [sqlite.driver, postgres.driver, mysql.driver]

const search_tables = ['searchtest_posts', 'searchtest_authors', 'searchtest_jobs',
	'searchtest_failed_jobs', 'searchtest_cache', 'searchtest_cache_locks']

// open_search_database opens url, with the search tests' tables empty.
fn open_search_database(url string) !context.Context {
	database := db.open(
		drivers:     search_drivers
		connections: {
			'default': db.Connection{
				url: url
			}
		}
	)!
	ctx := db.with_database(context.background(), database)
	create_search_tables(ctx)!
	return ctx
}

fn create_search_tables(ctx context.Context) ! {
	for table in search_tables {
		schema.drop_if_exists(ctx, table)!
	}
	dialect := db.dialect_of(ctx)!
	schema.create(ctx, 'searchtest_authors', fn (mut table schema.Blueprint) {
		table.id()
		table.string('name')
	})!
	schema.create(ctx, 'searchtest_posts', fn [dialect] (mut table schema.Blueprint) {
		table.id()
		table.big_integer('user_id')
		table.string('title')
		table.string('slug')
		table.text('body')
		table.boolean('published')
		table.big_integer('views').default(0)
		table.timestamps()
		if dialect != .sqlite {
			table.full_text('body')
		}
	})!
	schema.create(ctx, 'searchtest_jobs', fn (mut table schema.Blueprint) {
		table.id()
		table.string('queue')
		table.long_text('payload')
		table.integer('attempts').default(0)
		table.timestamp('reserved_at').nullable()
		table.timestamp('available_at')
		table.timestamp('created_at')
		table.index('queue', 'id')
	})!
	schema.create(ctx, 'searchtest_failed_jobs', fn (mut table schema.Blueprint) {
		table.id()
		table.string('job_id').length(36).unique()
		table.string('connection')
		table.string('queue')
		table.long_text('payload')
		table.long_text('error')
		table.timestamp('failed_at')
	})!
	schema.create(ctx, 'searchtest_cache', fn (mut table schema.Blueprint) {
		table.string('key').primary()
		table.medium_text('value')
		table.timestamp('expiration').index()
	})!
	schema.create(ctx, 'searchtest_cache_locks', fn (mut table schema.Blueprint) {
		table.string('key').primary()
		table.string('owner')
		table.timestamp('expiration').index()
	})!
}

type SearchTest = fn (d SearchDatabase) !

// each_search_database runs test on each database, with empty tables.
fn each_search_database(test SearchTest) {
	for d in search_databases() {
		if d.url == '' {
			continue
		}
		open_search_database(d.url) or { panic('${d.name}: ${err.msg()}') }
		test(d) or { assert false, '${d.name}: ${err.msg()}' }
	}
}

// search_env is the environment of a test application on url.
fn search_env(url string, changes map[string]string) map[string]string {
	mut env := {
		'APP_ENV':               'testing'
		'DATABASE_URL':          url
		'DB_QUEUE_TABLE':        'searchtest_jobs'
		'DB_QUEUE_FAILED_TABLE': 'searchtest_failed_jobs'
		'DB_CACHE_TABLE':        'searchtest_cache'
		'DB_CACHE_LOCK_TABLE':   'searchtest_cache_locks'
	}
	for k, v in changes {
		env[k] = v
	}
	return env
}

fn search_models() []search.Searchable {
	return [search.searchable[SearchPost](), search.searchable[PublishedPost](),
		search.searchable[CountedPost]()]
}

// search_client returns a test client of an application on url that
// searches the usual models, with changes to its environment.
fn search_client(url string, changes map[string]string) &laraveltest.Client {
	return laraveltest.new(laravel.Options{
		drivers:    search_drivers
		searchable: search_models()
		env:        search_env(url, changes)
	}, laraveltest.Setup{})
}

// memory_client returns a test client whose search engine is a memory
// engine, with changes to its environment.
fn memory_client(url string, changes map[string]string) (&laraveltest.Client, &MemoryEngine) {
	engine := new_memory_engine()
	mut env := changes.clone()
	env['SEARCH_ENGINE'] = 'memory'
	return laraveltest.new(laravel.Options{
		drivers:        search_drivers
		searchable:     search_models()
		search_engines: {
			'memory': search.Engine(engine)
		}
		env:            search_env(url, env)
	}, laraveltest.Setup{}), engine
}

struct Seeded {
	taylor  SearchAuthor
	abigail SearchAuthor
	posts   []SearchPost
}

const seeded_at = time.new(year: 2026, month: 11, day: 1, hour: 12)

// seed creates Taylor, Abigail, and their posts.
fn seed_posts(ctx context.Context) !Seeded {
	mut taylor := SearchAuthor{
		name: 'Taylor'
	}
	mut abigail := SearchAuthor{
		name: 'Abigail'
	}
	model.create(ctx, mut taylor)!
	model.create(ctx, mut abigail)!
	rows := [
		SearchPost{
			user_id:   taylor.id
			title:     'Hello World'
			slug:      'hello-world'
			body:      'A first post.'
			published: true
		},
		SearchPost{
			user_id:   taylor.id
			title:     'Carbonara at home'
			slug:      'carbonara'
			body:      'Guanciale, eggs, and pecorino.'
			published: true
		},
		SearchPost{
			user_id:   abigail.id
			title:     'Weeknight dinners'
			slug:      'weeknight-dinners'
			body:      'Carbonara takes fifteen minutes.'
			published: true
		},
		SearchPost{
			user_id:   abigail.id
			title:     'Draft about carbonara'
			slug:      'draft'
			body:      'Unfinished.'
			published: false
		},
	]
	mut posts := []SearchPost{}
	for i, row in rows {
		mut p := row
		p.created_at = seeded_at.add_days(i)
		model.create(ctx, mut p)!
		posts << p
	}
	return Seeded{taylor, abigail, posts}
}

fn post_titles(posts []SearchPost) []string {
	mut out := posts.map(it.title)
	out.sort()
	return out
}

fn ordered_titles(posts []SearchPost) []string {
	return posts.map(it.title)
}

fn key_texts(keys []db.Value) []string {
	return keys.map(search.key_text(it))
}

// MemoryEngine is an engine that keeps each index's documents, so a test
// can check what syncs send to the index. Its searches find nothing.
@[heap]
struct MemoryEngine {
	state &MemoryState
}

@[heap]
struct MemoryState {
mut:
	mu      &sync.Mutex = sync.new_mutex()
	indexes map[string]map[string]map[string]db.Value
	names   map[string]string
}

fn new_memory_engine() &MemoryEngine {
	return &MemoryEngine{
		state: &MemoryState{}
	}
}

fn (m &MemoryEngine) upsert(_ context.Context, index &search.SearchIndex, documents []search.SearchDocument) ! {
	mut st := m.state
	st.mu.lock()
	defer {
		st.mu.unlock()
	}
	st.names[index.model] = index.name
	mut held := (st.indexes[index.model] or { map[string]map[string]db.Value{} }).clone()
	for d in documents {
		held[search.key_text(d.key)] = d.values.clone()
	}
	st.indexes[index.model] = held
}

fn (m &MemoryEngine) delete(_ context.Context, index &search.SearchIndex, keys []db.Value) ! {
	mut st := m.state
	st.mu.lock()
	defer {
		st.mu.unlock()
	}
	st.names[index.model] = index.name
	mut held := (st.indexes[index.model] or { map[string]map[string]db.Value{} }).clone()
	for key in keys {
		held.delete(search.key_text(key))
	}
	st.indexes[index.model] = held
}

fn (m &MemoryEngine) search(_ context.Context, _ &search.SearchIndex, _ search.SearchRequest) !search.SearchHits {
	return search.SearchHits{}
}

fn (m &MemoryEngine) flush(_ context.Context, index &search.SearchIndex) ! {
	mut st := m.state
	st.mu.lock()
	defer {
		st.mu.unlock()
	}
	st.names[index.model] = index.name
	st.indexes[index.model] = map[string]map[string]db.Value{}
}

fn (m &MemoryEngine) sync_index(_ context.Context, index &search.SearchIndex) ! {
	mut st := m.state
	st.mu.lock()
	defer {
		st.mu.unlock()
	}
	st.names[index.model] = index.name
	if index.model !in st.indexes {
		st.indexes[index.model] = map[string]map[string]db.Value{}
	}
}

fn (m &MemoryEngine) delete_index(_ context.Context, name string) !bool {
	mut st := m.state
	st.mu.lock()
	defer {
		st.mu.unlock()
	}
	mut existed := false
	for model_name, index_name in st.names.clone() {
		if index_name == name {
			st.indexes.delete(model_name)
			st.names.delete(model_name)
			existed = true
		}
	}
	return existed
}

// documents returns the documents in T's index, with the newest key
// first.
fn (m &MemoryEngine) documents[T]() []map[string]db.Value {
	mut st := m.state
	st.mu.lock()
	defer {
		st.mu.unlock()
	}
	held := (st.indexes[typeof[T]().name] or { return [] }).clone()
	mut keys := held.keys()
	keys.sort_with_compare(fn (a &string, b &string) int {
		x := a.i64()
		y := b.i64()
		if x != y {
			return if y < x { -1 } else { 1 }
		}
		return if *b < *a {
			-1
		} else if *b > *a {
			1
		} else {
			0
		}
	})
	return keys.map(held[it].clone())
}

fn (m &MemoryEngine) holds[T](key db.Value) bool {
	mut st := m.state
	st.mu.lock()
	defer {
		st.mu.unlock()
	}
	held := (st.indexes[typeof[T]().name] or { return false }).clone()
	return search.key_text(key) in held
}

fn (m &MemoryEngine) assert_indexed[T](row T) {
	assert m.holds[T](model.key_of(row)), 'the index of ${typeof[T]().name} has no document for the key ${search.key_text(model.key_of(row))}'
}

fn (m &MemoryEngine) assert_not_indexed[T](row T) {
	assert !m.holds[T](model.key_of(row)), 'the index of ${typeof[T]().name} has a document for the key ${search.key_text(model.key_of(row))}, but it shouldn\'t'
}

fn (m &MemoryEngine) assert_nothing_indexed[T]() {
	n := m.documents[T]().len
	assert n == 0, 'the index of ${typeof[T]().name} has ${n} documents, but it should have none'
}

fn test_the_database_engine_matches_each_marked_text_field() {
	each_search_database(fn (d SearchDatabase) ! {
		ctx := search_client(d.url, {}).context()
		seed_posts(ctx)!
		cases := {
			// The title contains the terms, without regard to case.
			'hello':     ['Hello World']
			// The slug starts with the terms, and "dinners" is only in its
			// middle.
			'weeknight': ['Weeknight dinners']
			'dinners':   ['Weeknight dinners']
			// "carbonara" is in two titles and, as a word, in a body.
			'carbonara': ['Carbonara at home', 'Draft about carbonara', 'Weeknight dinners']
			// "eggs" is a word of the body only.
			'eggs':      ['Carbonara at home']
		}
		for terms, want in cases {
			got := post_titles(search.query[SearchPost](terms).get(ctx)!)
			assert got == want, 'searching "${terms}" found ${got}'
		}
		// "world" is in the middle of a slug, which matches from its start.
		got := post_titles(search.query[SearchPost]('-world').get(ctx)!)
		assert got == [], 'searching the middle of a prefix field found ${got}'
	})
}

fn test_searches_filter_sort_and_limit() {
	each_search_database(fn (d SearchDatabase) ! {
		ctx := search_client(d.url, {}).context()
		s := seed_posts(ctx)!
		taylor, abigail, posts := s.taylor, s.abigail, s.posts
		carbonara := search.query[SearchPost]('carbonara')
		only_abigails := fn [abigail] (b search.SearchBuilder[SearchPost]) search.SearchBuilder[SearchPost] {
			return b.where_eq('user_id', abigail.id)
		}
		cases := {
			'where_eq':     carbonara.where_eq('published', true)
			'where_ne':     carbonara.where_ne('user_id', abigail.id)
			'where_in':     carbonara.where_in('user_id', [db.Value(taylor.id), abigail.id])
			'where_not_in': carbonara.where_not_in('id', [db.Value(posts[1].id)])
			'where_ge':     carbonara.where_ge('created_at', posts[2].created_at)
			'where_lt':     carbonara.where_lt('created_at', posts[2].created_at)
			'when false':   carbonara.when(false, only_abigails)
			'when true':    carbonara.when(true, only_abigails)
		}
		wants := {
			'where_eq':     ['Carbonara at home', 'Weeknight dinners']
			'where_ne':     ['Carbonara at home']
			'where_in':     ['Carbonara at home', 'Draft about carbonara', 'Weeknight dinners']
			'where_not_in': ['Draft about carbonara', 'Weeknight dinners']
			'where_ge':     ['Draft about carbonara', 'Weeknight dinners']
			'where_lt':     ['Carbonara at home']
			'when false':   ['Carbonara at home', 'Draft about carbonara', 'Weeknight dinners']
			'when true':    ['Draft about carbonara', 'Weeknight dinners']
		}
		for name, q in cases {
			got := post_titles(q.get(ctx)!)
			assert got == wants[name], '${name} found ${got}'
		}

		oldest := carbonara.oldest('created_at').limit(2).get(ctx)!
		assert ordered_titles(oldest) == ['Carbonara at home', 'Weeknight dinners']
		latest := carbonara.latest('created_at').first(ctx)!
		assert latest.title == 'Draft about carbonara'
		keys := carbonara.order_by_desc('id').keys(ctx)!
		assert key_texts(keys) == [posts[3].id.str(), posts[2].id.str(), posts[1].id.str()]
		with_user := carbonara.where_eq('user_id', taylor.id).with(['user']).first(ctx)!
		user := with_user.user or { return error('with loaded no user') }
		assert user.name == 'Taylor'
	})
}

fn test_the_database_engine_ranks_full_text_matches() {
	each_search_database(fn (d SearchDatabase) ! {
		if d.name == 'sqlite' {
			// SQLite has no full-text search to rank by.
			return
		}
		ctx := search_client(d.url, {}).context()
		posts := seed_posts(ctx)!.posts
		mut long := SearchPost{
			user_id: posts[0].user_id
			title:   'Pasta'
			slug:    'pasta'
			body:    'Carbonara, carbonara, and more carbonara.'
		}
		model.create(ctx, mut long)!

		// The body that says carbonara three times ranks first, though its
		// key is the newest. Titles that only contain it rank last, newest
		// first.
		keys := search.query[SearchPost]('carbonara').keys(ctx)!
		assert key_texts(keys) == [long.id.str(), posts[2].id.str(), posts[3].id.str(),
			posts[1].id.str()]
	})
}

// PostFields holds a post's columns, which SharedPost embeds with its
// key.
struct PostFields {
pub mut:
	id    i64
	title string @[laravel.search.Field('text')]
	slug  string @[laravel.search.Field('filterable')]
}

struct SharedPost {
	PostFields
pub mut:
	user_id    i64
	body       string
	published  bool
	created_at time.Time
	updated_at time.Time
}

fn (p SharedPost) table_name() string {
	return 'searchtest_posts'
}

fn (p SharedPost) search_index() string {
	return 'shared_posts'
}

fn test_a_models_key_may_come_from_an_embedded_struct() {
	each_search_database(fn (d SearchDatabase) ! {
		ctx := laraveltest.new(laravel.Options{
			drivers:    search_drivers
			searchable: [search.searchable[SharedPost]()]
			env:        search_env(d.url, {})
		}, laraveltest.Setup{}).context()
		mut first := SharedPost{
			PostFields: PostFields{
				title: 'Carbonara at home'
				slug:  'carbonara'
			}
		}
		mut second := SharedPost{
			PostFields: PostFields{
				title: 'Carbonara for two'
				slug:  'for-two'
			}
		}
		model.create(ctx, mut first)!
		model.create(ctx, mut second)!

		keys := search.query[SharedPost]('carbonara').keys(ctx)!
		assert key_texts(keys) == [second.id.str(), first.id.str()]

		engine := new_memory_engine()
		memory_ctx := laraveltest.new(laravel.Options{
			drivers:        search_drivers
			searchable:     [search.searchable[SharedPost]()]
			search_engines: {
				'memory': search.Engine(engine)
			}
			env:            search_env(d.url, {
				'SEARCH_ENGINE': 'memory'
			})
		}, laraveltest.Setup{}).context()
		search.sync(memory_ctx, [first, second])!
		engine.assert_indexed(first)
		engine.assert_indexed(second)
	})
}

fn test_an_empty_search_lists_every_indexed_row_that_passes_the_filters() {
	each_search_database(fn (d SearchDatabase) ! {
		ctx := search_client(d.url, {}).context()
		taylor := seed_posts(ctx)!.taylor

		// Blank terms add no text condition, so the filters and the order
		// decide...
		for terms in ['', '   '] {
			got := search.query[SearchPost](terms).where_eq('user_id', taylor.id).order_by('created_at').get(ctx)!
			assert ordered_titles(got) == ['Hello World', 'Carbonara at home'], 'searching "${terms}"'
		}
		// ...and without an order, the newest key comes first, with the
		// rows search_indexed leaves out left out.
		got := search.query[PublishedPost]('').get(ctx)!
		assert got.map(it.title) == ['Weeknight dinners', 'Carbonara at home', 'Hello World']
		page := search.query[SearchPost]('').paginate(ctx, pagination.Page{
			number: 1
			size:   3
		})!
		assert page.total() == 4
		assert page.items().len == 3
	})
}

fn test_searches_need_marked_filters_and_sorts() ! {
	d := sqlite_search_database()
	open_search_database(d.url)!
	ctx := search_client(d.url, {}).context()
	cases := {
		'filter':  search.query[SearchPost]('hi').where_eq('views', 3)
		'sort':    search.query[SearchPost]('hi').order_by('title')
		'column':  search.query[SearchPost]('hi').where_eq('titel', 3)
		// The database runs no request, so an engine's own filter would
		// silently drop.
		'options': search.query[SearchPost]('hi').options({
			'filter': jinja.from_str('user_id = 1')
		})
	}
	wants := {
		'filter':  "search: a search of `SearchPost` can't filter on `views`, which isn't marked `filterable`; add `filterable` to the search attribute of `SearchPost`'s `views` field"
		'sort':    "search: a search of `SearchPost` can't sort on `title`, which isn't marked `sortable`; add `sortable` to the search attribute of `SearchPost`'s `title` field"
		'column':  'search: `SearchPost` has no column `titel`'
		'options': "search: the `database` engine runs `search.query[SearchPost]` as a query of the model's table, so it has no request for options; use the where methods and limit, or set SEARCH_ENGINE to an engine that keeps an index"
	}
	for name, q in cases {
		q.get(ctx) or {
			assert err.msg() == wants[name], '${name}: ${err.msg()}'
			continue
		}
		assert false, '${name} returned no error'
	}
	search.query[SearchAuthor]('hi').get(ctx) or {
		assert err.msg().contains('list search.searchable[SearchAuthor]() in laravel.Options.searchable'), err.msg()
		return
	}
	assert false, 'searching an unlisted model returned no error'
}

fn test_limit_is_positive() ! {
	d := sqlite_search_database()
	open_search_database(d.url)!
	ctx := search_client(d.url, {
		'SEARCH_ENGINE': 'discard'
	}).context()
	for n in [0, -1] {
		search.query[SearchPost]('hi').limit(n).get(ctx) or {
			assert err.msg() == 'search: limit takes a positive number of models, but the search of `SearchPost` passed ${n}; pass at least 1, or remove limit'
			continue
		}
		assert false, 'limit(${n}) returned no error'
	}
}

fn test_engines_without_indexes_have_no_index_to_change() ! {
	d := sqlite_search_database()
	open_search_database(d.url)!
	for engine in ['database', 'discard'] {
		client := search_client(d.url, {
			'SEARCH_ENGINE': engine
		})
		nothing := 'The `${engine}` engine keeps no indexes, so there\'s nothing to do.'
		client.command('search:index').assert_successful().assert_error_output_contains(nothing)
		client.command('search:index SearchPost').assert_successful().assert_error_output_contains(nothing)
		client.command('search:import SearchPost').assert_successful().assert_error_output_contains(nothing)
		client.command('search:flush SearchPost').assert_successful().assert_error_output_contains(nothing)
		client.command('search:delete-index SearchPost').assert_successful().assert_error_output_contains(nothing)
		// An old index's name succeeds, so a deploy script that deletes it
		// runs on every engine, while the commands that take a model still
		// name an unknown one...
		client.command('search:delete-index old_posts').assert_successful().assert_error_output_contains(nothing)
		client.command('search:index Nope').assert_failed().assert_error_output_contains('no searchable model is called `Nope`; the searchable models are `SearchPost`, `PublishedPost`, `CountedPost`')
		client.command('search:flush Nope').assert_failed().assert_error_output_contains('no searchable model is called `Nope`; the searchable models are `SearchPost`')
	}
}

fn test_percent_and_underscore_in_the_terms_match_only_themselves() {
	each_search_database(fn (d SearchDatabase) ! {
		ctx := search_client(d.url, {}).context()
		for title, slug in {
			'snake_case names': 'snake_case'
			'snakeXcase names': 'snakeXcase'
			'100% juice':       '100%-juice'
			'1000 juices':      '1000-juices'
			'C:\\temp files':   'c:\\temp'
			'C:temp files':     'c:temp'
		} {
			mut p := SearchPost{
				title: title
				slug:  slug
			}
			model.create(ctx, mut p)!
		}
		// The title holds the terms, and the slug starts with them.
		for terms, want in {
			'snake_case': ['snake_case names']
			'100%':       ['100% juice']
			'c:\\temp':   ['C:\\temp files']
		} {
			got := post_titles(search.query[SearchPost](terms).get(ctx)!)
			assert got == want, 'searching "${terms}" found ${got}'
		}
	})
}

fn test_ties_stay_in_key_order_after_explicit_orders() {
	each_search_database(fn (d SearchDatabase) ! {
		ctx := search_client(d.url, {}).context()
		mut keys := []string{}
		for title in ['Tied one', 'Tied two', 'Tied three'] {
			mut p := SearchPost{
				title:      title
				slug:       'tied'
				created_at: seeded_at
			}
			model.create(ctx, mut p)!
			keys << p.id.str()
		}
		got := search.query[SearchPost]('tied').oldest('created_at').keys(ctx)!
		assert key_texts(got) == [keys[2], keys[1], keys[0]]
	})
}

// queued_env keeps the jobs and the cache of an application in the search
// tests' tables, and syncs its indexes with queued jobs.
fn queued_env(changes map[string]string) map[string]string {
	mut env := {
		'SEARCH_QUEUE':     'true'
		'QUEUE_CONNECTION': 'database'
	}
	for k, v in changes {
		env[k] = v
	}
	return env
}

fn test_queued_syncs_of_apps_with_other_prefixes_dont_replace_each_other() {
	each_search_database(fn (d SearchDatabase) ! {
		// Both applications keep their jobs and their cache in the same
		// tables...
		blog, _ := memory_client(d.url, queued_env({
			'CACHE_STORE':   'database'
			'SEARCH_PREFIX': 'blog_'
		}))
		docs, _ := memory_client(d.url, queued_env({
			'CACHE_STORE':   'database'
			'SEARCH_PREFIX': 'docs_'
		}))
		mut p := SearchPost{
			title: 'Shared'
			slug:  'shared'
		}
		model.create(blog.context(), mut p)!
		model.update(docs.context(), mut p, {
			'title': db.Value('Shared by both')
		})!
		blog.assert_database_count('searchtest_jobs', 2)

		db.table('searchtest_jobs').update(blog.context(), {
			'available_at': db.Value(time.utc())
		})!
		blog.command('queue:work --stop-when-empty').assert_successful().assert_error_output_missing('debounced')
	})
}

fn test_paginators_keep_the_requests_query_string() {
	each_search_database(fn (d SearchDatabase) ! {
		ctx := search_client(d.url, {}).context()
		seed_posts(ctx)!
		page := pagination.Page{
			number: 1
			size:   2
			url:    '/posts?q=carbonara&sort=new'
		}
		posts := search.query[SearchPost]('carbonara').paginate(ctx, page)!
		assert posts.total() == 3
		assert posts.items().len == 2
		assert posts.next_page_url() == '/posts?q=carbonara&sort=new&page=2'
		simple := search.query[SearchPost]('carbonara').simple_paginate(ctx, page)!
		assert simple.items().len == 2
		assert simple.next_page_url() == '/posts?q=carbonara&sort=new&page=2'
	})
}

fn test_the_database_engine_searches_only_the_rows_search_indexed_keeps() {
	each_search_database(fn (d SearchDatabase) ! {
		ctx := search_client(d.url, {}).context()
		seed_posts(ctx)!
		got := search.query[PublishedPost]('carbonara').get(ctx)!
		assert got.map(it.title) == ['Carbonara at home']
	})
}

struct Untagged {
	id    i64
	title string
}

struct Misspelled {
	id    i64
	title string @[laravel.search.Field('text')]
	done  bool   @[laravel.search.Field('filtr')]
}

struct TextNumber {
	id    i64
	votes i64 @[laravel.search.Field('text')]
}

struct TextKey {
	id    i64    @[laravel.search.Field('text')]
	title string @[laravel.search.Field('text')]
}

// Undimensioned embeds into embeddings of no dimensions.
struct Undimensioned {
	id    i64
	title string @[laravel.search.Field('text')]
}

fn (u Undimensioned) search_embedding_dimensions() int {
	return 0
}

// Ticket has a UUID key.
struct Ticket {
pub mut:
	id         string @[laravel.db.Uuid]
	subject    string @[laravel.search.Field('text')]
	created_at time.Time
	updated_at time.Time
}

fn (t Ticket) table_name() string {
	return 'searchtest_tickets'
}

// DocumentedTicket is a ticket whose document struct marks its key text,
// which a search doesn't match.
struct DocumentedTicket {
pub mut:
	id         string @[laravel.db.Uuid]
	subject    string
	created_at time.Time
	updated_at time.Time
}

struct TicketDocument {
	id      string @[laravel.search.Field('text')]
	subject string @[laravel.search.Field('text')]
}

fn (t DocumentedTicket) table_name() string {
	return 'searchtest_tickets'
}

fn (t DocumentedTicket) search_index() string {
	return 'documented_tickets'
}

fn (t DocumentedTicket) search_document(_ context.Context) !TicketDocument {
	return TicketDocument{
		id:      t.id
		subject: t.subject
	}
}

fn startup_error(models []search.Searchable) string {
	laravel.new(laravel.Options{
		env:        {
			'APP_ENV': 'testing'
		}
		searchable: models
	}) or { return err.msg() }
	return ''
}

fn test_new_names_the_fields_of_bad_attributes() {
	cases := [
		[startup_error([search.searchable[Untagged]()]),
			"search: Untagged has no field that a search matches: mark the fields to search with @[laravel.search.Field('text')], @[laravel.search.Field('prefix')] or @[laravel.search.Field('fulltext')], such as a title string field"],
		[startup_error([search.searchable[Misspelled]()]),
			'search: Misspelled.done has the search option "filtr", which isn\'t one of text, prefix, fulltext, weight=N with N at least 1, filterable, and sortable'],
		[startup_error([search.searchable[TextNumber]()]),
			"search: TextNumber.votes is marked to match text, but it's a i64: mark a string field"],
		// A search is text, so a query that looks like an ID is a job for
		// the handler...
		[startup_error([search.searchable[TextKey]()]),
			"search: TextKey.id is the model's key, which a search doesn't match as text: remove its text, prefix, or fulltext option, and look a row up by its key in your handler when a query is an ID"],
		[startup_error([
			search.searchable_document[DocumentedTicket, TicketDocument](),
		]), "search: TicketDocument.id is the model's key, which a search doesn't match as text"],
		[startup_error([search.searchable[Undimensioned]()]),
			"search: Undimensioned's search_embedding_dimensions returns 0, but an embedding has at least 1 dimension"],
	]
	for c in cases {
		assert c[0].contains(c[1]), 'laravel.new returned "${c[0]}", want an error containing "${c[1]}"'
	}
}

fn test_new_rejects_a_model_listed_twice() {
	got := startup_error([search.searchable[SearchPost](), search.searchable[SearchPost]()])
	assert got.contains('search: laravel.Options.searchable lists SearchPost twice: list it once'), got
}

fn test_model_writes_sync_the_index() {
	each_search_database(fn (d SearchDatabase) ! {
		client, index := memory_client(d.url, {})
		ctx := client.context()
		posts := seed_posts(ctx)!.posts

		index.assert_indexed(posts[0])
		draft := posts[3]
		newest := index.documents[SearchPost]()[0]
		assert newest['title'] or { db.null } == db.Value('Draft about carbonara')
		assert 'views' !in newest
		assert newest['created_at'] or { db.null } == db.Value(draft.created_at.unix())

		// The published index holds only the published posts. Writes
		// through PublishedPost sync it, as writes through SearchPost sync
		// SearchPost's.
		mut as_published := PublishedPost{
			id:        draft.id
			title:     draft.title
			published: false
		}
		model.update(ctx, mut as_published, {
			'published': db.Value(true)
		})!
		index.assert_indexed(as_published)
		index.assert_not_indexed(PublishedPost{ id: posts[0].id })
		model.update(ctx, mut as_published, {
			'published': db.Value(false)
		})!
		index.assert_not_indexed(as_published)

		model.delete(ctx, posts[0])!
		index.assert_not_indexed(posts[0])
	})
}

fn document_title(documents []map[string]db.Value, id i64) db.Value {
	for d in documents {
		if d['id'] or { db.null } == db.Value(id) {
			return d['title'] or { db.null }
		}
	}
	return db.null
}

fn test_updates_sync_only_when_they_change_what_the_index_holds() {
	each_search_database(fn (d SearchDatabase) ! {
		client, index := memory_client(d.url, {})
		ctx := client.context()
		mut hello := seed_posts(ctx)!.posts[0]
		mut as_counted := CountedPost{
			id:        hello.id
			title:     hello.title
			published: true
		}
		search.sync_query(ctx, model.query[PublishedPost]())!
		search.sync_query(ctx, model.query[CountedPost]())!

		// Change the rows behind the index's back, so a sync shows in it.
		db.table('searchtest_posts').where('id', '=', hello.id).update(ctx, {
			'title': db.Value('Changed in place')
		})!

		// views isn't marked, so SearchPost skips the sync. PublishedPost
		// has search_indexed, whose columns Laravel can't read, so it
		// syncs.
		model.increment(ctx, mut hello, 'views', 1)!
		assert document_title(index.documents[SearchPost](), hello.id) == db.Value('Hello World')
		mut as_published := PublishedPost{
			id:        hello.id
			published: true
		}
		model.increment(ctx, mut as_published, 'views', 1)!
		assert document_title(index.documents[PublishedPost](), hello.id) == db.Value('Changed in place')
		// CountedPost's search_needs_reindex skips updates that keep the
		// title.
		model.increment(ctx, mut as_counted, 'views', 1)!
		assert document_title(index.documents[CountedPost](), hello.id) == db.Value('Hello World')
		model.update(ctx, mut as_counted, {
			'title': db.Value('Retitled')
		})!
		assert document_title(index.documents[CountedPost](), hello.id) == db.Value('Retitled')
	})
}

fn test_muted_writes_dont_sync_until_sync_runs() {
	each_search_database(fn (d SearchDatabase) ! {
		client, index := memory_client(d.url, {})
		ctx := client.context()

		posts := seed_posts(search.muted(ctx))!.posts
		mut extra := SearchPost{
			user_id: posts[0].user_id
			title:   'Muted events'
			slug:    'muted'
		}
		model.create(event.muted(ctx), mut extra)!
		index.assert_nothing_indexed[SearchPost]()

		search.sync(ctx, [posts[1]])!
		index.assert_indexed(posts[1])
		index.assert_not_indexed(posts[0])

		search.sync_query(ctx, model.query[SearchPost]().where_eq('user_id', posts[0].user_id))!
		index.assert_indexed(posts[0])
		index.assert_indexed(extra)
		index.assert_not_indexed(posts[2])

		// A query's delete dispatches no events, so sync removes the rows.
		db.table('searchtest_posts').where('id', '=', posts[0].id).delete(ctx)!
		search.sync(ctx, [posts[0], posts[1]])!
		index.assert_not_indexed(posts[0])
		index.assert_indexed(posts[1])

		// After a bulk delete, models holding only their keys sync the
		// deleted rows...
		ids := model.query[SearchPost]().where_eq('user_id', posts[0].user_id).to_query().pluck[i64](ctx,
			'id')!
		model.query[SearchPost]().where_in('id', ids.map(db.Value(it))).delete(ctx)!
		search.sync(ctx, ids.map(SearchPost{ id: it }))!
		index.assert_not_indexed(posts[1])
		index.assert_not_indexed(extra)
	})
}

// DownEngine is an engine whose writes fail.
struct DownEngine {
	search.DiscardEngine
}

fn (e DownEngine) upsert(_ context.Context, _ &search.SearchIndex, _ []search.SearchDocument) ! {
	return error('the search service is down')
}

fn (e DownEngine) delete(_ context.Context, _ &search.SearchIndex, _ []db.Value) ! {
	return error('the search service is down')
}

struct WaitingJob {
	attempts     int
	available_at time.Time
}

fn test_a_failed_queued_sync_waits_before_its_retry() {
	each_search_database(fn (d SearchDatabase) ! {
		client := laraveltest.new(laravel.Options{
			drivers:        search_drivers
			searchable:     [search.searchable[SearchPost]()]
			search_engines: {
				'down': search.Engine(DownEngine{})
			}
			env:            search_env(d.url, queued_env({
				'SEARCH_ENGINE': 'down'
			}))
			configure:      fn (mut cfg config.Config, mut _ config.Env) {
				cfg.search.debounce_for = 0
			}
		}, laraveltest.Setup{})
		ctx := client.context()

		mut row := SearchPost{
			title: 'Down'
			slug:  'down'
		}
		model.create(ctx, mut row)!
		search.sync(ctx, [SearchPost{
			id: row.id
		}, SearchPost{
			id: row.id + 1
		}])!
		db.table('searchtest_jobs').update(ctx, {
			'available_at': db.Value(time.utc().add(-time.second))
		})!

		// An engine that's down fails every attempt, so a retry without a
		// wait would run again at once...
		before := time.unix(time.utc().unix())
		// ...and each failure names the model and the keys it syncs...
		client.command('queue:work --max-jobs=2').assert_successful().assert_error_output_contains('search: syncing SearchPost ${row.id}: the search service is down').assert_error_output_contains('search: syncing 2 SearchPost rows, with the keys ${row.id}, ${
			row.id + 1}: the search service is down')
		waiting := db.table('searchtest_jobs').select('attempts', 'available_at').get[WaitingJob](ctx)!
		assert waiting.len == 2, 'the queue holds ${waiting.len} jobs, want the row\'s sync and the bulk sync waiting to retry'
		for job in waiting {
			assert job.attempts == 1
			assert job.available_at.unix() >= before.unix() + 1, 'a failed sync after 1 attempt is available at ${job.available_at}, want at least a second after ${before}'
		}
	})
}

fn test_import_and_flush_commands() {
	each_search_database(fn (d SearchDatabase) ! {
		client := search_client(d.url, {})
		client.command('search:import SearchPost').assert_successful().assert_error_output_contains("The `database` engine keeps no indexes, so there's nothing to do.")
		client.command('search:flush SearchPost').assert_successful().assert_error_output_contains("The `database` engine keeps no indexes, so there's nothing to do.")
		client.command('search:import Comment').assert_failed().assert_error_output_contains('no searchable model is called `Comment`; the searchable models are `SearchPost`, `PublishedPost`, `CountedPost`')

		memory, index := memory_client(d.url, {})
		ctx := memory.context()
		posts := seed_posts(search.muted(ctx))!.posts

		memory.command('search:import PublishedPost').assert_successful().assert_error_output_contains('3 `PublishedPost` rows imported into index `published_posts`.')
		index.assert_indexed(PublishedPost{ id: posts[0].id })
		index.assert_not_indexed(PublishedPost{ id: posts[3].id })

		memory.command('search:flush PublishedPost').assert_successful().assert_error_output_contains('Index `published_posts` flushed.')
		index.assert_nothing_indexed[PublishedPost]()
	})
}

fn test_queued_syncs_collapse_and_read_the_latest_row() {
	each_search_database(fn (d SearchDatabase) ! {
		client, index := memory_client(d.url, queued_env({}))
		ctx := client.context()

		mut p := SearchPost{
			title:     'Autosaved'
			slug:      'autosaved'
			published: true
		}
		model.create(ctx, mut p)!
		for title in ['Autosaved again', 'Autosaved at last'] {
			model.update(ctx, mut p, {
				'title': db.Value(title)
			})!
		}
		index.assert_nothing_indexed[SearchPost]()
		client.assert_database_count('searchtest_jobs', 3)

		db.table('searchtest_jobs').update(ctx, {
			'available_at': db.Value(time.utc())
		})!
		client.command('queue:work --stop-when-empty').assert_successful().assert_error_output_contains('laravel.search.sync debounced')

		got := index.documents[SearchPost]()
		assert got.len == 1
		assert got[0]['title'] or { db.null } == db.Value('Autosaved at last')
		client.assert_database_count('searchtest_failed_jobs', 0)
	})
}

fn test_a_sync_job_waits_for_the_rows_lock() {
	d := sqlite_search_database()
	open_search_database(d.url)!
	client, _ := memory_client(d.url, {})
	ctx := client.context()
	job, lock_name := search.sync_job(ctx, 'SearchPost', i64(7))!

	row := cache.lock(lock_name, time.minute)
	assert row.acquire(ctx)!
	queuetest.attempt(ctx, job, 1).assert_released_after(time.second)

	_ := row.release(ctx)!
	queuetest.attempt(ctx, job, 1).assert_succeeded()
}

// SearchTask is a team's task, which searches filter by team, owner,
// category, rating and due date: the Go port's search/filter_test.go.
struct SearchTask {
pub mut:
	id         i64
	team_id    i64       @[laravel.search.Field('filterable')]
	owner_id   i64       @[laravel.search.Field('filterable')]
	title      string    @[laravel.search.Field('text')]
	category   string    @[laravel.search.Field('filterable')]
	rating     ?i64      @[laravel.search.Field('filterable')]
	due_at     time.Time @[laravel.search.Field('filterable')]
	created_at time.Time
	updated_at time.Time
}

fn (t SearchTask) table_name() string {
	return 'searchtest_tasks'
}

fn create_tasks(ctx context.Context) ! {
	schema.drop_if_exists(ctx, 'searchtest_tasks')!
	schema.create(ctx, 'searchtest_tasks', fn (mut table schema.Blueprint) {
		table.id()
		table.big_integer('team_id')
		table.big_integer('owner_id')
		table.string('title')
		table.string('category')
		table.big_integer('rating').nullable()
		table.timestamp('due_at')
		table.timestamps()
	})!
}

fn seed_tasks(ctx context.Context) ! {
	rows := [
		SearchTask{
			team_id:  1
			owner_id: 5
			title:    'Grind coffee task'
			category: 'coffee'
			rating:   5
		},
		SearchTask{
			team_id:  1
			owner_id: 5
			title:    'Brew tea task'
			category: 'tea'
		},
		SearchTask{
			team_id:  2
			owner_id: 7
			title:    'Coffee review task'
			category: 'coffee'
			rating:   3
		},
		SearchTask{
			team_id:  1
			owner_id: 7
			title:    'Write notes task'
			category: 'notes'
			rating:   1
		},
	]
	for i, row in rows {
		mut t := row
		t.due_at = due(1 + i)
		model.create(ctx, mut t)!
	}
}

fn due(day int) time.Time {
	return time.new(year: 2026, month: 11, day: day)
}

struct FilterCase {
	name  string
	query search.SearchBuilder[SearchTask]
	want  []string
}

fn filter_cases() []FilterCase {
	tasks := search.query[SearchTask]('task')
	return [
		FilterCase{'team 1 and coffee', tasks.where_eq('team_id', 1).where_eq('category', 'coffee'), [
			'Grind coffee task',
		]},
		FilterCase{'not coffee', tasks.where_ne('category', 'coffee'), ['Brew tea task',
			'Write notes task']},
		FilterCase{'coffee or tea', tasks.where_in('category', [db.Value('coffee'), 'tea']), [
			'Brew tea task',
			'Coffee review task',
			'Grind coffee task',
		]},
		FilterCase{'not owner 5', tasks.where_not_in('owner_id', [db.Value(5)]), [
			'Coffee review task',
			'Write notes task',
		]},
		FilterCase{'rated 2 to 4', tasks.where_ge('rating', 2).where_lt('rating', 5), [
			'Coffee review task',
		]},
		FilterCase{'due by November 2', tasks.where_le('due_at', due(2)), ['Brew tea task',
			'Grind coffee task']},
		FilterCase{'due after November 2', tasks.where_gt('due_at', due(2)), [
			'Coffee review task',
			'Write notes task',
		]},
		FilterCase{'due before November 2', tasks.where_lt('due_at', due(2)), [
			'Grind coffee task',
		]},
	]
}

fn task_titles(tasks []SearchTask) []string {
	mut out := tasks.map(it.title)
	out.sort()
	return out
}

fn task_client(url string, changes map[string]string) &laraveltest.Client {
	return laraveltest.new(laravel.Options{
		drivers:    search_drivers
		searchable: [search.searchable[SearchTask]()]
		env:        search_env(url, changes)
	}, laraveltest.Setup{})
}

fn test_filters_keep_the_tasks_that_pass_every_one() {
	each_search_database(fn (d SearchDatabase) ! {
		ctx := task_client(d.url, {}).context()
		create_tasks(ctx)!
		seed_tasks(ctx)!
		for c in filter_cases() {
			got := task_titles(c.query.get(ctx)!)
			assert got == c.want, '${c.name} found ${got}'
		}
	})
}

fn test_filters_explain_mistakes() ! {
	d := sqlite_search_database()
	open_search_database(d.url)!
	ctx := task_client(d.url, {}).context()
	create_tasks(ctx)!
	search.query[SearchTask]('task').where_eq('title', 'x').get(ctx) or {
		assert err.msg() == "search: a search of `SearchTask` can't filter on `title`, which isn't marked `filterable`; add `filterable` to the search attribute of `SearchTask`'s `title` field"
		return
	}
	assert false, 'filtering on an unmarked field returned no error'
}

// uuidv7 returns a version 7 UUID of the millisecond ms whose random bits
// end with n, as two UUIDs made a moment apart share all but their last
// group.
fn uuidv7(ms u64, n u8) string {
	mut b := []u8{len: 16}
	for i in 0 .. 6 {
		b[i] = u8(ms >> (40 - 8 * i))
	}
	b[6], b[7], b[8], b[15] = 0x7a, 0x10, 0x8f, n
	h := b.hex()
	return h[..8] + '-' + h[8..12] + '-' + h[12..16] + '-' + h[16..20] + '-' + h[20..]
}

fn test_uuid_keys_filter_and_come_back_typed() {
	each_search_database(fn (d SearchDatabase) ! {
		a, b := uuidv7(1733000000000, 1), uuidv7(1733000000000, 2)
		ctx := laraveltest.new(laravel.Options{
			drivers:    search_drivers
			searchable: [search.searchable[Ticket]()]
			env:        search_env(d.url, {})
		}, laraveltest.Setup{}).context()
		schema.drop_if_exists(ctx, 'searchtest_tickets')!
		schema.create(ctx, 'searchtest_tickets', fn (mut table schema.Blueprint) {
			table.string('id').primary()
			table.string('subject')
			table.timestamps()
		})!
		for row in [Ticket{
			id:      a
			subject: 'Printer jammed'
		}, Ticket{
			id:      b
			subject: 'Printer offline'
		}, Ticket{
			id:      uuidv7(1733000000001, 1)
			subject: 'Duplicate of ' + b
		}] {
			mut t := row
			model.create(ctx, mut t)!
		}

		// A filter on the key takes the key's type, and keys returns it,
		// newest first...
		found := search.query[Ticket]('printer').where_in('id', [db.Value(a)]).get(ctx)!
		assert found.map(it.subject) == ['Printer jammed']
		keys := search.query[Ticket]('printer').keys(ctx)!
		assert keys == [db.Value(b), a]
		// ...and a search for a key is a text search, which finds only the
		// ticket whose text holds it.
		by_key := search.query[Ticket](b).get(ctx)!
		assert by_key.map(it.subject) == ['Duplicate of ' + b]
	})
}

// Note is a note that Laravel embeds: the Go port's
// search/semantic_test.go.
struct Note {
pub mut:
	id         i64
	title      string    @[laravel.search.Field('text')]
	body       string    @[laravel.search.Field('text')]
	category   string    @[laravel.search.Field('filterable')]
	views      i64
	created_at time.Time @[laravel.search.Field('sortable')]
	updated_at time.Time
}

fn (n Note) table_name() string {
	return 'searchtest_notes'
}

fn (n Note) search_embedding_dimensions() int {
	return 4
}

// TitledNote is a note whose embedding is of its title alone.
struct TitledNote {
pub mut:
	id         i64
	title      string    @[laravel.search.Field('text')]
	body       string    @[laravel.search.Field('text')]
	category   string    @[laravel.search.Field('filterable')]
	views      i64
	created_at time.Time @[laravel.search.Field('sortable')]
	updated_at time.Time
}

fn (n TitledNote) table_name() string {
	return 'searchtest_notes'
}

fn (n TitledNote) search_index() string {
	return 'titled_notes'
}

fn (n TitledNote) search_embedding_dimensions() int {
	return 4
}

fn (n TitledNote) search_embedding_input() string {
	return 'Title: ' + n.title
}

// topics are the words that Keywords counts, one topic for each of an
// embedding's first three dimensions.
const topics = [['pasta', 'carbonara', 'spaghetti'], ['dessert', 'cake', 'chocolate', 'sweet'],
	['trip', 'travel', 'flight', 'japan']]

// Keywords is an embedder whose embedding of a text counts the text's
// words of each topic, with 1 in a fourth dimension, so similar topics
// have similar embeddings. It records the texts of each call.
struct Keywords {
	state &KeywordCalls = &KeywordCalls{}
}

@[heap]
struct KeywordCalls {
mut:
	mu    &sync.Mutex = sync.new_mutex()
	calls [][]string
}

fn (k Keywords) embed(_ context.Context, texts []string) ![]db.Vector {
	mut st := k.state
	st.mu.lock()
	st.calls << texts.clone()
	st.mu.unlock()
	mut vectors := []db.Vector{}
	for text in texts {
		mut v := [f32(0), 0, 0, 1]
		mut word := []rune{}
		for r in (text.to_lower() + ' ').runes() {
			if r.str().to_lower() != r.str().to_upper() {
				word << r
				continue
			}
			w := word.string()
			for topic, words in topics {
				if w in words {
					v[topic] += 1
				}
			}
			word = []rune{}
		}
		vectors << db.Vector{
			components: v
		}
	}
	return vectors
}

// batches returns the number of texts of each call, and forgets the
// calls.
fn (k Keywords) batches() []int {
	mut st := k.state
	st.mu.lock()
	defer {
		st.mu.unlock()
	}
	sizes := st.calls.map(it.len)
	st.calls = [][]string{}
	return sizes
}

fn (k Keywords) calls() [][]string {
	mut st := k.state
	st.mu.lock()
	defer {
		st.mu.unlock()
	}
	return st.calls.clone()
}

// mariadb_has_vectors reports whether a MariaDB server is 11.7 or later.
fn mariadb_has_vectors(ctx context.Context) !bool {
	version := db.select_one[string](ctx, 'select version()')!
	parts := version.all_before('-').split('.')
	major := parts[0].int()
	minor := if parts.len > 1 { parts[1].int() } else { 0 }
	return major > 11 || (major == 11 && minor >= 7)
}

type VectorTest = fn (client &laraveltest.Client) !

// each_vector_database runs test on PostgreSQL with pgvector and on
// MariaDB 11.7 or later, when their URLs are set, with an empty notes
// table and an application on it whose embedder is embedder, with
// changes to its environment.
fn each_vector_database(embedder ?search.Embedder, changes map[string]string, test VectorTest) {
	for d in search_databases() {
		if d.url == '' || d.name !in ['postgres', 'mariadb'] {
			continue
		}
		ctx := open_search_database(d.url) or { panic('${d.name}: ${err.msg()}') }
		if d.name == 'mariadb' && !(mariadb_has_vectors(ctx) or { false }) {
			eprintln('skipped ${d.name}: this MariaDB is older than 11.7')
			continue
		}
		create_notes(ctx) or { panic('${d.name}: ${err.msg()}') }
		client := laraveltest.new(laravel.Options{
			drivers:         search_drivers
			searchable:      [search.searchable[Note](), search.searchable[TitledNote](),
				search.searchable[SearchPost]()]
			search_embedder: embedder
			env:             search_env(d.url, changes)
		}, laraveltest.Setup{})
		test(client) or { assert false, '${d.name}: ${err.msg()}' }
	}
}

fn create_notes(ctx context.Context) ! {
	if db.dialect_of(ctx)! == .postgres {
		schema.ensure_vector_extension(ctx)!
	}
	schema.drop_if_exists(ctx, 'searchtest_notes')!
	schema.create(ctx, 'searchtest_notes', fn (mut table schema.Blueprint) {
		table.id()
		table.string('title')
		table.text('body')
		table.string('category')
		table.big_integer('views').default(0)
		table.vector('embedding', 4).nullable()
		table.timestamps()
	})!
}

// seed_notes creates four notes: one about carbonara for dinner, a
// chocolate cake, spaghetti for dessert, and a trip to Japan.
fn seed_notes(ctx context.Context) ![]Note {
	mut notes := [
		Note{
			title:    'How I make carbonara'
			body:     'Guanciale and eggs.'
			category: 'dinner'
		},
		Note{
			title:    'Chocolate cake'
			body:     'A sweet dessert.'
			category: 'dessert'
		},
		Note{
			title:    'Spaghetti for dessert'
			body:     'Pasta with chocolate.'
			category: 'dessert'
		},
		Note{
			title:    'Packing for Japan'
			body:     'A trip by flight.'
			category: 'travel'
		},
	]
	for i in 0 .. notes.len {
		model.create(ctx, mut notes[i])!
	}
	return notes
}

fn note_titles(notes []Note) []string {
	return notes.map(it.title)
}

// embedding_of returns the embedding column of the note with id, which
// is empty when it's NULL.
fn embedding_of(ctx context.Context, id i64) ![]f32 {
	row := db.table('searchtest_notes').where('id', '=', id).select('embedding').first[NoteEmbedding](ctx)!
	return row.embedding
}

struct NoteEmbedding {
	embedding []f32
}

struct SemanticCase {
	name  string
	query search.SearchBuilder[Note]
	want  []string
}

fn test_semantic_searches_rank_notes_by_meaning() {
	embedder := Keywords{}
	each_vector_database(embedder, {}, fn [embedder] (client &laraveltest.Client) ! {
		ctx := client.context()
		notes := seed_notes(ctx)!

		// Each create embedded its note's text fields, joined with a blank
		// line, and stored the embedding without dispatching an update...
		assert embedding_of(ctx, notes[2].id)! == [f32(2), 2, 0, 1]
		assert embedder.batches() == [1, 1, 1, 1]

		// "pasta" embeds as [1 0 0 1]: the carbonara note's similarity is
		// 1, the spaghetti note's 0.71, the Japan note's 0.22, and the
		// cake's 0.17...
		pasta := search.query[Note]('pasta')
		dessert := search.query[Note]('dessert')
		cases := [
			SemanticCase{'at least 0.4 similar, by default', pasta.semantic(), [
				'How I make carbonara',
				'Spaghetti for dessert',
			]},
			SemanticCase{'at least 0.8 similar', pasta.semantic().min_similarity(0.8), [
				'How I make carbonara',
			]},
			SemanticCase{'at least 0.2 similar', pasta.semantic().min_similarity(0.2), [
				'How I make carbonara',
				'Spaghetti for dessert',
				'Packing for Japan',
			]},
			SemanticCase{'desserts only', pasta.semantic().where_eq('category', 'dessert'), [
				'Spaghetti for dessert',
			]},
			SemanticCase{'limited', pasta.semantic().limit(1), ['How I make carbonara']},
			// The text search matches only the spaghetti note's body, and
			// it's second semantically, so it scores 1/61 + 1/62 and comes
			// before the carbonara note's 1/61...
			SemanticCase{'hybrid', pasta.hybrid(), ['Spaghetti for dessert', 'How I make carbonara']},
			// "dessert" matches the spaghetti and cake notes' text, newest
			// first, and their embeddings in the other order, so they tie
			// unless a weight breaks it. The carbonara note is only 0.5
			// similar, so it comes last...
			SemanticCase{'hybrid tie, newest first', dessert.hybrid(), [
				'Spaghetti for dessert',
				'Chocolate cake',
				'How I make carbonara',
			]},
			SemanticCase{'hybrid weighing meaning twice', dessert.hybrid().weights(1, 2), [
				'Chocolate cake',
				'Spaghetti for dessert',
				'How I make carbonara',
			]},
			SemanticCase{'hybrid weighing text twice', dessert.hybrid().weights(2, 1), [
				'Spaghetti for dessert',
				'Chocolate cake',
				'How I make carbonara',
			]},
			SemanticCase{'hybrid limited', pasta.hybrid().limit(1), ['Spaghetti for dessert']},
		]
		for c in cases {
			got := c.query.get(ctx) or { return error('${c.name}: ${err.msg()}') }
			assert note_titles(got) == c.want, '${c.name}: found ${note_titles(got)}'
		}

		keys := pasta.hybrid().keys(ctx)!
		assert keys == [db.Value(notes[2].id), notes[0].id]

		page := pasta.semantic().paginate(ctx, pagination.Page{ number: 2, size: 1 })!
		assert page.total() == 2
		assert note_titles(page.items()) == ['Spaghetti for dessert']
		hybrid := pasta.hybrid().paginate(ctx, pagination.Page{ number: 2, size: 1 })!
		assert hybrid.total() == 2
		assert note_titles(hybrid.items()) == ['How I make carbonara']
		simple := pasta.hybrid().simple_paginate(ctx, pagination.Page{ number: 1, size: 1 })!
		assert simple.has_more_pages()
		assert note_titles(simple.items()) == ['Spaghetti for dessert']
		// A page past the last match, such as one a reader typed into the
		// URL, is empty, and still counts the matches...
		for number in [3, 11] {
			past := pasta.hybrid().paginate(ctx, pagination.Page{ number: number, size: 100 })!
			assert past.total() == 2, 'page ${number}'
			assert past.items().len == 0, 'page ${number}'
		}
		past_simple := pasta.hybrid().simple_paginate(ctx, pagination.Page{ number: 11, size: 100 })!
		assert !past_simple.has_more_pages()
		assert past_simple.items().len == 0
		// The searches embedded only their terms...
		assert embedder.batches().all(it == 1)
	})
}

fn test_syncing_embeds_notes() {
	embedder := Keywords{}
	each_vector_database(embedder, {}, fn [embedder] (client &laraveltest.Client) ! {
		ctx := client.context()
		mut notes := seed_notes(ctx)!
		embedder.batches()

		// An update of a field that isn't marked keeps the embedding, and
		// one of a text field embeds the note again...
		model.update(ctx, mut notes[0], {
			'views': db.Value(10)
		})!
		assert embedder.batches() == []
		model.update(ctx, mut notes[0], {
			'title': db.Value('Chocolate carbonara')
		})!
		assert embedding_of(ctx, notes[0].id)! == [f32(1), 1, 0, 1]

		// Import embeds every row, 100 at a time...
		mut many := []Note{len: 150, init: Note{
			title:    'Travel diary'
			body:     'A trip.'
			category: 'travel'
		}}
		model.create_many(search.muted(ctx), mut many)!
		embedder.batches()
		client.command('search:import Note').assert_successful().assert_error_output_contains('154 `Note` rows embedded.')
		assert embedder.batches() == [100, 54]
		last := model.query[Note]().order_by_desc('id').first(ctx)!
		assert embedding_of(ctx, last.id)! == [f32(0), 0, 2, 1]

		// A note without text has nothing to embed, so its embedding is
		// NULL, after an update and after a fresh import...
		model.update(ctx, mut notes[1], {
			'title': db.Value('')
			'body':  db.Value('')
		})!
		assert embedder.batches() == []
		assert embedding_of(ctx, notes[1].id)! == []
		db.table('searchtest_notes').where('id', '=', notes[1].id).update(ctx, {
			'embedding': db.vector([f32(1), 0, 0, 1])
		})!
		client.command('search:import Note --fresh').assert_successful()
		embedder.batches()
		assert embedding_of(ctx, notes[1].id)! == []

		// search.sync embeds the rows again, and search_embedding_input
		// says what to embed...
		search.sync_query(ctx, model.query[Note]().where_in('id', [db.Value(notes[0].id),
			notes[3].id]))!
		assert embedder.batches() == [2]
		search.sync(ctx, [TitledNote{
			id:       notes[3].id
			title:    notes[3].title
			body:     notes[3].body
			category: notes[3].category
		}])!
		assert embedder.calls() == [['Title: Packing for Japan']]

		// event.muted and search.muted skip the embedding with the sync...
		model.update(event.muted(ctx), mut notes[2], {
			'title': db.Value('Spaghetti')
		})!
		assert embedding_of(ctx, notes[2].id)! == [f32(2), 2, 0, 1]
	})
}

fn test_the_discard_engine_embeds_nothing() {
	embedder := Keywords{}
	each_vector_database(embedder, {
		'SEARCH_ENGINE': 'discard'
	}, fn [embedder] (client &laraveltest.Client) ! {
		ctx := client.context()
		mut notes := seed_notes(ctx)!
		model.update(ctx, mut notes[0], {
			'title': db.Value('Carbonara again')
		})!
		search.sync_query(ctx, model.query[Note]())!
		client.command('search:import Note').assert_successful().assert_error_output_contains("The `discard` engine keeps no indexes, so there's nothing to do.")
		found := search.query[Note]('pasta').semantic().get(ctx)!
		assert found.len == 0
		hybrid := search.query[Note]('pasta').hybrid().get(ctx)!
		assert hybrid.len == 0

		// The discard engine keeps nothing, so a test on it never calls the
		// application's embedder...
		assert embedder.batches() == []
		assert embedding_of(ctx, notes[0].id)! == []
	})
}

fn test_semantic_searches_explain_mistakes() {
	each_vector_database(Keywords{}, {}, fn (client &laraveltest.Client) ! {
		ctx := client.context()
		pasta := search.query[Note]('pasta')
		cases := [
			SemanticCase{'order', pasta.semantic().latest('created_at'), [
				"a semantic search of `Note` ranks its matches by similarity, so it can't also order them by `created_at`; remove order_by, latest, or oldest, or search with text alone",
			]},
			SemanticCase{'hybrid order', pasta.order_by('created_at').hybrid(), [
				"a hybrid search of `Note` ranks its matches by similarity, so it can't also order them by `created_at`",
			]},
			SemanticCase{'similarity', pasta.semantic().min_similarity(1.5), [
				'min_similarity takes a cosine similarity from 0 to 1, but the search of `Note` passed 1.5',
			]},
			SemanticCase{'similarity of a text search', pasta.min_similarity(0.5), [
				'min_similarity sets the least similarity of a semantic or hybrid search, but the search of `Note` is a text search',
			]},
			SemanticCase{'weights of a semantic search', pasta.semantic().weights(1, 2), [
				'the search of `Note` is a semantic search; call hybrid in place of semantic, or remove weights',
			]},
			SemanticCase{'weights', pasta.hybrid().weights(0, 1), [
				'weights takes positive weights, but the search of `Note` passed 0 and 1',
			]},
			SemanticCase{'blank semantic', search.query[Note](' ').semantic(), [
				'so it needs terms; run a text search when the terms are empty',
			]},
			SemanticCase{'blank hybrid', search.query[Note]('').hybrid(), [
				'so it needs terms; run a text search when the terms are empty',
			]},
		]
		for c in cases {
			c.query.get(ctx) or {
				assert err.msg().contains(c.want[0]), '${c.name}: ${err.msg()}'
				continue
			}
			assert false, '${c.name}: the search returned no error'
		}
		search.query[SearchPost]('pasta').semantic().get(ctx) or {
			assert err.msg().contains("Laravel doesn't embed `SearchPost`; give it a search_embedding_dimensions method"), err.msg()
			return
		}
		assert false, 'a semantic search of a model without an embedding returned no error'
	})
}

fn test_semantic_searches_need_an_embedder() {
	each_vector_database(none, {}, fn (client &laraveltest.Client) ! {
		ctx := client.context()
		want := 'needs embeddings, and the application has no embedder; set laravel.Options.search_embedder to a search.Embedder that calls your embedding provider'
		mut failed := false
		search.query[Note]('pasta').semantic().get(ctx) or {
			assert err.msg().contains('a semantic search of `Note` ' + want), err.msg()
			failed = true
		}
		assert failed
		mut n := Note{
			title:    'Carbonara'
			body:     'Eggs.'
			category: 'dinner'
		}
		model.create(search.muted(ctx), mut n)!
		search.sync(ctx, [n]) or {
			assert err.msg().contains('a sync of `Note` ' + want), err.msg()
			return
		}
		assert false, 'syncing a note without an embedder returned no error'
	})
}

fn test_semantic_searches_need_vectors() {
	each_search_database(fn (d SearchDatabase) ! {
		if d.name in ['postgres', 'mariadb'] {
			// The database runs semantic searches.
			return
		}
		client := laraveltest.new(laravel.Options{
			drivers:         search_drivers
			searchable:      [search.searchable[Note]()]
			search_embedder: Keywords{}
			env:             search_env(d.url, {})
		}, laraveltest.Setup{})
		database := if d.name == 'sqlite' { 'SQLite' } else { 'MySQL' }
		want := 'the `database` engine runs a semantic search of `Note` on PostgreSQL with pgvector and on MariaDB 11.7 or later, but the database is ${database}'
		search.query[Note]('pasta').semantic().get(client.context()) or {
			assert err.msg().contains(want), err.msg()
			return
		}
		assert false, 'a semantic search returned no error'
	})
}

// The Go port's search/engines_test.go: the meilisearch, typesense and
// turbopuffer engines against fakes of their APIs.

// canonical returns a JSON value with every object's keys sorted, so two
// documents compare whatever the order of their members.
fn canonical(v jinja.Value) jinja.Value {
	if v.kind() == .map {
		mut keys := search.json_keys(v)
		keys.sort()
		mut m := jinja.new_value_map()
		for key in keys {
			m.insert(jinja.from_str(key), canonical(search.json_get(v, key)))
		}
		return jinja.from_map(m)
	}
	if v.kind() == .seq {
		return jinja.from_seq(search.json_items(v).map(canonical(it)))
	}
	return v
}

fn canonical_json(text string) string {
	v := jinja.from_json(text) or { return 'not JSON: ${text}' }
	return jinja.marshal(canonical(v)) or { '' }
}

// assert_json fails unless the JSON body equals want, whatever the order
// of its objects' members.
fn assert_json(what string, body string, want string) {
	got := canonical_json(body)
	expected := canonical_json(want)
	assert got == expected, '${what} is\n${body}\nwant\n${want}'
}

fn route_of(req &httpclienttest.Request) string {
	u := urllib.parse(req.url) or { return req.method + ' ' + req.url }
	return req.method + ' ' + u.path
}

fn query_of(req &httpclienttest.Request) map[string]string {
	u := urllib.parse(req.url) or { return {} }
	mut out := map[string]string{}
	for key, list in u.query().to_map() {
		out[key] = if list.len > 0 { list[0] } else { '' }
	}
	return out
}

// sent returns the requests that f recorded whose method and URL path are
// route, such as POST /indexes/posts/search.
fn sent(f &httpclienttest.Fake, route string) []&httpclienttest.Request {
	return f.sent().filter(route_of(it) == route)
}

fn json_answer(text string) httpclienttest.Response {
	return httpclienttest.text(text).with_header('Content-Type', 'application/json')
}

type Route = fn (req &httpclienttest.Request) httpclienttest.Answer

// engine_client returns a test client of an application on SQLite whose
// environment changes point at a search engine, with a fake HTTP client
// that answers each request with route.
fn engine_client(changes map[string]string, route Route) (&laraveltest.Client, &httpclienttest.Fake) {
	d := sqlite_search_database()
	open_search_database(d.url) or { panic(err) }
	client := search_client(d.url, changes)
	mut fake := httpclienttest.new(client.context())
	fake.prevent_stray_requests().respond('*', httpclienttest.answer_func(route))
	return client, fake
}

const seeded_unix = seeded_at.unix().str()

fn searched_titles(posts []SearchPost) []string {
	return posts.map(it.title)
}

// MeiliIndexes answers Meilisearch's index and settings requests as a
// server that holds the indexes and settings they create, which start
// with Meilisearch's default settings.
@[heap]
struct MeiliIndexes {
mut:
	mu       &sync.Mutex = sync.new_mutex()
	settings map[string]map[string]jinja.Value
}

// answer answers req, or returns none when it isn't an index's or its
// settings' request.
fn (mut m MeiliIndexes) answer(req &httpclienttest.Request) ?httpclienttest.Response {
	m.mu.lock()
	defer {
		m.mu.unlock()
	}
	route := route_of(req)
	rest_of_route := route[req.method.len + 1..]
	is_index := rest_of_route.starts_with('/indexes/')
	path := rest_of_route.all_after('/indexes/')
	name := path.all_before('/')
	rest := if path.contains('/') { path.all_after('/') } else { '' }
	if route == 'POST /indexes' {
		uid := search.json_get(jinja.from_json(req.body.bytestr()) or { jinja.none_value },
			'uid').as_str() or { '' }
		m.settings[uid] = {
			'searchableAttributes': search.json_strings(['*'])
			'filterableAttributes': search.json_strings([])
			'sortableAttributes':   search.json_strings([])
			'rankingRules':         search.json_strings(['words', 'typo', 'proximity',
				'attributeRank', 'sort', 'wordPosition', 'exactness'])
			'embedders':            search.json_object({})
		}
		return json_answer('{"taskUid":1}').with_status(202)
	}
	if route.starts_with('GET /tasks/') {
		return json_answer('{"status":"succeeded"}')
	}
	if !is_index || (rest != '' && rest != 'settings') {
		return none
	}
	if name !in m.settings {
		return json_answer('{"message":"Index not found.","code":"index_not_found"}').with_status(404)
	}
	if req.method == 'GET' && rest == '' {
		return json_answer('{"uid":"${name}"}')
	}
	if req.method == 'GET' {
		return json_answer(jinja.marshal(search.json_object(m.settings[name])) or { '' })
	}
	if req.method == 'PATCH' {
		changes := jinja.from_json(req.body.bytestr()) or { jinja.none_value }
		mut held := m.settings[name].clone()
		for key in search.json_keys(changes) {
			value := search.json_get(changes, key)
			if key != 'embedders' {
				held[key] = value
				continue
			}
			// Meilisearch answers with each embedder's API key masked, and
			// merges embedders by name, removing a null one.
			mut embedders := map[string]jinja.Value{}
			current := held['embedders'] or { search.json_object({}) }
			for embedder in search.json_keys(current) {
				embedders[embedder] = search.json_get(current, embedder)
			}
			for embedder in search.json_keys(value) {
				settings := search.json_get(value, embedder)
				if settings.is_none() {
					embedders.delete(embedder)
					continue
				}
				mut masked := settings
				if key_text := search.json_get(settings, 'apiKey').as_str() {
					masked = search.json_merged(settings, {
						'apiKey': jinja.from_str(key_text[..3] + '...')
					})
				}
				embedders[embedder] = masked
			}
			held['embedders'] = search.json_object(embedders)
		}
		m.settings[name] = held
		return json_answer('{"taskUid":2}').with_status(202)
	}
	if req.method == 'DELETE' && rest == '' {
		m.settings.delete(name)
		return json_answer('{"taskUid":3}').with_status(202)
	}
	return none
}

fn meili_env(changes map[string]string) map[string]string {
	mut env := {
		'SEARCH_ENGINE':    'meilisearch'
		'MEILISEARCH_HOST': 'http://meili.test'
		'MEILISEARCH_KEY':  'secret'
	}
	for k, v in changes {
		env[k] = v
	}
	return env
}

fn test_meilisearch_sets_up_its_own_embedder() ! {
	mut indexes := &MeiliIndexes{}
	route := fn [mut indexes] (req &httpclienttest.Request) httpclienttest.Answer {
		if answer := indexes.answer(req) {
			return answer
		}
		return json_answer('{"taskUid":1}').with_status(202)
	}
	client, http := engine_client(meili_env({
		'MEILISEARCH_EMBEDDING_SOURCE':  'openAi'
		'MEILISEARCH_EMBEDDING_MODEL':   'text-embedding-3-small'
		'MEILISEARCH_EMBEDDING_API_KEY': 'sk-secret'
	}), route)
	ctx := client.context()

	// The embedder embeds the post's text fields joined with blank
	// lines...
	client.command('search:index SearchPost').assert_successful()
	settings := sent(http, 'PATCH /indexes/searchtest_posts/settings')
	assert settings.len == 1
	sent_settings := jinja.from_json(settings[0].body.bytestr())!
	assert_json('the embedders', jinja.marshal(search.json_get(sent_settings, 'embedders'))!,
		'{"laravel":{"source":"openAi","model":"text-embedding-3-small","apiKey":"sk-secret","documentTemplate":"{{doc.title}}\\n\\n{{doc.slug}}\\n\\n{{doc.body}}"}}')

	// Meilisearch masks the API key it answers with, so a second run
	// compares the embedder's other settings, and sends the settings
	// without it, so Meilisearch doesn't embed every document again...
	client.command('search:index SearchPost').assert_successful().assert_error_output_contains('Index `searchtest_posts` synced.')
	again := sent(http, 'PATCH /indexes/searchtest_posts/settings')
	assert again.len == 2
	assert !again[1].body.bytestr().contains('embedders'), again[1].body.bytestr()

	// ...nor does a new API key alone, which Laravel can't compare...
	other, other_http := engine_client(meili_env({
		'MEILISEARCH_EMBEDDING_SOURCE':  'openAi'
		'MEILISEARCH_EMBEDDING_MODEL':   'text-embedding-3-small'
		'MEILISEARCH_EMBEDDING_API_KEY': 'sk-other'
	}), route)
	other.command('search:index SearchPost').assert_successful().assert_error_output_contains('Index `searchtest_posts` synced.')
	other_settings := sent(other_http, 'PATCH /indexes/searchtest_posts/settings')
	assert other_settings.len == 1
	assert !other_settings[0].body.bytestr().contains('embedders')

	search.query[SearchPost]('pasta recipes').semantic().get(ctx)!
	assert_json('the semantic search', sent(http, 'POST /indexes/searchtest_posts/search')[0].body.bytestr(),
		'{"q":"pasta recipes","hybrid":{"embedder":"laravel","semanticRatio":1},"page":1,"hitsPerPage":1000}')

	// Without MEILISEARCH_EMBEDDING_SOURCE, the embedder search:index set
	// up goes...
	plain, plain_http := engine_client(meili_env({}), route)
	plain.command('search:index SearchPost').assert_successful().assert_error_output_contains('Index `searchtest_posts` synced.')
	removed := sent(plain_http, 'PATCH /indexes/searchtest_posts/settings')
	assert removed.len == 1
	without := jinja.from_json(removed[0].body.bytestr())!
	assert_json('the embedders without MEILISEARCH_EMBEDDING_SOURCE', jinja.marshal(search.json_get(without,
		'embedders'))!, '{"laravel":null}')
}

fn test_meilisearch_writes_marked_fields_and_translates_searches() ! {
	mut indexes := &MeiliIndexes{}
	client, http := engine_client(meili_env({}), fn [mut indexes] (req &httpclienttest.Request) httpclienttest.Answer {
		if answer := indexes.answer(req) {
			return answer
		}
		if route_of(req) == 'POST /indexes/searchtest_posts/search' {
			// The index is behind the database: it still holds post 99.
			return json_answer('{"hits":[{"id":3},{"id":99},{"id":2}],"totalHits":3,"facetDistribution":{"user_id":{"1":1,"2":1}}}')
		}
		return json_answer('{"taskUid":1}').with_status(202)
	})
	ctx := client.context()
	posts := seed_posts(ctx)!.posts

	upserts := sent(http, 'POST /indexes/searchtest_posts/documents')
	assert upserts.len == 4, 'sent ${upserts.len} upserts, want one for each of the 4 posts'
	assert upserts[0].url == 'http://meili.test/indexes/searchtest_posts/documents?primaryKey=id'
	assert upserts[0].has_header('Authorization', 'Bearer secret')
	assert_json('the first upsert', upserts[0].body.bytestr(), '[{"id":1,"user_id":1,"title":"Hello World","slug":"hello-world","body":"A first post.","published":true,"created_at":${seeded_unix}}]')

	model.delete(ctx, posts[0])!
	deletes := sent(http, 'POST /indexes/searchtest_posts/documents/delete-batch')
	assert deletes.len == 1
	assert_json('the delete', deletes[0].body.bytestr(), '[1]')

	found := search.query[SearchPost]('carbonara').where_eq('published', true).where_in('user_id',
		[db.Value(1), 2]).where_ge('created_at', seeded_at).where_ne('slug', 'say "hi" \\ now').where_lt('slug',
		'z').order_by_desc('created_at').limit(20).with(['user']).get(ctx)!
	assert searched_titles(found) == ['Weeknight dinners', 'Carbonara at home'], 'found ${searched_titles(found)}, want the engine\'s order without post 99, whose row is gone'
	user := found[0].user or { return error('with loaded no user') }
	assert user.name == 'Abigail'
	searches := sent(http, 'POST /indexes/searchtest_posts/search')
	assert_json('the search', searches[0].body.bytestr(), '{"q":"carbonara","filter":"published=true AND user_id IN [1, 2] AND created_at>=${seeded_unix} AND slug!=\\"say \\\\\\"hi\\\\\\" \\\\\\\\ now\\" AND slug<\\"z\\"","sort":["created_at:desc","id:desc"],"page":1,"hitsPerPage":20}')

	page := search.query[SearchPost]('carbonara').paginate(ctx, pagination.Page{ number: 2, size: 2 })!
	assert page.total() == 3
	search.query[SearchPost]('carbonara').simple_paginate(ctx, pagination.Page{ number: 2, size: 2 })!
	paged := sent(http, 'POST /indexes/searchtest_posts/search')
	assert_json("the page's search", paged[1].body.bytestr(), '{"q":"carbonara","page":2,"hitsPerPage":2}')
	assert_json("the simple page's search", paged[2].body.bytestr(), '{"q":"carbonara","offset":2,"limit":3}')

	keys := search.query[SearchPost]('carbonara').keys(ctx)!
	assert keys == [db.Value(i64(3)), i64(99), i64(2)]

	// The application's options replace Laravel's parameters, filter
	// included...
	raw := search.query[SearchPost]('carbonara').where_eq('user_id', 1).options({
		'facets': search.json_strings(['user_id'])
		'filter': jinja.from_str('published = true OR user_id = 2')
	}).raw(ctx)!
	assert search.json_has(raw, 'facetDistribution')
	with_options := sent(http, 'POST /indexes/searchtest_posts/search')
	assert_json('the search with options', with_options.last().body.bytestr(), '{"q":"carbonara","filter":"published = true OR user_id = 2","facets":["user_id"],"page":1,"hitsPerPage":1000}')

	client.command('search:index').assert_successful().assert_error_output_contains('Index `searchtest_posts` synced.')
	created := sent(http, 'POST /indexes')
	assert_json('the index', created[0].body.bytestr(), '{"uid":"searchtest_posts","primaryKey":"id"}')
	// The new index's settings exist once its creation task is done...
	all := http.sent()
	mut creation := -1
	mut read := -1
	for i, req in all {
		if creation < 0 && route_of(req) == 'POST /indexes' {
			creation = i
		}
		if read < 0 && route_of(req) == 'GET /indexes/searchtest_posts/settings' {
			read = i
		}
	}
	assert creation >= 0 && read > creation && route_of(all[creation + 1]) == 'GET /tasks/1'
	settings := sent(http, 'PATCH /indexes/searchtest_posts/settings')
	assert settings.len == 1
	// ...and the command waits for the settings task, so a search right
	// after a deploy uses the new settings...
	mut patch := -1
	for i, req in all {
		if voidptr(req) == voidptr(settings[0]) {
			patch = i
		}
	}
	assert patch >= 0 && patch + 1 < all.len && route_of(all[patch + 1]) == 'GET /tasks/2'
	assert_json('the settings', settings[0].body.bytestr(), '{"searchableAttributes":["title","slug","body"],"filterableAttributes":["id","user_id","slug","published","created_at"],"sortableAttributes":["id","created_at"],"rankingRules":["sort","words","typo","proximity","attributeRank","wordPosition","exactness"]}')

	// A second run creates no index, and sends the settings again, with
	// sort still first among the ranking rules...
	client.command('search:index SearchPost').assert_successful().assert_error_output_contains('Index `searchtest_posts` synced.')
	assert sent(http, 'POST /indexes').len == created.len
	second := sent(http, 'PATCH /indexes/searchtest_posts/settings')
	assert second.len == 2
	assert_json('the second settings', second[1].body.bytestr(), settings[0].body.bytestr())

	client.command('search:flush SearchPost').assert_successful().assert_error_output_contains('Index `searchtest_posts` flushed.')
	// Any name succeeds, so a deploy script that deletes an old index may
	// run again, but a missing index isn't reported as deleted...
	client.command('search:delete-index old_posts').assert_successful().assert_error_output_contains("Index `old_posts` doesn't exist, so there's nothing to delete.")
	client.command('search:delete-index SearchPost').assert_successful().assert_error_output_contains('Index `searchtest_posts` deleted.')
	// ...and a model that isn't searchable is named, with the searchable
	// models.
	client.command('search:index Nope').assert_failed().assert_error_output_contains('no searchable model is called `Nope`; the searchable models are `SearchPost`')
	assert sent(http, 'DELETE /indexes/searchtest_posts/documents').len == 1
	assert sent(http, 'DELETE /indexes/searchtest_posts').len == 1
	assert sent(http, 'DELETE /indexes/old_posts').len == 0
}

@[heap]
struct Flag {
mut:
	mu  &sync.Mutex = sync.new_mutex()
	set bool
}

fn (mut f Flag) store(value bool) {
	f.mu.lock()
	f.set = value
	f.mu.unlock()
}

fn (mut f Flag) load() bool {
	f.mu.lock()
	defer {
		f.mu.unlock()
	}
	return f.set
}

fn test_typesense_creates_the_collection_on_the_first_write_and_translates_searches() ! {
	mut exists := &Flag{}
	client, http := engine_client({
		'SEARCH_ENGINE':      'typesense'
		'TYPESENSE_HOST':     'typesense.test'
		'TYPESENSE_PORT':     '8108'
		'TYPESENSE_PROTOCOL': 'http'
		'TYPESENSE_API_KEY':  'xyz'
	}, fn [mut exists] (req &httpclienttest.Request) httpclienttest.Answer {
		match route_of(req) {
			'POST /collections/searchtest_posts/documents/import' {
				if !exists.load() {
					return json_answer('{"message":"Not Found"}').with_status(404)
				}
				return httpclienttest.text('{"success":true}')
			}
			'POST /collections' {
				exists.store(true)
				return json_answer('{}').with_status(201)
			}
			'GET /collections/searchtest_posts/documents/search' {
				return json_answer('{"found":3,"hits":[{"document":{"id":"3"}},{"document":{"id":"99"}},{"document":{"id":"2"}}]}')
			}
			'GET /collections/searchtest_posts' {
				// The title has a facet its attributes no longer give it,
				// and created_at is new...
				return json_answer('{"name":"searchtest_posts","fields":[
					{"name":"user_id","type":"int64","facet":true,"sort":false,"optional":false,"index":true},
					{"name":"title","type":"string","facet":true,"sort":false,"optional":false,"index":true},
					{"name":"slug","type":"string","facet":true,"sort":false,"optional":false},
					{"name":"body","type":"string","facet":false,"sort":false,"optional":false},
					{"name":"published","type":"bool","facet":true,"sort":false,"optional":false}]}')
			}
			'GET /collections/published_posts', 'GET /collections/counted_posts' {
				return json_answer('{"message":"Not Found"}').with_status(404)
			}
			else {}
		}
		return json_answer('{}')
	})
	ctx := client.context()
	posts := seed_posts(ctx)!.posts

	imports := sent(http, 'POST /collections/searchtest_posts/documents/import')
	assert imports.len == 5, 'sent ${imports.len} imports, want the first post\'s twice, around the collection\'s creation, then one for each other post'
	assert imports[0].url.ends_with('/collections/searchtest_posts/documents/import?action=upsert')
	assert imports[0].has_header('X-TYPESENSE-API-KEY', 'xyz')
	assert_json('the first import', imports[1].body.bytestr(), '{"id":"1","user_id":1,"title":"Hello World","slug":"hello-world","body":"A first post.","published":true,"created_at":${seeded_unix}}')
	collection := '{"name":"searchtest_posts","fields":[
		{"name":"user_id","type":"int64","facet":true,"sort":false,"optional":false},
		{"name":"title","type":"string","facet":false,"sort":false,"optional":false},
		{"name":"slug","type":"string","facet":true,"sort":false,"optional":false},
		{"name":"body","type":"string","facet":false,"sort":false,"optional":false},
		{"name":"published","type":"bool","facet":true,"sort":false,"optional":false},
		{"name":"created_at","type":"int64","facet":true,"sort":true,"optional":false}]}'
	assert_json('the collection', sent(http, 'POST /collections')[0].body.bytestr(), collection)

	model.delete(ctx, posts[0])!
	deletes := sent(http, 'DELETE /collections/searchtest_posts/documents')
	assert deletes.len == 1
	assert query_of(deletes[0])['filter_by'] or { '' } == 'id:=[`1`]'

	found := search.query[SearchPost]('carbonara').where_eq('published', true).where_in('user_id',
		[db.Value(1), 2]).where_ge('created_at', seeded_at).where_ne('slug', 'say "hi" \\ now').where_not_in('id',
		[db.Value(4)]).order_by_desc('created_at').limit(20).get(ctx)!
	assert searched_titles(found) == ['Weeknight dinners', 'Carbonara at home']
	want := {
		'q':                'carbonara'
		'query_by':         'title,slug,body'
		'query_by_weights': '3,1,1'
		'filter_by':        'published:=true && user_id:=[1, 2] && created_at:>=${seeded_unix} && slug:!=`say "hi" \\ now` && id:!=[`4`]'
		'sort_by':          'created_at:desc'
		'page':             '1'
		'per_page':         '20'
	}
	assert query_of(sent(http, 'GET /collections/searchtest_posts/documents/search')[0]) == want

	// Without a limit, get asks for the first 1,000 matches, 250 at a
	// time, and stops when a page has fewer.
	search.query[SearchPost]('carbonara').get(ctx)!
	searches := sent(http, 'GET /collections/searchtest_posts/documents/search')
	assert searches.len == 2
	assert query_of(searches[1])['per_page'] or { '' } == '250'
	assert query_of(searches[1])['page'] or { '' } == '1'

	// The application's options replace Laravel's parameters...
	search.query[SearchPost]('carbonara').where_eq('published', true).options({
		'filter_by': jinja.from_str('user_id:=2 || user_id:=3')
		'query_by':  jinja.from_str('title')
	}).get(ctx)!
	got := query_of(sent(http, 'GET /collections/searchtest_posts/documents/search').last())
	assert got['filter_by'] or { '' } == 'user_id:=2 || user_id:=3'
	assert got['query_by'] or { '' } == 'title'

	for q, message in {
		'order by id':  "search: Typesense keeps the key of collection searchtest_posts as each document's id, which it can't sort by; sort by a field marked `sortable`, such as `created_at`"
		'id above 1':   "search: Typesense keeps the key of collection searchtest_posts as each document's id, which it compares only as text; filter the key with where_eq, where_ne, where_in, or where_not_in"
		'backtick':     'search: Typesense can\'t filter by "a`b", because it has no way to escape its backtick'
	} {
		builder := match q {
			'order by id' { search.query[SearchPost]('carbonara').order_by('id') }
			'id above 1' { search.query[SearchPost]('carbonara').where_gt('id', 1) }
			else { search.query[SearchPost]('carbonara').where_eq('slug', 'a`b') }
		}
		builder.get(ctx) or {
			assert err.msg() == message, q
			continue
		}
		assert false, '${q} returned no error'
	}

	client.command('search:index').assert_successful()
	patches := sent(http, 'PATCH /collections/searchtest_posts')
	assert patches.len == 1
	// search:index adds the fields the collection lacks, optional because
	// the documents it already holds lack them, and leaves the others as
	// they are...
	assert_json("the collection's changes", patches[0].body.bytestr(), '{"fields":[
		{"name":"created_at","type":"int64","facet":true,"sort":true,"optional":true}]}')

	// search:flush deletes the documents and keeps the collection...
	client.command('search:flush SearchPost').assert_successful()
	flush := http.sent().last()
	assert flush.method == 'DELETE'
	assert flush.url == 'http://typesense.test:8108/collections/searchtest_posts/documents?truncate=true'
	assert sent(http, 'DELETE /collections/searchtest_posts').len == 0
}

fn test_turbopuffer_ranks_by_bm25_and_counts_the_matches() ! {
	// The namespace exists once a write sends its schema, and a delete
	// removes it.
	mut held := &Flag{}
	client, http := engine_client({
		'SEARCH_ENGINE':       'turbopuffer'
		'TURBOPUFFER_API_KEY': 'tpuf_test'
		'TURBOPUFFER_REGION':  'gcp-us-central1'
	}, fn [mut held] (req &httpclienttest.Request) httpclienttest.Answer {
		match route_of(req) {
			'GET /v1/namespaces/searchtest_posts/metadata' {
				if !held.load() {
					return json_answer('{"status":"error","error":"namespace not found"}').with_status(404)
				}
				return json_answer('{"approx_row_count":3}')
			}
			'POST /v2/namespaces/searchtest_posts' {
				if req.body.bytestr().contains('"schema"') {
					held.store(true)
				}
			}
			'DELETE /v2/namespaces/searchtest_posts' {
				held.store(false)
			}
			'POST /v2/namespaces/searchtest_posts/query' {
				if req.body.bytestr().contains('aggregate_by') {
					return json_answer('{"aggregations":{"count":3}}')
				}
				return json_answer('{"rows":[{"id":3,"$dist":1.5},{"id":99,"$dist":1.2},{"id":2,"$dist":0.9}]}')
			}
			else {}
		}
		return json_answer('{"status":"OK"}')
	})
	ctx := client.context()
	posts := seed_posts(ctx)!.posts

	mut writes := sent(http, 'POST /v2/namespaces/searchtest_posts')
	assert writes.len == 4
	assert writes[0].url == 'https://gcp-us-central1.turbopuffer.com/v2/namespaces/searchtest_posts'
	assert writes[0].has_header('Authorization', 'Bearer tpuf_test')
	namespace := '{"id":"uint","user_id":"int","title":{"type":"string","full_text_search":true},"slug":{"type":"string","full_text_search":true,"filterable":true},"body":{"type":"string","full_text_search":true},"published":"bool","created_at":"int"}'
	assert_json('the first write', writes[0].body.bytestr(), '{"upsert_rows":[{"id":1,"user_id":1,"title":"Hello World","slug":"hello-world","body":"A first post.","published":true,"created_at":${seeded_unix}}],"schema":${namespace}}')

	model.delete(ctx, posts[0])!
	writes = sent(http, 'POST /v2/namespaces/searchtest_posts')
	assert_json('the delete', writes.last().body.bytestr(), '{"deletes":[1]}')

	page := search.query[SearchPost]('carbonara').where_eq('published', true).where_in('id',
		[db.Value(2), 3, 99]).paginate(ctx, pagination.Page{ number: 1, size: 2 })!
	assert searched_titles(page.items()) == ['Weeknight dinners']
	assert page.total() == 3
	mut queries := sent(http, 'POST /v2/namespaces/searchtest_posts/query')
	filters := '["And",[["published","Eq",true],["id","In",[2,3,99]]]]'
	assert_json('the query', queries[0].body.bytestr(), '{"rank_by":["Sum",[["Product",3,["Sum",[["title","BM25","carbonara"],["title","BM25","carbonara",{"last_as_prefix":true}]]]],["Sum",[["slug","BM25","carbonara"],["slug","BM25","carbonara",{"last_as_prefix":true}]]],["Sum",[["body","BM25","carbonara"],["body","BM25","carbonara",{"last_as_prefix":true}]]]]],"filters":${filters},"limit":2}')
	assert_json('the count', queries[1].body.bytestr(), '{"aggregate_by":{"count":["Count"]},"filters":["And",[${filters},["Or",[["title","ContainsAnyToken","carbonara",{"last_as_prefix":true}],["slug","ContainsAnyToken","carbonara",{"last_as_prefix":true}],["body","ContainsAnyToken","carbonara",{"last_as_prefix":true}]]]]]}')

	// Only the last word matches as the start of a longer word, so a
	// whole word keeps its BM25 score...
	second := search.query[SearchPost]('weeknight  carb').get(ctx)!
	assert searched_titles(second) == ['Weeknight dinners', 'Carbonara at home']
	queries = sent(http, 'POST /v2/namespaces/searchtest_posts/query')
	assert_json('the query without a limit', queries.last().body.bytestr(), '{"rank_by":["Sum",[["Product",3,["Sum",[["title","BM25","weeknight  carb"],["title","BM25","carb",{"last_as_prefix":true}]]]],["Sum",[["slug","BM25","weeknight  carb"],["slug","BM25","carb",{"last_as_prefix":true}]]],["Sum",[["body","BM25","weeknight  carb"],["body","BM25","carb",{"last_as_prefix":true}]]]]],"limit":1000}')

	mut failed := false
	search.query[SearchPost]('carbonara').order_by_desc('created_at').get(ctx) or {
		assert err.msg() == "search: Turbopuffer can't order a search of namespace searchtest_posts with terms by `created_at`; Turbopuffer ranks a query by its text or by one attribute, not both, so remove order_by, or use another engine"
		failed = true
	}
	assert failed
	// A search without terms ranks by its one order, or by the key...
	search.query[SearchPost]('').order_by_desc('created_at').get(ctx)!
	assert_json('the query without terms', sent(http, 'POST /v2/namespaces/searchtest_posts/query').last().body.bytestr(),
		'{"rank_by":["created_at","desc"],"limit":1000}')
	search.query[SearchPost](' ').where_eq('published', true).get(ctx)!
	assert_json('the query without terms', sent(http, 'POST /v2/namespaces/searchtest_posts/query').last().body.bytestr(),
		'{"rank_by":["id","asc"],"limit":1000,"filters":["published","Eq",true]}')
	failed = false
	search.query[SearchPost]('').order_by('created_at').order_by('id').get(ctx) or {
		assert err.msg().contains('Turbopuffer orders a search of namespace searchtest_posts by one attribute')
		failed = true
	}
	assert failed
	before := sent(http, 'POST /v2/namespaces/searchtest_posts/query').len
	past := search.query[SearchPost]('carbonara').paginate(ctx, pagination.Page{ number: 1001, size: 10 })!
	assert past.items().len == 0
	assert past.total() == 3
	queries = sent(http, 'POST /v2/namespaces/searchtest_posts/query')
	assert queries.len == before + 1 && queries[before].body.bytestr().contains('aggregate_by'), 'the page past 10,000 sent ${queries.len - before} queries, want only the count'

	// The application's filters replace Laravel's in the query, and the
	// count is Laravel's own...
	search.query[SearchPost]('carbonara').where_eq('user_id', 1).options({
		'filters': jinja.from_json('["Or",[["published","Eq",true],["user_id","Eq",2]]]')!
	}).paginate(ctx, pagination.Page{ number: 1, size: 10 })!
	queries = sent(http, 'POST /v2/namespaces/searchtest_posts/query')
	query_filters := search.json_get(jinja.from_json(queries[queries.len - 2].body.bytestr())!,
		'filters')
	assert_json('the filters with the application\'s', jinja.marshal(query_filters)!, '["Or",[["published","Eq",true],["user_id","Eq",2]]]')
	count_filters := search.json_get(jinja.from_json(queries.last().body.bytestr())!, 'filters')
	assert_json('the count\'s filters', jinja.marshal(count_filters)!, '["And",[["user_id","Eq",1],["Or",[["title","ContainsAnyToken","carbonara",{"last_as_prefix":true}],["slug","ContainsAnyToken","carbonara",{"last_as_prefix":true}],["body","ContainsAnyToken","carbonara",{"last_as_prefix":true}]]]]]')

	held.store(false)
	client.command('search:index').assert_successful().assert_error_output_contains('Index `searchtest_posts` synced.')
	writes = sent(http, 'POST /v2/namespaces/searchtest_posts')
	assert_json("the index's schema", writes.last().body.bytestr(), '{"create_namespace":true,"schema":${namespace}}')
	// A second run sends the schema again, to the namespace that now
	// exists...
	client.command('search:index SearchPost').assert_successful().assert_error_output_contains('Index `searchtest_posts` synced.')
	again := sent(http, 'POST /v2/namespaces/searchtest_posts')
	assert again.len == writes.len + 1
	assert_json('the second schema', again.last().body.bytestr(), '{"schema":${namespace}}')

	client.command('search:flush SearchPost').assert_successful()
	deleted := http.sent().filter(it.method == 'DELETE').map(it.url)
	assert deleted == ['https://gcp-us-central1.turbopuffer.com/v2/namespaces/searchtest_posts']
}

// RecorderEngine is an engine that counts the documents it's given, and
// otherwise discards them.
struct RecorderEngine {
	search.DiscardEngine
	count &Counted = &Counted{}
}

@[heap]
struct Counted {
mut:
	mu &sync.Mutex = sync.new_mutex()
	n  int
}

fn (r RecorderEngine) upsert(_ context.Context, _ &search.SearchIndex, documents []search.SearchDocument) ! {
	mut c := r.count
	c.mu.lock()
	c.n += documents.len
	c.mu.unlock()
}

fn test_search_engine_is_chosen_by_name() ! {
	got := startup_error_with({
		'SEARCH_ENGINE': 'algolia'
	}, [search.searchable[SearchPost]()])
	assert got.contains('search: SEARCH_ENGINE is set to "algolia", which isn\'t a search engine: use database, discard, meilisearch, turbopuffer, typesense, or an engine in laravel.Options.search_engines'), got

	engine := RecorderEngine{}
	d := sqlite_search_database()
	open_search_database(d.url)!
	client := laraveltest.new(laravel.Options{
		drivers:        search_drivers
		searchable:     [search.searchable[SearchPost]()]
		search_engines: {
			'algolia': search.Engine(engine)
		}
		env:            search_env(d.url, {
			'SEARCH_ENGINE': 'algolia'
		})
	}, laraveltest.Setup{})
	seed_posts(client.context())!
	assert engine.count.n == 4
	found := search.query[SearchPost]('carbonara').get(client.context())!
	assert found.len == 0
}

fn startup_error_with(env map[string]string, models []search.Searchable) string {
	mut all := env.clone()
	all['APP_ENV'] = 'testing'
	laravel.new(laravel.Options{
		env:        all
		searchable: models
	}) or { return err.msg() }
	return ''
}

struct Logs {
mut:
	mu   &sync.Mutex = sync.new_mutex()
	text string
}

fn (mut l Logs) write(buf []u8) !int {
	l.mu.lock()
	l.text += buf.bytestr()
	l.mu.unlock()
	return buf.len
}

fn (mut l Logs) all() string {
	l.mu.lock()
	defer {
		l.mu.unlock()
	}
	return l.text
}

fn test_a_failed_sync_is_reported_and_the_write_succeeds() ! {
	d := sqlite_search_database()
	open_search_database(d.url)!
	mut logs := &Logs{}
	client := laraveltest.new(laravel.Options{
		drivers:        search_drivers
		searchable:     [search.searchable[SearchPost]()]
		search_engines: {
			'down': search.Engine(DownEngine{})
		}
		logger:         log.new(log.new_text_handler(logs))
		env:            search_env(d.url, {
			'SEARCH_ENGINE': 'down'
		})
	}, laraveltest.Setup{})
	ctx := client.context()

	// The row is saved whether or not the index takes it, so a write that
	// returned the sync's error would invite a retry that saves it
	// twice...
	mut outside := SearchPost{
		title:   'Outside a transaction'
		slug:    'outside'
		user_id: 1
	}
	model.create(ctx, mut outside)!
	// ...and the report names the fix, without --fresh, which embeds
	// every row again, for a model that doesn't embed...
	want := 'search: the write of SearchPost ${outside.id} is saved, but syncing it failed, so the index may not have it; sync the row again with search.sync, or run `search:import SearchPost`: the search service is down'
	assert logs.all().count('syncing it failed') == 1, logs.all()
	assert logs.all().contains(want), logs.all()
	db.transaction(ctx, fn (ctx context.Context) ! {
		mut inside := SearchPost{
			title:   'Inside a transaction'
			slug:    'inside'
			user_id: 1
		}
		model.create(ctx, mut inside)!
	})!
	model.update(ctx, mut outside, {
		'title': db.Value('Renamed')
	})!
	model.delete(ctx, outside)!
	assert model.query[SearchPost]().count(ctx)! == 1

	// An explicit sync still returns the engine's error...
	search.sync_query(ctx, model.query[SearchPost]()) or {
		assert err.msg().contains('the search service is down'), err.msg()
		return
	}
	assert false, 'search.sync_query returned no error'
}

// Article is a post whose documents hold its author's name, which isn't
// one of its columns.
struct Article {
pub mut:
	id         i64
	user_id    i64
	title      string
	slug       string
	body       string
	published  bool
	created_at time.Time
	updated_at time.Time
	user       ?&SearchAuthor @[laravel.model.BelongsTo]
}

struct ArticleDocument {
	title   string @[laravel.search.Field('text,weight=2')]
	author  string @[laravel.search.Field('text,filterable')]
	user_id i64    @[laravel.search.Field('filterable')]
}

fn (a Article) table_name() string {
	return 'searchtest_posts'
}

fn (a Article) search_index() string {
	return 'articles'
}

fn (a Article) search_indexed(q model.Builder[Article]) model.Builder[Article] {
	return q.where_eq('published', true).with(['user'])
}

fn (a Article) search_document(_ context.Context) !ArticleDocument {
	author := a.user or { return error('the article has no user') }
	return ArticleDocument{
		title:   a.title
		author:  author.name
		user_id: a.user_id
	}
}

fn test_document_structs_hold_the_fields_they_mark() ! {
	d := sqlite_search_database()
	open_search_database(d.url)!
	client := laraveltest.new(laravel.Options{
		drivers:    search_drivers
		searchable: [search.searchable_document[Article, ArticleDocument]()]
		env:        search_env(d.url, {})
	}, laraveltest.Setup{})
	ctx := client.context()
	mut taylor := SearchAuthor{
		name: 'Taylor'
	}
	model.create(ctx, mut taylor)!
	mut a := Article{
		user_id:   taylor.id
		title:     'Carbonara at home'
		published: true
	}
	model.create(ctx, mut a)!

	// The database engine searches the document's fields that are
	// columns.
	found := search.query[Article]('carbonara').where_eq('user_id', taylor.id).get(ctx)!
	assert found.len == 1
	mut failed := false
	search.query[Article]('carbonara').where_eq('author', 'Taylor').get(ctx) or {
		assert err.msg() == "search: the `database` engine searches `Article`'s table, which has no column `author` for `ArticleDocument`'s `author` field; filter and sort by fields that are columns of `Article`, or set SEARCH_ENGINE to an engine that keeps an index"
		failed = true
	}
	assert failed
	failed = false
	search.query[Article]('carbonara').where_eq('published', true).get(ctx) or {
		assert err.msg() == "search: `ArticleDocument` has no field for `published`; `Article`'s search_document returns a `ArticleDocument`, whose fields replace the model's in the index, so add the field to `ArticleDocument`, marked @[laravel.search.Field('filterable')]"
		failed = true
	}
	assert failed

	// An index's documents hold the document's marked fields, which
	// search_indexed's eager loads fill.
	engine := new_memory_engine()
	memory := laraveltest.new(laravel.Options{
		drivers:        search_drivers
		searchable:     [search.searchable_document[Article, ArticleDocument]()]
		search_engines: {
			'memory': search.Engine(engine)
		}
		env:            search_env(d.url, {
			'SEARCH_ENGINE': 'memory'
		})
	}, laraveltest.Setup{})
	search.sync(memory.context(), [a])!
	documents := engine.documents[Article]()
	assert documents.len == 1
	assert documents[0] == {
		'id':      db.Value(a.id)
		'title':   db.Value('Carbonara at home')
		'author':  db.Value('Taylor')
		'user_id': db.Value(taylor.id)
	}
}

struct TaggedArticle {
	id    i64
	title string @[laravel.search.Field('text')]
}

fn (a TaggedArticle) search_document(_ context.Context) !ArticleDocument {
	return ArticleDocument{}
}

fn test_new_rejects_search_attributes_beside_a_document_struct() {
	got := startup_error([search.searchable_document[TaggedArticle, ArticleDocument]()])
	assert got.contains("search: TaggedArticle has a search_document method, so the index holds ArticleDocument's marked fields, and TaggedArticle.title's search attribute does nothing: move it to ArticleDocument"), got
	listed := startup_error([search.searchable[TaggedArticle]()])
	assert listed.contains('search: TaggedArticle has a search_document method, so the index holds the document it returns: list it with search.searchable_document[TaggedArticle, TaggedArticleDocument](), naming the struct search_document returns'), listed
}

// vector_engine_client returns a test client like engine_client's, on
// PostgreSQL with pgvector when LARAVEL_TEST_POSTGRES_URL is set, of an
// application whose notes have an embedding that Keywords embeds and
// whose posts have none, with the four notes, a fifth without text, and
// the posts seeded, or none without PostgreSQL.
fn vector_engine_client(changes map[string]string, route Route) !(context.Context, &laraveltest.Client, &httpclienttest.Fake) {
	url := os.getenv('LARAVEL_TEST_POSTGRES_URL')
	if url == '' {
		return error('skip')
	}
	ctx := open_search_database(url)!
	create_notes(ctx)!
	client := laraveltest.new(laravel.Options{
		drivers:         search_drivers
		searchable:      [search.searchable[Note](), search.searchable[SearchPost]()]
		search_embedder: Keywords{}
		env:             search_env(url, changes)
	}, laraveltest.Setup{})
	mut fake := httpclienttest.new(client.context())
	fake.prevent_stray_requests().respond('*', httpclienttest.answer_func(route))
	app_ctx := client.context()
	seed_notes(app_ctx)!
	mut draft := Note{
		category: 'draft'
	}
	model.create(app_ctx, mut draft)!
	seed_posts(app_ctx)!
	return app_ctx, client, fake
}

// sent_document returns the document with id that the last of requests
// holding it sent, as a JSON list of documents, as JSON lines, or in the
// list rows of a JSON object.
fn sent_document(requests []&httpclienttest.Request, rows string, id string) !jinja.Value {
	for i := requests.len - 1; i >= 0; i-- {
		body := requests[i].body.bytestr()
		mut documents := []jinja.Value{}
		if rows != '' {
			parsed := jinja.from_json(body) or { continue }
			documents = search.json_items(search.json_get(parsed, rows))
		} else if parsed := jinja.from_json(body) {
			if parsed.kind() == .seq {
				documents = search.json_items(parsed)
			} else {
				documents << parsed
			}
		} else {
			for line in body.split_into_lines() {
				documents << jinja.from_json(line) or { continue }
			}
		}
		for d in documents {
			if jinja.marshal(search.json_get(d, 'id'))! == id {
				return d
			}
		}
	}
	return error('no request sent the document ${id}')
}

fn test_meilisearch_searches_by_meaning() ! {
	mut indexes := &MeiliIndexes{}
	ctx, client, http := vector_engine_client(meili_env({
		'MEILISEARCH_EMBEDDER': 'posts-embedder'
	}), fn [mut indexes] (req &httpclienttest.Request) httpclienttest.Answer {
		if answer := indexes.answer(req) {
			return answer
		}
		if !route_of(req).ends_with('/search') {
			return json_answer('{"taskUid":1}').with_status(202)
		}
		// Meilisearch ranks the matches of a search with a hybrid
		// parameter itself, here the spaghetti note before the older
		// carbonara note, and counts their categories...
		if req.body.bytestr().contains('"hybrid"') {
			return json_answer('{"hits":[{"id":3},{"id":1}],"totalHits":2,"facetDistribution":{"category":{"dessert":2}}}')
		}
		return json_answer('{"hits":[],"totalHits":0}')
	}) or {
		eprintln('skipped: LARAVEL_TEST_POSTGRES_URL is not set')
		return
	}

	// Meilisearch reads a document's embedding from _vectors, under the
	// embedder named after the field...
	upserts := sent(http, 'POST /indexes/searchtest_notes/documents')
	carbonara := sent_document(upserts, '', '1')!
	assert_json('the carbonara note', jinja.marshal(search.json_get(carbonara, '_vectors'))!,
		'{"embedding":[1,0,0,1]}')
	assert !search.json_has(carbonara, 'embedding')
	textless := sent_document(upserts, '', '5')!
	assert_json('the note without text', jinja.marshal(search.json_get(textless, '_vectors'))!,
		'{"embedding":null}')

	// A semantic search sends the terms' embedding with a semanticRatio
	// of 1, and keeps Meilisearch's order...
	found := search.query[Note]('pasta').semantic().limit(10).get(ctx)!
	assert note_titles(found) == ['Spaghetti for dessert', 'How I make carbonara']
	assert_json('the semantic search', sent(http, 'POST /indexes/searchtest_notes/search')[0].body.bytestr(),
		'{"q":"pasta","vector":[1,0,0,1],"hybrid":{"embedder":"embedding","semanticRatio":1},"page":1,"hitsPerPage":10}')

	// ...and a hybrid search's semanticRatio is the semantic weight's
	// share of both weights, with min_similarity as the ranking score
	// threshold...
	page := search.query[Note]('pasta').hybrid().weights(1, 3).min_similarity(0.5).where_eq('category',
		'dessert').paginate(ctx, pagination.Page{ number: 2, size: 1 })!
	assert page.total() == 2
	assert_json('the hybrid search', sent(http, 'POST /indexes/searchtest_notes/search')[1].body.bytestr(),
		'{"q":"pasta","filter":"category=\\"dessert\\"","vector":[1,0,0,1],"hybrid":{"embedder":"embedding","semanticRatio":0.75},"rankingScoreThreshold":0.5,"page":2,"hitsPerPage":1}')

	// The posts have no embedding field, so Meilisearch embeds the terms
	// with MEILISEARCH_EMBEDDER...
	search.query[SearchPost]('pasta recipes').semantic().limit(10).get(ctx)!
	assert_json('the semantic search of posts', sent(http, 'POST /indexes/searchtest_posts/search')[0].body.bytestr(),
		'{"q":"pasta recipes","hybrid":{"embedder":"posts-embedder","semanticRatio":1},"page":1,"hitsPerPage":10}')

	// A semantic or hybrid search's raw answer is Meilisearch's one
	// answer, as a text search's is...
	raw := search.query[Note]('pasta').hybrid().raw(ctx)!
	assert_json('the raw facets', jinja.marshal(search.json_get(raw, 'facetDistribution'))!,
		'{"category":{"dessert":2}}')

	client.command('search:index').assert_successful()
	for settings in sent(http, 'PATCH /indexes/searchtest_notes/settings') {
		assert_json("the notes' settings", settings.body.bytestr(), '{"searchableAttributes":["title","body"],"filterableAttributes":["id","category"],"sortableAttributes":["id","created_at"],"rankingRules":["sort","words","typo","proximity","attributeRank","wordPosition","exactness"],"embedders":{"embedding":{"source":"userProvided","dimensions":4}}}')
	}
	for settings in sent(http, 'PATCH /indexes/searchtest_posts/settings') {
		assert !settings.body.bytestr().contains('embedders'), "set the posts' settings to ${settings.body.bytestr()}, want MEILISEARCH_EMBEDDER's embedder left as the index's settings have it"
	}
}

fn test_typesense_searches_by_meaning_through_multi_search() ! {
	ctx, client, http := vector_engine_client({
		'SEARCH_ENGINE':             'typesense'
		'TYPESENSE_HOST':            'typesense.test'
		'TYPESENSE_PORT':            '8108'
		'TYPESENSE_PROTOCOL':        'http'
		'TYPESENSE_API_KEY':         'xyz'
		'TYPESENSE_EMBEDDING_MODEL': 'ts/all-MiniLM-L12-v2'
	}, fn (req &httpclienttest.Request) httpclienttest.Answer {
		// Typesense ranks a semantic or hybrid search itself, here the
		// spaghetti note before the older carbonara note...
		found := '{"found":2,"hits":[{"document":{"id":"3"}},{"document":{"id":"1"}}]}'
		match route_of(req) {
			'POST /collections/searchtest_notes/documents/import',
			'POST /collections/searchtest_posts/documents/import' {
				return httpclienttest.text('{"success":true}')
			}
			'POST /multi_search' {
				return json_answer('{"results":[${found}]}')
			}
			'GET /collections/searchtest_notes', 'GET /collections/searchtest_posts' {
				return json_answer('{"message":"Not Found"}').with_status(404)
			}
			else {}
		}
		return json_answer('{}')
	}) or {
		eprintln('skipped: LARAVEL_TEST_POSTGRES_URL is not set')
		return
	}

	// Typesense rejects a null vector, so a note without text has no
	// embedding field...
	imports := sent(http, 'POST /collections/searchtest_notes/documents/import')
	carbonara := sent_document(imports, '', '"1"')!
	assert_json('the carbonara note', jinja.marshal(search.json_get(carbonara, 'embedding'))!,
		'[1,0,0,1]')
	textless := sent_document(imports, '', '"5"')!
	assert !search.json_has(textless, 'embedding')
	// ...and Typesense's vector index keeps the vector of a document that
	// an upsert leaves without one, so the note is deleted before its
	// import...
	all := http.sent()
	mut imported := -1
	for i, req in all {
		if route_of(req) == 'POST /collections/searchtest_notes/documents/import'
			&& req.body.bytestr().contains('"id":"5"') {
			imported = i
			break
		}
	}
	assert imported >= 1
	assert all[imported - 1].url == 'http://typesense.test:8108/collections/searchtest_notes/documents?filter_by=id%3A%3D%5B%605%60%5D'

	// A semantic search lists every document by its vector, through
	// multi-search, since an embedding overflows a query string, and
	// keeps Typesense's order...
	found := search.query[Note]('pasta').semantic().limit(10).get(ctx)!
	assert note_titles(found) == ['Spaghetti for dessert', 'How I make carbonara']
	// ...and a hybrid search queries the text fields beside the vector,
	// with the semantic weight's share as alpha and min_similarity as a
	// distance threshold...
	hybrid := search.query[Note]('pasta').hybrid().weights(1, 3).min_similarity(0.5).paginate(ctx,
		pagination.Page{ number: 2, size: 1 })!
	assert hybrid.total() == 2
	searches := sent(http, 'POST /multi_search')
	assert searches.len == 2
	assert_json('the semantic search', searches[0].body.bytestr(), '{"searches":[{"collection":"searchtest_notes","q":"*","query_by":"title,body","vector_query":"embedding:([1, 0, 0, 1], k: 1000)","exclude_fields":"embedding","page":"1","per_page":"10"}]}')
	assert_json('the hybrid search', searches[1].body.bytestr(), '{"searches":[{"collection":"searchtest_notes","q":"pasta","query_by":"title,body","vector_query":"embedding:([1, 0, 0, 1], k: 1000, alpha: 0.75, distance_threshold: 0.5)","exclude_fields":"embedding","page":"2","per_page":"1"}]}')

	// The posts have no embedding field, so Typesense embeds them and the
	// terms with TYPESENSE_EMBEDDING_MODEL: a semantic search queries the
	// embedding field with the terms...
	search.query[SearchPost]('pasta recipes').semantic().limit(10).get(ctx)!
	assert_json('the semantic search of posts', sent(http, 'POST /multi_search')[2].body.bytestr(),
		'{"searches":[{"collection":"searchtest_posts","q":"pasta recipes","query_by":"embedding","prefix":"false","vector_query":"embedding:([], k: 1000)","exclude_fields":"embedding","page":"1","per_page":"10"}]}')
	// ...and a hybrid search queries it after the text fields, with a
	// weight of 0 and without prefixes...
	search.query[SearchPost]('pasta').hybrid().limit(10).get(ctx)!
	assert_json('the hybrid search of posts', sent(http, 'POST /multi_search')[3].body.bytestr(),
		'{"searches":[{"collection":"searchtest_posts","q":"pasta","query_by":"title,slug,body,embedding","query_by_weights":"3,1,1,0","prefix":"true,true,true,false","vector_query":"embedding:([], k: 1000, alpha: 0.5)","exclude_fields":"embedding","page":"1","per_page":"10"}]}')

	client.command('search:index').assert_successful()
	mut collections := map[string]string{}
	for created in sent(http, 'POST /collections') {
		body := created.body.bytestr()
		name := search.json_get(jinja.from_json(body)!, 'name').as_str() or { '' }
		collections[name] = body
	}
	assert collections.len == 2
	assert_json("the notes' collection", collections['searchtest_notes'], '{"name":"searchtest_notes","fields":[
		{"name":"title","type":"string","facet":false,"sort":false,"optional":false},
		{"name":"body","type":"string","facet":false,"sort":false,"optional":false},
		{"name":"category","type":"string","facet":true,"sort":false,"optional":false},
		{"name":"created_at","type":"int64","facet":false,"sort":true,"optional":false},
		{"name":"embedding","type":"float[]","facet":false,"sort":false,"optional":true,"num_dim":4}]}')
	assert_json("the posts' collection", collections['searchtest_posts'], '{"name":"searchtest_posts","fields":[
		{"name":"user_id","type":"int64","facet":true,"sort":false,"optional":false},
		{"name":"title","type":"string","facet":false,"sort":false,"optional":false},
		{"name":"slug","type":"string","facet":true,"sort":false,"optional":false},
		{"name":"body","type":"string","facet":false,"sort":false,"optional":false},
		{"name":"published","type":"bool","facet":true,"sort":false,"optional":false},
		{"name":"created_at","type":"int64","facet":true,"sort":true,"optional":false},
		{"name":"embedding","type":"float[]","facet":false,"sort":false,"optional":false,"embed":{"from":["title","slug","body"],"model_config":{"model_name":"ts/all-MiniLM-L12-v2"}}}]}')
}

fn test_turbopuffer_searches_by_meaning() ! {
	ctx, client, http := vector_engine_client({
		'SEARCH_ENGINE':               'turbopuffer'
		'TURBOPUFFER_API_KEY':         'tpuf_test'
		'TURBOPUFFER_REGION':          'gcp-us-central1'
		'TURBOPUFFER_EMBEDDING_MODEL': 'openai/text-embedding-3-small'
	}, fn (req &httpclienttest.Request) httpclienttest.Answer {
		match route_of(req) {
			'GET /v1/namespaces/searchtest_notes/metadata',
			'GET /v1/namespaces/searchtest_posts/metadata' {
				return json_answer('{"status":"error","error":"namespace not found"}').with_status(404)
			}
			'POST /v2/namespaces/searchtest_notes/query' {
				if req.body.bytestr().contains('aggregate_by') {
					return json_answer('{"aggregations":{"count":4}}')
				}
				// Turbopuffer ranks the nearest neighbors, and fuses a
				// hybrid search's rankings into one list, here the
				// spaghetti note before the older carbonara note...
				rows := '[{"id":3,"$dist":0.1},{"id":1,"$dist":0.2}]'
				if req.body.bytestr().contains('queries') {
					return json_answer('{"results":[{"rows":${rows}}]}')
				}
				return json_answer('{"rows":${rows}}')
			}
			'POST /v2/namespaces/searchtest_posts/query' {
				return json_answer('{"rows":[{"id":2,"$dist":0.1},{"id":3,"$dist":0.2}]}')
			}
			else {}
		}
		return json_answer('{"status":"OK"}')
	}) or {
		eprintln('skipped: LARAVEL_TEST_POSTGRES_URL is not set')
		return
	}

	// Every row of a namespace with a vector attribute has a vector, so
	// the note without text gets a zero vector, which ranks last...
	writes := sent(http, 'POST /v2/namespaces/searchtest_notes')
	carbonara := sent_document(writes, 'upsert_rows', '1')!
	assert_json('the carbonara note', jinja.marshal(search.json_get(carbonara, 'embedding'))!,
		'[1,0,0,1]')
	textless := sent_document(writes, 'upsert_rows', '5')!
	assert_json('the note without text', jinja.marshal(search.json_get(textless, 'embedding'))!,
		'[0,0,0,0]')
	assert !writes[4].body.bytestr().contains('deletes')
	// ...and Turbopuffer refuses to embed empty text, so a post without
	// text has a space to embed...
	mut empty := SearchPost{
		user_id: 1
	}
	model.create(ctx, mut empty)!
	empty_post := sent_document(sent(http, 'POST /v2/namespaces/searchtest_posts'), 'upsert_rows',
		'5')!
	assert search.json_get(empty_post, 'embedding_input').as_str() or { '' } == ' '

	// Turbopuffer has no similarity cutoff, so min_similarity is an error
	// that sends no query...
	for q in [search.query[Note]('pasta').semantic().min_similarity(0.9),
		search.query[Note]('pasta').hybrid().min_similarity(0.75)] {
		q.get(ctx) or {
			assert err.msg() == "search: Turbopuffer has no similarity cutoff, so a search of namespace searchtest_notes can't use min_similarity; remove min_similarity, or use another engine"
			continue
		}
		assert false, 'a search with min_similarity returned no error'
	}
	assert sent(http, 'POST /v2/namespaces/searchtest_notes/query').len == 0

	// A semantic search ranks by the nearest neighbors, in Turbopuffer's
	// order, and counts the documents that pass the filters...
	found := search.query[Note]('pasta').semantic().limit(10).get(ctx)!
	assert note_titles(found) == ['Spaghetti for dessert', 'How I make carbonara']
	page := search.query[Note]('pasta').semantic().paginate(ctx, pagination.Page{ number: 2, size: 1 })!
	assert page.total() == 4
	assert note_titles(page.items()) == ['How I make carbonara']
	// ...and a hybrid search sends the BM25 query and the nearest-neighbor
	// query in one multi-query, which Turbopuffer fuses with the search's
	// weights...
	hybrid := search.query[Note]('pasta').hybrid().weights(1, 3).where_eq('category', 'dessert').get(ctx)!
	assert note_titles(hybrid) == ['Spaghetti for dessert', 'How I make carbonara']
	queries := sent(http, 'POST /v2/namespaces/searchtest_notes/query')
	assert_json('the semantic search', queries[0].body.bytestr(), '{"rank_by":["embedding","ANN",[1,0,0,1]],"limit":10}')
	assert_json('the paged semantic search', queries[1].body.bytestr(), '{"rank_by":["embedding","ANN",[1,0,0,1]],"limit":2}')
	assert_json('the count of the paged semantic search', queries[2].body.bytestr(), '{"aggregate_by":{"count":["Count"]}}')
	filter := '["category","Eq","dessert"]'
	text := '{"rank_by":["Sum",[["Sum",[["title","BM25","pasta"],["title","BM25","pasta",{"last_as_prefix":true}]]],["Sum",[["body","BM25","pasta"],["body","BM25","pasta",{"last_as_prefix":true}]]]]],"filters":${filter},"limit":1000}'
	assert_json('the hybrid search', queries[3].body.bytestr(), '{"queries":[${text},{"rank_by":["embedding","ANN",[1,0,0,1]],"filters":${filter},"limit":1000}],"rerank_by":["RRF",{"weights":[1,3]}]}')

	// The posts have no embedding field, so Turbopuffer embeds their text
	// fields, joined, and the terms with TURBOPUFFER_EMBEDDING_MODEL...
	first_post := sent_document(sent(http, 'POST /v2/namespaces/searchtest_posts'), 'upsert_rows',
		'1')!
	assert search.json_get(first_post, 'embedding_input').as_str() or { '' } == 'Hello World\n\nhello-world\n\nA first post.'
	posts := search.query[SearchPost]('pasta recipes').semantic().limit(10).get(ctx)!
	assert searched_titles(posts) == ['Carbonara at home', 'Weeknight dinners']
	assert_json('the semantic search of posts', sent(http, 'POST /v2/namespaces/searchtest_posts/query')[0].body.bytestr(),
		'{"rank_by":["embedding_input","ANN",["Embed","pasta recipes"]],"limit":10}')

	// A hybrid search's raw answer is Turbopuffer's one answer...
	raw := search.query[Note]('pasta').hybrid().raw(ctx)!
	assert search.json_items(search.json_get(raw, 'results')).len == 1

	client.command('search:index').assert_successful()
	post_writes := sent(http, 'POST /v2/namespaces/searchtest_posts')
	assert_json("the posts' schema", post_writes.last().body.bytestr(), '{"create_namespace":true,"distance_metric":"cosine_distance","schema":{"id":"uint","user_id":"int","title":{"type":"string","full_text_search":true},"slug":{"type":"string","full_text_search":true,"filterable":true},"body":{"type":"string","full_text_search":true},"published":"bool","created_at":"int","embedding_input":{"type":"string","embed":"openai/text-embedding-3-small","filterable":false}}}')
}
