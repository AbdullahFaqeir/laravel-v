// Tests for the database inside an application: commands, pagination and
// the test helpers.
module laraveltest

import context
import time
import laravel.model
import laravel.hash
import laravel.factory
import os
import laravel
import laravel.config
import laravel.db
import laravel.log
import laravel.db.sqlite
import laravel.routing
import laravel.schema
import laravel.web

struct Subscriber {
	id    i64
	email string
	plan  string
}

fn create_subscribers(ctx context.Context) ! {
	schema.create(ctx, 'subscribers', fn (mut table schema.Blueprint) {
		table.id()
		table.string('email').unique()
		table.string('plan').default('free')
		table.timestamps()
	})!
}

fn add_notes(ctx context.Context) ! {
	schema.alter(ctx, 'subscribers', fn (mut table schema.Blueprint) {
		table.text('notes').nullable()
	})!
}

fn seed_subscribers(ctx context.Context) ! {
	mut rows := []db.Values{}
	for i in 1 .. 41 {
		rows << db.row({
			'email': 'user${i:02}@example.com'
			'plan':  if i % 4 == 0 { 'pro' } else { 'free' }
		})
	}
	db.table('subscribers').insert_many(ctx, rows)!
}

// Two seeders that both need the subscribers there first.
fn seed_notes(ctx context.Context) ! {
	laravel.call_seeder(ctx, 'subscribers')!
	db.table('subscribers').where_eq('id', 1).update(ctx, {
		'notes': 'first'
	})!
}

fn seed_plans(ctx context.Context) ! {
	laravel.call_seeder(ctx, 'subscribers')!
	db.table('subscribers').where_eq('id', 2).update(ctx, {
		'plan': 'team'
	})!
}

fn test_seeders_call_other_seeders_which_run_once() {
	opts := laravel.Options{
		...db_options()
		seeders: [
			laravel.Seeder{
				name: 'notes'
				run:  seed_notes
			},
			laravel.Seeder{
				name: 'plans'
				run:  seed_plans
			},
			laravel.Seeder{
				name: 'subscribers'
				run:  seed_subscribers
			},
		]
	}
	// Run twice in one run, the subscribers seeder would break the unique
	// index on email.
	c := new(opts, refresh_database: true)
	c.seed()
	c.assert_database_count('subscribers', 40).assert_database_has('subscribers', {
		'id':    1
		'notes': 'first'
	}).assert_database_has('subscribers', {
		'id':   2
		'plan': 'team'
	})
	// db:seed prints each seeder once, in the order it finished
	d := new(opts, refresh_database: true)
	result := d.command('db:seed').assert_successful()
	assert result.stderr.count('subscribers  ') == 1
	assert result.stderr.index('subscribers  ') or { -1 } < result.stderr.index('notes  ') or { -1 }
	// naming one seeder runs it and what it calls
	e := new(opts, refresh_database: true)
	e.seed('plans')
	e.assert_database_count('subscribers', 40).assert_database_missing('subscribers', {
		'notes': 'first'
	})
	// call_seeder is for seeders
	laravel.call_seeder(e.context(), 'plans') or {
		assert err.msg().contains("needs a seeding run's context")
		return
	}
	assert false
}

fn failing_seeder(ctx context.Context) ! {
	db.table('subscribers').insert(ctx, {
		'email': 'half@example.com'
	})!
	return error('seeder gave up')
}

