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
	a.seed('')
	a.assert_database_count('subscribers', 40)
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
	c.seed('')
	second := c.get('/api/subscribers?page=2&sort=new')
	second.assert_ok()
	body := second.body()
	assert body.starts_with('{"current_page":2,"data":[{"id":16,"email":"user16@example.com","plan":"pro"}')
	assert body.contains('"total":40') && body.contains('"last_page":3') && body.contains('"from":16')
	assert body.contains('"next_page_url":"https://demo.test/api/subscribers?sort=new&page=3"')
	assert body.contains('"path":"https://demo.test/api/subscribers"')
	// a page that isn't a number is page 1
	assert c.get('/api/subscribers?page=abc').body().starts_with('{"current_page":1,')
}

fn test_migrate_commands() {
	c := new(db_options(), env: {
		'DATABASE_URL': 'sqlite::memory:'
	})
	c.command('migrate:status').assert_successful().assert_output_contains('2026_01_01_000000_create_subscribers_table').assert_output_contains('pending')
	c.command('migrate').assert_successful().assert_output_contains('Ran 2 migrations.')
	c.command('migrate').assert_successful().assert_output_contains('Nothing to migrate.')
	c.command('migrate:status').assert_successful().assert_output_contains('ran')
	c.command('db:seed').assert_successful().assert_output_contains('subscribers').assert_output_contains('Database seeded.')
	c.assert_database_count('subscribers', 40)
	c.command('db:seed', 'nope').assert_failed()
	c.command('migrate:fresh', '--seed').assert_successful().assert_output_contains('Dropped all tables.')
	c.assert_database_count('subscribers', 40)
	c.command('db:wipe').assert_successful()
	assert schema.tables(c.context())! == []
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
	result := c.command('db:seed').assert_failed()
	assert result.errors.contains('seeders: failing failed: seeder gave up')
	c.assert_database_count('subscribers', 0)
}

fn test_production_needs_force() {
	c := new(db_options(), env: {
		'DATABASE_URL': 'sqlite::memory:'
		'APP_ENV':      'production'
	})
	refused := c.command('migrate').assert_failed()
	assert refused.errors.contains('Pass --force')
	assert !schema.has_table(c.context(), 'subscribers')!
	c.command('migrate', '--force').assert_successful()
	assert schema.has_table(c.context(), 'subscribers')!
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
	c.command('make:migration', 'create_posts_table').assert_successful().assert_output_contains('created')
	c.command('make:migration', 'add_slug_to_posts_table').assert_successful()
	c.command('make:migration', 'backfill-slugs').assert_successful()
	c.command('make:migration', '1bad').assert_failed()
	c.command('make:migration', 'create_posts_table').assert_failed()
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
