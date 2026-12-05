// Module clientsuite holds the checks that the test client's database
// features must pass on every server database: a copy of the test
// database beside yours, and a transaction for each test.
module clientsuite

import context
import laravel
import laravel.config
import laravel.db
import laravel.laraveltest
import laravel.routing
import laravel.schema
import laravel.web

struct Account {
	id      i64
	email   string
	balance int
}

fn create_accounts(ctx context.Context) ! {
	schema.create(ctx, 'accounts', fn (mut table schema.Blueprint) {
		table.id()
		table.string('email').unique()
		table.integer('balance').default(0)
	})!
	schema.create(ctx, 'receipts', fn (mut table schema.Blueprint) {
		table.id()
		table.string('note')
	})!
}

fn seed_accounts(ctx context.Context) ! {
	db.table('accounts').insert_many(ctx, [
		db.row({
			'email':   'taylor@example.com'
			'balance': 100
		}),
		db.row({
			'email':   'abigail@example.com'
			'balance': 50
		}),
	])!
}

fn note(ctx context.Context, text string) ! {
	db.table('receipts').insert(ctx, {
		'note': text
	})!
}

fn routes(mut route routing.Router, _ &config.Config) {
	route.post('/accounts', fn (mut r web.Request) web.Response {
		id := db.table('accounts').insert_get_id(r, {
			'email': r.input('email')
		}) or {
			if db.is_unique_violation(err) {
				return web.abort_with(422, 'That address is taken.')
			}
			return web.fail(err)
		}
		return web.text('${id}').with_status(201)
	})
	route.post('/deposit', fn (mut r web.Request) web.Response {
		fail := r.input('fail') == 'yes'
		db.transaction(r, fn [fail] (tx context.Context) ! {
			db.table('accounts').where_eq('email', 'taylor@example.com').increment(tx, 'balance',
				10)!
			// a write that must survive a rollback
			note(db.outside(tx), 'attempted')!
			db.after_commit(tx, fn (ctx context.Context) ! {
				note(ctx, 'deposited')!
			})!
			if fail {
				return error('the bank said no')
			}
		}) or { return web.abort_with(402, err.msg()) }
		return web.no_content()
	})
}

// options describes the application under test, whose own database is the
// one url names.
pub fn options(url string, driver db.Driver) laravel.Options {
	return laravel.Options{
		routes:     laravel.Routes{
			web: routes
		}
		drivers:    [driver]
		migrations: [db.Migration{
			name: '2026_01_01_000000_create_accounts'
			run:  create_accounts
		}]
		seeders:    [laravel.Seeder{
			name: 'accounts'
			run:  seed_accounts
		}]
		env:        {
			'APP_ENV':      'testing'
			'DATABASE_URL': url
		}
	}
}

fn check(condition bool, what string) ! {
	if !condition {
		return error('FAILED: ${what}')
	}
}

fn notes(c &laraveltest.Client) []string {
	return db.table('receipts').order_by('id').pluck[string](c.context(), 'note') or { ['error: ${err.msg()}'] }
}