fn db_routes(mut route routing.Router, _ &config.Config) {
	route.get('/subscribers', fn (mut r web.Request) web.Response {
		page := db.table('subscribers').order_by('id').paginate[Subscriber](r, r.page(15)) or {
			return web.fail(err)
		}
		return web.json(page)
	})
	route.get('/subscribers/kept', fn (mut r web.Request) web.Response {
		page := db.table('subscribers').order_by('id').paginate[Subscriber](r, r.page(15)) or {
			return web.fail(err)
		}
		return web.json(page.with_query_string())
	})
	route.get('/subscribers/feed', fn (mut r web.Request) web.Response {
		page := db.table('subscribers').order_by_desc('id').cursor_paginate[Subscriber](r,
			r.page(15)) or { return web.fail(err) }
		return web.json(page)
	})
	route.get('/subscribers/{id}', fn (mut r web.Request) web.Response {
		id := r.path_int('id') or { return web.fail(err) }
		// a missing row answers 404 with no check of our own
		subscriber := db.table('subscribers').find[Subscriber](r, id) or { return web.fail(err) }
		return web.json(subscriber)
	})
	route.post('/subscribers', fn (mut r web.Request) web.Response {
		db.table('subscribers').insert(r, {
			'email': r.input('email')
		}) or {
			if db.is_unique_violation(err) {
				return web.abort_with(422, 'That email address is already subscribed.')
			}
			return web.fail(err)
		}
		return web.no_content().with_status(201)
	})
	route.post('/transfer', fn (mut r web.Request) web.Response {
		db.transaction(r, fn (tx context.Context) ! {
			db.table('subscribers').where_eq('id', 1).update(tx, {
				'plan': 'pro'
			})!
			return error('payment declined')
		}) or { return web.abort_with(402, err.msg()) }
		return web.no_content()
	})
}

fn db_options() laravel.Options {
	return laravel.Options{
		root:       '/nonexistent-laravel-root'
		routes:     laravel.Routes{
			api: db_routes
		}
		drivers:    [sqlite.driver]
		migrations: [
			db.Migration{
				name: '2026_01_01_000000_create_subscribers_table'
				run:  create_subscribers
			},
			db.Migration{
				name: '2026_01_02_000000_add_notes_to_subscribers'
				run:  add_notes
			},
		]
		seeders:    [
			laravel.Seeder{
				name: 'subscribers'
				run:  seed_subscribers
			},
		]
		env:        {
			'APP_ENV': 'testing'
			'APP_URL': 'https://demo.test'
		}
	}
}

fn test_each_test_gets_its_own_migrated_database() {
	a := new(db_options(), refresh_database: true)
	b := new(db_options(), refresh_database: true)
	a.seed()
	a.assert_database_count('subscribers', 40)
	b.assert_database_empty('subscribers')
	b.assert_database_count('subscribers', 0)
	a.assert_database_has('subscribers', {
		'email': 'user04@example.com'
		'plan':  'pro'
	}).assert_database_missing('subscribers', {
		'email': 'nobody@example.com'
	})
}

fn test_handlers_query_through_the_request() {
	c := new(db_options(), refresh_database: true)
	c.seed('subscribers')
	c.get('/api/subscribers/7').assert_ok().assert_exact_json({
		'id':    db.Value(7)
		'email': 'user07@example.com'
		'plan':  'free'
	})
	c.get('/api/subscribers/999').assert_not_found().assert_exact_json({
		'message': 'No query results for `subscribers` with the key `999`.'
	})
	c.post('/api/subscribers', {
		'email': 'new@example.com'
	}).assert_status(201)
	c.assert_database_has('subscribers', {
		'email': 'new@example.com'
		'plan':  'free'
	})
	c.post('/api/subscribers', {
		'email': 'new@example.com'
	}).assert_status(422).assert_see('already subscribed')
	// a failed transaction leaves no trace
	c.request('POST', '/api/transfer').assert_status(402).assert_see('payment declined')
	c.assert_database_has('subscribers', {
		'id':   1
		'plan': 'free'
	})
}

fn test_pagination_reads_the_page_from_the_request() {
	c := new(db_options(), refresh_database: true)
	c.seed()
	second := c.get('/api/subscribers?page=2&sort=new')
	second.assert_ok()
	body := second.body()
	assert body.starts_with('{"current_page":2,"data":[{"id":16,"email":"user16@example.com","plan":"pro"}')
	assert body.contains('"total":40') && body.contains('"last_page":3') && body.contains('"from":16')
	// A page's links carry the page alone, unless the handler keeps the
	// request's query string.
	assert body.contains('"next_page_url":"https://demo.test/api/subscribers?page=3"')
	assert body.contains('"path":"https://demo.test/api/subscribers"')
	// web.json escapes & as Go's json.Marshal does.
	kept := c.get('/api/subscribers/kept?page=2&sort=new').body()
	assert kept.contains('"next_page_url":"https://demo.test/api/subscribers/kept?sort=new\\u0026page=3"')
	feed := c.get('/api/subscribers/feed')
	feed.assert_ok()
	first := feed.body()
	assert first.starts_with('{"data":[{"id":40,') && first.contains('"prev_cursor":null')
	next := first.all_after('"next_page_url":"').all_before('"')
	assert next.starts_with('https://demo.test/api/subscribers/feed?cursor=')
	following := c.get(next.all_after('https://demo.test')).body()
	assert following.starts_with('{"data":[{"id":25,') && !following.contains('"prev_cursor":null')
	// a page that isn't a number is page 1
	assert c.get('/api/subscribers?page=abc').body().starts_with('{"current_page":1,')
}

