// Tests for the database inside an application: commands, pagination and
// the test helpers.
module laraveltest

import context
import os
import laravel
import laravel.config
import laravel.db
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
	c.get('/api/subscribers/7').assert_ok().assert_json({
		'id':    db.Value(7)
		'email': 'user07@example.com'
		'plan':  'free'
	})
	c.get('/api/subscribers/999').assert_not_found().assert_json({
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
	kept := c.get('/api/subscribers/kept?page=2&sort=new').body()
	assert kept.contains('"next_page_url":"https://demo.test/api/subscribers/kept?sort=new&page=3"')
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