// run makes every check on the database that url's server holds. url
// names the application's own database, which the tests must never touch.
pub fn run(url string, driver db.Driver) ! {
	opts := options(url, driver)
	scheme := url.all_before(':')

	// --- a test's writes are in its transaction
	first := laraveltest.new(opts, refresh_database: true)
	first.post('/accounts', {
		'email': 'one@example.com'
	}).assert_status(201)
	first.assert_database_has('accounts', {
		'email': 'one@example.com'
	})
	// A statement that fails doesn't end the test's transaction, which on
	// PostgreSQL refuses every statement after a failed one.
	first.post('/accounts', {
		'email': 'one@example.com'
	}).assert_status(422)
	first.assert_database_count('accounts', 1)
	first_id := db.table('accounts').max[i64](first.context(), 'id')!

	// --- the next test starts clean, and doesn't wait for the first's locks
	second := laraveltest.new(opts, refresh_database: true)
	second.assert_database_empty('accounts')
	second.post('/accounts', {
		'email': 'one@example.com'
	}).assert_status(201)
	second_id := db.table('accounts').max[i64](second.context(), 'id')!
	check(second_id > first_id, 'IDs keep counting from one test to the next: ${first_id} then ${second_id}')!
	// the first client ended when the second was made
	db.table('accounts').count(first.context()) or {
		check(err.msg().contains('the transaction has ended'), 'the first client has ended: ${err.msg()}')!
	}

	// --- two clients at once each see their own writes. Their open
	// transactions wait for each other's locks, as two requests would in
	// production, so these two write rows that don't collide. (On MySQL, a
	// transaction that has rolled back an insert keeps the end of the table
	// locked, and every other transaction's insert waits for it.)
	left := laraveltest.new(opts, refresh_database: true)
	right := laraveltest.new(opts, refresh_database: true, keep_clients: true)
	left.post('/accounts', {
		'email': 'left@example.com'
	}).assert_status(201)
	right.post('/accounts', {
		'email': 'right@example.com'
	}).assert_status(201)
	left.assert_database_count('accounts', 1).assert_database_missing('accounts', {
		'email': 'right@example.com'
	})
	right.assert_database_count('accounts', 1).assert_database_missing('accounts', {
		'email': 'left@example.com'
	})

	// --- the application's own transactions are savepoints in the test's
	third := laraveltest.new(opts, refresh_database: true)
	third.seed()
	third.assert_database_count('accounts', 2)
	third.request('POST', '/deposit').assert_status(204)
	third.assert_database_has('accounts', {
		'email':   'taylor@example.com'
		'balance': 110
	})
	check(notes(third) == ['attempted', 'deposited'], 'work held for the commit runs when the application\'s transaction ends: ${notes(third)}')!
	third.post('/deposit', {
		'fail': 'yes'
	}).assert_status(402)
	third.assert_database_has('accounts', {
		'email':   'taylor@example.com'
		'balance': 110
	})
	// db.outside stays inside the test's transaction, where the savepoint's
	// rollback takes its write too; the held work is discarded.
	check(notes(third) == ['attempted', 'deposited'], 'a rolled back transaction leaves nothing: ${notes(third)}')!
	third.command('db:seed').assert_failed()
	third.assert_database_count('accounts', 2)

	// --- the application's own database was never used: nothing made it
	mut conn := driver.open(db.Options{
		url:    url
		scheme: scheme
	}) or {
		check(db.failure_of(err) == .missing_database, 'the application\'s database is still missing: ${err.msg()}')!
		return
	}
	conn.close()
	return error('FAILED: the tests created the application\'s own database')
}

@[heap]
struct Runs {
mut:
	n int
}

// run_seed_once checks that seed_once seeds a copy of the test database
// once, with rows that every test starts with. url names the application's
// own database, which must differ from the one run is given, since one
// test program seeds a copy one way.
pub fn run_seed_once(url string, driver db.Driver) ! {
	// The copy is rebuilt, and seeded, whatever an earlier run left.
	name := db.database_name(url)
	for n in 1 .. 5 {
		mut stale := driver.open(db.Options{
			url:    db.with_database_name(url, '${name}_test_${n}')
			scheme: url.all_before(':')
		}) or { continue }
		stale.exec("update laraveltest_build set binary_sha256 = 'an earlier build'", []db.Value{}) or {}
		stale.close()
	}
	runs := &Runs{}
	opts := laravel.Options{
		...options(url, driver)
		seeders: [
			laravel.Seeder{
				name: 'accounts'
				run:  fn [runs] (ctx context.Context) ! {
					mut counted := unsafe { runs }
					counted.n++
					seed_accounts(ctx)!
				}
			},
		]
	}
	first := laraveltest.new(opts, refresh_database: true, seed_once: ['accounts'])
	first.post('/accounts', {
		'email': 'one@example.com'
	}).assert_status(201)
	first.assert_database_count('accounts', 3)

	// The seeded rows are committed, so the next test starts with them,
	// without the first test's.
	second := laraveltest.new(opts, refresh_database: true, seed_once: ['accounts'])
	second.assert_database_has('accounts', {
		'email': 'taylor@example.com'
	}).assert_database_count('accounts', 2)
	check(runs.n == 1, 'the seeder ran ${runs.n} times, want once')!

	// Every test of the program seeds the copy the same way.
	if _ := laraveltest.try_new(opts, refresh_database: true) {
		return error('FAILED: a test without seed_once used the seeded copy')
	} else {
		want := 'laraveltest: preparing the test database: this test seeds the database once with no seeders, but an earlier test of the program seeded it with `accounts`; give every test of a program the same seed_once, such as in a shared helper'
		check(err.msg() == want, 'the failure is ${err.msg()}')!
	}
}