fn test_migrate_commands() {
	c := new(db_options(), env: {
		'DATABASE_URL': 'sqlite::memory:'
	})
	// the status is the command's result, on standard output, and reading
	// it creates nothing in the database
	c.command('migrate:status').assert_successful().assert_output_contains('2026_01_01_000000_create_subscribers_table').assert_output_contains('pending')
	assert schema.table_names(c.context())! == []
	// what a command did is a message, on standard error
	c.command('migrate').assert_successful().assert_error_output_contains('Migrating `2026_01_01_000000_create_subscribers_table`...').assert_error_output_contains('2 migrations ran.').assert_output_missing('ran')
	c.command('migrate').assert_successful().assert_error_output_contains('No pending migrations found.')
	c.command('migrate:status').assert_successful().assert_output_contains('ran').assert_output_missing('pending')
	c.command('db:seed').assert_successful().assert_error_output_contains('subscribers  ').assert_error_output_contains('Database seeded.')
	c.assert_database_count('subscribers', 40)
	c.command('db:seed nope').assert_failed().assert_error_output_contains("seeder `nope` isn't defined; the seeders are `subscribers`")
	// a seeder's name is checked before anything is dropped
	c.command('migrate:fresh --seeder=nope').assert_failed()
	c.assert_database_count('subscribers', 40)
	c.command('migrate:fresh --seed').assert_successful().assert_error_output_contains('Dropping all tables...').assert_error_output_contains('2 migrations ran.').assert_error_output_contains('Database seeded.')
	c.assert_database_count('subscribers', 40)
	c.command('migrate --database=reporting').assert_failed().assert_error_output_contains("database connection `reporting` isn't defined; add it to cfg.database.connections")
	c.command('db:wipe').assert_successful()
	assert schema.table_names(c.context())! == []
	c.command('migrate:status').assert_successful().assert_output_contains('pending')
}

fn test_a_failed_seeder_rolls_back_the_whole_run() {
	opts := laravel.Options{
		...db_options()
		seeders: [
			laravel.Seeder{
				name: 'subscribers'
				run:  seed_subscribers
			},
			laravel.Seeder{
				name: 'failing'
				run:  failing_seeder
			},
		]
	}
	c := new(opts, refresh_database: true)
	c.command('db:seed').assert_failed().assert_error_output_contains('subscribers  ').assert_error_output_contains('failing failed').assert_error_output_contains('seeder gave up').assert_error_output_missing('Database seeded.')
	c.assert_database_count('subscribers', 0)
	// in your own code, the error names the seeder
	c.app.seed(c.context()) or {
		assert err.msg() == 'seeding `failing`: seeder gave up'
		return
	}
	assert false
}

fn test_production_needs_force() {
	c := new(db_options(), env: {
		'DATABASE_URL': 'sqlite::memory:'
		'APP_ENV':      'production'
	})
	c.command('migrate').assert_failed().assert_error_output_contains('The application is in production.').assert_error_output_contains('Command cancelled.')
	assert !schema.has_table(c.context(), 'subscribers')!
	c.command('db:seed').assert_failed().assert_error_output_contains('Command cancelled.')
	c.command('migrate --force').assert_successful()
	assert schema.has_table(c.context(), 'subscribers')!
	// reading the status changes nothing, so it doesn't ask
	c.command('migrate:status').assert_successful()
}

fn startup_error(opts laravel.Options) string {
	laravel.new(opts) or { return err.msg() }
	return ''
}

fn test_database_mistakes_stop_the_application() {
	assert startup_error(laravel.Options{
		...db_options()
		drivers: []
		env:     {
			'DATABASE_URL': 'sqlite::memory:'
		}
	}).contains('DATABASE_URL uses sqlite:, which no driver handles; add the sqlite.driver driver')
	assert startup_error(laravel.Options{
		...db_options()
		env: {
			'DATABASE_URL':  'sqlite::memory:'
			'DB_CONNECTION': 'reporting'
		}
	}).contains('DB_CONNECTION is set to "reporting", but no connection has that name')
	// without a database, a query says what to set
	c := new(db_options())
	res := c.get('/api/subscribers/1').assert_status(500)
	_ = res
}

fn test_make_migration_writes_and_registers_files() {
	root := os.join_path(os.temp_dir(), 'lv_make_${os.getpid()}')
	os.mkdir_all(root)!
	defer {
		os.rmdir_all(root) or {}
	}
	c := new(laravel.Options{
		...db_options()
		root: root
	})
	c.command('make:migration create_posts_table').assert_successful().assert_error_output_contains('Migration created at `database/migrations/').assert_error_output_contains('_create_posts_table.v`.')
	c.command('make:migration add_slug_to_posts_table').assert_successful()
	c.command('make:migration backfill-slugs').assert_successful()
	c.command('make:migration 1bad').assert_failed().assert_error_output_contains('migration name `1bad` needs to start with a letter')
	c.command('make:migration match').assert_failed()
	c.command('make:migration posts_test').assert_failed().assert_error_output_contains("can't end in `_test`")
	c.command('make:migration create_posts_table').assert_failed().assert_error_output_contains('a migration named `create_posts_table` already exists in `database/migrations/')
	c.command('make:migration add_x --create=a --table=b').assert_failed().assert_error_output_contains("argument `--create` can't be used with `--table`")
	c.command('make:migration').assert_failed()
	dir := os.join_path(root, 'database', 'migrations')
	mut files := os.ls(dir)!
	files.sort()
	assert files.len == 4
	// made in the same second, they still sort in the order they were made
	assert files[0].ends_with('_create_posts_table.v')
	assert files[1].ends_with('_add_slug_to_posts_table.v')
	assert files[2].ends_with('_backfill_slugs.v')
	list := os.read_file(os.join_path(dir, 'migrations.v'))!
	assert list.contains('pub const all = [') && list.count('db.Migration{') == 3
	assert list.contains('run:  create_posts_table') && list.contains('run:  add_slug_to_posts_table')
	created := os.read_file(os.join_path(dir, files.filter(it.ends_with('create_posts_table.v'))[0]))!
	assert created.contains("schema.create(ctx, 'posts', fn (mut table schema.Blueprint) {")
	changed := os.read_file(os.join_path(dir, files.filter(it.ends_with('add_slug_to_posts_table.v'))[0]))!
	assert changed.contains("schema.alter(ctx, 'posts'")
}

fn test_schema_dump_squashes_migrations_and_migrate_loads_it() {
	if !os.exists_in_system_path('sqlite3') {
		eprintln('skipped: sqlite3 is not installed')
		return
	}
	root := os.join_path(os.temp_dir(), 'lv_dump_${os.getpid()}')
	dir := os.join_path(root, 'database', 'migrations')
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(root) or {}
	}
	os.write_file(os.join_path(dir, '2026_01_01_000000_create_subscribers_table.v'), 'module migrations\n')!
	os.write_file(os.join_path(dir, '2026_01_02_000000_add_notes_to_subscribers.v'), 'module migrations\n')!
	os.write_file(os.join_path(dir, 'migrations.v'), "module migrations\n\nimport laravel.db\n\npub const all = [\n\tdb.Migration{\n\t\tname: '2026_01_01_000000_create_subscribers_table'\n\t\trun:  create_subscribers_table\n\t},\n]\n")!
	embedding := os.join_path(root, 'database', 'schema', 'schema.v')
	os.mkdir_all(os.dir(embedding))!
	os.write_file(embedding, 'module schema\n\npub const dumps = map[string]string{}\n')!
	c := new(laravel.Options{
		...db_options()
		root: root
	},
		env: {
			'DATABASE_URL': 'sqlite:first.sqlite'
		}
	)
	c.command('migrate').assert_successful().assert_error_output_contains('2 migrations ran.')
	c.command('schema:dump --prune').assert_successful().assert_error_output_contains('Database schema dumped to `database/schema/default-schema.sql`.').assert_error_output_contains('2 migrations pruned.')
	contents := os.read_file(os.join_path(root, 'database', 'schema', 'default-schema.sql'))!
	assert contents.contains('subscribers') && contents.contains('2026_01_02_000000_add_notes_to_subscribers')
	assert os.ls(dir)! == ['migrations.v']
	assert os.read_file(os.join_path(dir, 'migrations.v'))!.contains('pub const all = []db.Migration{}')
	// database/schema/schema.v now embeds the dump in the next build
	assert os.read_file(embedding)!.contains("pub const dumps = {\n\t'default-schema.sql': \$embed_file('default-schema.sql').to_string()\n}\n")
	// make:migration adds to the emptied list
	c.command('make:migration create_posts_table').assert_successful()
	assert os.read_file(os.join_path(dir, 'migrations.v'))!.contains('pub const all = [\n\tdb.Migration{')

	// A new database loads the dump in place of the migrations it squashes,
	// then runs the ones made since.
	fresh := new(laravel.Options{
		...db_options()
		root:       root
		migrations: [
			db.Migration{
				name: '2026_02_01_000000_create_plans_table'
				run:  fn (ctx context.Context) ! {
					schema.create(ctx, 'plans', fn (mut table schema.Blueprint) {
						table.id()
					})!
				}
			},
		]
	},
		env: {
			'DATABASE_URL': 'sqlite:second.sqlite'
		}
	)
	fresh.command('migrate').assert_successful().assert_error_output_contains('Loading schema dump `database/schema/default-schema.sql`...').assert_error_output_contains('1 migration ran.')
	assert schema.has_columns(fresh.context(), 'subscribers', 'email', 'notes')!
	assert schema.has_table(fresh.context(), 'plans')!
	fresh.command('migrate:status').assert_successful().assert_output_contains('2026_02_01_000000_create_plans_table').assert_output_missing('create_subscribers_table').assert_error_output_contains('2 migrations are squashed into the schema dump.')
	// a dump named on the command line that doesn't exist: the migrations run
	fresh.command('migrate --schema-path=database/schema/missing.sql').assert_successful().assert_error_output_contains('No pending migrations found.')
}

fn test_migrate_loads_the_embedded_or_given_dump() {
	root := os.join_path(os.temp_dir(), 'lv_embedded_${os.getpid()}')
	os.mkdir_all(root)!
	defer {
		os.rmdir_all(root) or {}
	}
	os.write_file(os.join_path(root, 'given.sql'), 'create table ferries (id integer primary key);\ncreate table migrations (id integer primary key autoincrement, migration varchar not null, batch integer not null);\ninsert into migrations (migration, batch) values (\'2026_01_01_000000_create_subscribers_table\', 1);\n')!
	embedded := {
		// The .dump file takes the place of the .sql file, and another
		// connection's dump isn't the default connection's.
		'default-schema.dump':  'create table flights (id integer primary key);\n'
		'default-schema.sql':   'create table trains (id integer primary key);\n'
		'reporting-schema.sql': 'create table buses (id integer primary key);\n'
		'sqlite-schema.sql':    'create table ships (id integer primary key);\n'
	}
	opts := laravel.Options{
		...db_options()
		root:   root
		schema: embedded
	}
	tables := fn (c &Client) string {
		return db.select[string](c.context(), "select name from sqlite_master where type = 'table' and name not like 'sqlite_%' order by name") or {
			[err.msg()]
		}.join(' ')
	}
	c := new(opts, env: {
		'DATABASE_URL': 'sqlite::memory:'
	})
	c.command('migrate').assert_successful().assert_error_output_contains('Loading schema dump `database/schema/default-schema.dump`...')
	assert tables(c) == 'flights migrations subscribers'

	// --schema-path reads the file, and --schema-only runs no migrations
	given := new(opts, env: {
		'DATABASE_URL': 'sqlite::memory:'
	})
	given.command('migrate:fresh --schema-path=given.sql --schema-only').assert_successful().assert_error_output('Dropping all tables...\nLoading schema dump `given.sql`...\n')
	assert tables(given) == 'ferries migrations'

	// a test's database loads the dump too
	tested := new(opts, refresh_database: true)
	assert tables(tested) == 'flights migrations subscribers'
}

// seed_once on SQLite, where each client has its own database. The copies
// that server databases share are tested in dbtests.

@[heap]
struct SeederRuns {
mut:
	n int
}

fn counted_options(runs &SeederRuns) laravel.Options {
	return laravel.Options{
		...db_options()
		seeders: [
			laravel.Seeder{
				name: 'subscribers'
				run:  fn [runs] (ctx context.Context) ! {
					mut counted := unsafe { runs }
					counted.n++
					seed_subscribers(ctx)!
				}
			},
		]
	}
}

fn test_seed_once_seeds_each_client_on_sqlite() {
	runs := &SeederRuns{}
	for _ in 0 .. 2 {
		client := new(counted_options(runs), refresh_database: true, seed_once: []string{})
		client.assert_database_count('subscribers', 40)
	}
	assert runs.n == 2, 'the seeder ran ${runs.n} times, want once for each client'
}

fn test_seed_once_names_its_seeders() {
	runs := &SeederRuns{}
	client := new(counted_options(runs), refresh_database: true, seed_once: ['subscribers'])
	client.assert_database_count('subscribers', 40)
	assert runs.n == 1

	if _ := try_new(counted_options(runs), refresh_database: true, seed_once: ['nope']) {
		assert false, 'a seeder that isn\'t defined was seeded'
	} else {
		assert err.msg() == "laraveltest: seeding the test database: seeder `nope` isn't defined; the seeders are `subscribers`"
	}
}

fn test_seed_once_needs_refresh_database() {
	runs := &SeederRuns{}
	if _ := try_new(counted_options(runs), seed_once: ['subscribers']) {
		assert false, 'seed_once worked without refresh_database'
	} else {
		assert err.msg() == 'laraveltest: seed_once seeds the test database, so set refresh_database too'
	}
	assert runs.n == 0
}

fn test_describe_seeders() {
	assert describe_seeders(none) == 'no seeders'
	assert describe_seeders([]string{}) == 'every seeder'
	assert describe_seeders(['roles', 'users']) == '`roles`, `users`'
}

fn test_a_changed_dump_changes_the_build() {
	dumps := {
		'default-schema.sql': 'create table a (id integer);'
	}
	a := this_build('/nonexistent-laravel-root', dumps)!
	b := this_build('/nonexistent-laravel-root', {
		'default-schema.sql': 'create table b (id integer);'
	})!
	assert a.binary_sha256 != b.binary_sha256, 'a changed dump in the binary changes the build'
	assert a.binary_sha256 == this_build('/nonexistent-laravel-root', dumps)!.binary_sha256
}

@[heap]
struct LoggedLines {
mut:
	lines []string
}

fn test_the_application_logger_logs_its_statements() {
	logged := &LoggedLines{}
	c := new(laravel.Options{
		...db_options()
		logger: log.new(log.new_text_handler(log.line_writer(fn [logged] (line string) {
			mut lines := unsafe { logged }
			lines.lines << line
		}), level: log.level_debug))
	}, refresh_database: true)
	c.seed()
	assert logged.lines.any(it.contains('msg=query sql="insert into \\"subscribers\\"')), 'the logger logged ${logged.lines}'
}

// The Go port's laraveltest/factory_test.go tests, on SQLite.

struct Flight {
pub mut:
	id     i64
	name   string
	status ?string
}

fn (f Flight) table_name() string {
	return 'laraveltest_flights'
}

fn flight_factory() factory.Factory[Flight] {
	return factory.new(fn (fake &factory.Faker) Flight {
		return Flight{
			name: fake.unique().word()
		}
	})
}

fn delayed(_ &factory.Faker, mut f Flight) {
	f.status = 'delayed'
}

fn flight_options() laravel.Options {
	return laravel.Options{
		root:       '/nonexistent-laravel-root'
		drivers:    [sqlite.driver]
		migrations: [
			db.Migration{
				name: '2026_01_01_000000_create_laraveltest_flights_table'
				run:  fn (ctx context.Context) ! {
					schema.create(ctx, 'laraveltest_flights', fn (mut table schema.Blueprint) {
						table.id()
						table.string('name').unique()
						table.string('status').nullable()
					})!
				}
			},
		]
	}
}

fn test_create_inserts_the_factorys_models() {
	c := new(flight_options(), refresh_database: true)
	one := c.create(flight_factory().state(delayed))
	assert one.id != 0
	c.assert_database_has('laraveltest_flights', {
		'id':     db.Value(one.id)
		'name':   one.name
		'status': 'delayed'
	})
	many := c.create_many(3, flight_factory())
	assert many.len == 3 && many[0].id != 0 && many[0].name != many[1].name
	c.assert_database_count('laraveltest_flights', 4).assert_database_has('laraveltest_flights', {
		'id':     db.Value(many[2].id)
		'status': db.null
	})
	made := c.make(flight_factory().state(delayed))
	assert made.id == 0 && made.name != '' && made.status or { '' } == 'delayed'
	c.assert_database_count('laraveltest_flights', 4)
	c.insert_many(10, flight_factory().state(delayed))
	c.assert_database_count('laraveltest_flights', 14)
}

fn test_model_assertions_find_the_row_by_its_id() {
	c := new(flight_options(), refresh_database: true)
	kept := c.create(flight_factory())
	deleted := c.create(flight_factory())
	model.delete(c.context(), deleted)!
	c.assert_model_exists(kept).assert_model_missing(deleted)
}

fn test_create_many_keeps_none_when_one_fails() {
	c := new(flight_options(), refresh_database: true)
	if _ := flight_factory().create_many_with(c.context(), 3, [fn (mut f Flight) {
		f.name = 'LAX'
	}])
	{
		assert false, 'three flights with one name were created'
	} else {
		assert db.is_unique_violation(err), err.msg()
	}
	c.assert_database_count('laraveltest_flights', 0)
}

fn test_a_tests_clients_share_random_values_but_keep_their_clocks() {
	fake := &factory.Faker{}
	first := new(flight_options(), refresh_database: true, faker: fake)
	second := new(flight_options(), refresh_database: true, faker: fake)

	// Each client's faker counts from its own application's clock...
	second.travel_to(time.new(year: 2030, month: 1, day: 1, hour: 9))
	assert second.faker().now().year == 2030
	assert first.faker().now().year != 2030

	// ...but the clients draw from one stream, so values don't repeat.
	mut words := map[string]bool{}
	for _ in 0 .. 50 {
		words[first.make(flight_factory()).name] = true
		words[second.make(flight_factory()).name] = true
	}
	assert words.len == 100

	// The faker hashes with the application's hasher, which tests give
	// bcrypt's 4 rounds.
	password := first.faker().password()
	assert password.starts_with('$2y$04$') && hash.check('password', password)
}

fn test_the_fakers_now_past_and_future_count_from_the_travelled_time() {
	c := new(flight_options())
	at := time.new(year: 2030, month: 3, day: 4, hour: 15, minute: 30)
	c.travel_to(at)
	assert c.faker().now().unix() == at.unix()
	past := c.faker().past(24 * time.hour)
	future := c.faker().future(24 * time.hour)
	assert past.unix() >= at.unix() - 86400 && past.unix() < at.unix()
	assert future.unix() > at.unix() && future.unix() <= at.unix() + 86400
	// A context without a faker of its own gets one with the
	// application's clock.
	assert factory.faker_of(c.app.context()).now().unix() == at.unix()
}

fn test_seeders_share_a_faker() {
	c := new(laravel.Options{
		...flight_options()
		seeders: [
			laravel.Seeder{
				name: 'flights'
				run:  fn (ctx context.Context) ! {
					flight_factory().create_many(ctx, 30)!
					flight_factory().create_many(ctx, 30)!
				}
			},
		]
	}, refresh_database: true)
	c.seed()
	c.assert_database_count('laraveltest_flights', 60)
}
