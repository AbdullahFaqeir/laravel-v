module main

import context
import os
import time
import laravel.db
import laravel.db.mysql
import laravel.db.postgres
import laravel.db.sqlite
import laravel.schema

// These are the Go port's db_test.go tests of opening connections.

const connection_drivers = [mysql.driver, postgres.driver, sqlite.driver]

fn open_with(conn db.Connection, base_path string) !context.Context {
	database := db.open(
		drivers:     connection_drivers
		base_path:   base_path
		connections: {
			'default': conn
		}
	)!
	mut bg := context.background()
	return db.with_database(bg, database)
}

fn test_open_names_the_missing_driver() {
	db.open(
		drivers:     [postgres.driver]
		connections: {
			'default': db.Connection{
				url: 'mysql://root:secret@127.0.0.1/app'
			}
		}
	) or {
		assert err.msg().contains('add the mysql.driver driver to drivers'), err.msg()
		assert !err.msg().contains('secret')
		db.open(
			drivers:     connection_drivers
			connections: {
				'default': db.Connection{
					url: '127.0.0.1/app'
				}
			}
		) or {
			assert err.msg().contains('which has no scheme'), err.msg()
			return
		}
		assert false, 'a URL without a scheme opened'
		return
	}
	assert false, 'a URL without its driver opened'
}

struct Unreachable {
	name string
	url  string
	want db.Failure
}

fn test_connection_failures_leave_out_the_sql() {
	dir := os.join_path(os.vtmp_dir(), 'laravel_conn_${os.getpid()}')
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	mut cases := [
		Unreachable{'sqlite in a missing directory', 'sqlite://${dir}/missing/database.sqlite', .connection_failure},
	]
	for variable in ['LARAVEL_TEST_POSTGRES_URL', 'LARAVEL_TEST_MYSQL_URL'] {
		url := os.getenv(variable)
		if url == '' {
			continue
		}
		scheme := url.all_before('://')
		authority := url.all_after('://').all_before('/')
		user := if authority.contains('@') { authority.all_before_last('@') + '@' } else { '' }
		cases << Unreachable{"${scheme} database that doesn't exist", db.with_database_name(url,
			'dbtest_missing'), .missing_database}
		cases << Unreachable{"${scheme} server that isn't listening", '${scheme}://${user}127.0.0.1:1/laravel', .connection_failure}
	}
	for c in cases {
		ctx := open_with(db.Connection{ url: c.url }, '')!
		db.exec(ctx, 'select 1') or {
			assert db.failure_of(err) == c.want, '${c.name}: failure ${db.failure_of(err)} from ${err.msg()}'
			assert !err.msg().contains('(SQL:'), "${c.name}: got ${err.msg()}, want the connection's error alone"
			continue
		}
		assert false, '${c.name}: the query ran'
	}
}

fn test_sqlite_resolves_relative_paths_against_the_base_path() {
	dir := os.join_path(os.vtmp_dir(), 'laravel_base_${os.getpid()}')
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	ctx := open_with(db.Connection{ url: 'sqlite:database.sqlite' }, dir)!
	db.exec(ctx, 'create table notes (body text)')!
	assert os.exists(os.join_path(dir, 'database.sqlite')), "the database isn't in the base path"
}

struct InitCase {
	name  string
	url   string
	init  []string
	query string
	want  string
}

fn test_connection_init_runs_on_every_new_connection() {
	cases := [
		InitCase{'sqlite', 'sqlite::memory:', ['pragma user_version = 42'], 'pragma user_version', '42'},
		InitCase{'postgres', os.getenv('LARAVEL_TEST_POSTGRES_URL'), [
			"set application_name = 'laravel-init-test'",
		], 'show application_name', 'laravel-init-test'},
		InitCase{'mysql', os.getenv('LARAVEL_TEST_MYSQL_URL'), ["set @laravel_init_test = 'ok'"], 'select @laravel_init_test', 'ok'},
	]
	for c in cases {
		if c.url == '' {
			eprintln('skipped: no ${c.name} URL is set')
			continue
		}
		ctx := open_with(db.Connection{
			url:  c.url
			init: c.init
		}, '')!
		got := db.select_one[string](ctx, c.query)!
		assert got == c.want, '${c.name} init query = ${got}'

		// An init statement that fails makes the connection fail cleanly.
		bad := open_with(db.Connection{
			url:  c.url
			init: ['select * from dbtest_nonexistent_init_table']
		}, '')!
		if _ := db.exec(bad, 'select 1') {
			assert false, '${c.name}: an invalid init succeeded'
		}
	}
}

fn test_statement_savepoints_commit_after_a_handled_failed_statement() {
	url := os.getenv('LARAVEL_TEST_POSTGRES_URL')
	if url == '' {
		eprintln('skipped: LARAVEL_TEST_POSTGRES_URL is not set')
		return
	}
	ctx := open_with(db.Connection{
		url:                  url
		statement_savepoints: true
	}, '')!
	schema.drop_if_exists(ctx, 'dbtest_guarded')!
	schema.create(ctx, 'dbtest_guarded', fn (mut table schema.Blueprint) {
		table.integer('id').primary()
	})!
	defer {
		schema.drop_if_exists(ctx, 'dbtest_guarded') or {}
	}
	db.transaction(ctx, fn (tx context.Context) ! {
		db.table('dbtest_guarded').insert(tx, {
			'id': 1
		})!
		db.table('dbtest_guarded').insert(tx, {
			'id': 1
		}) or {
			assert db.is_unique_violation(err), 'the duplicate insert returned ${err.msg()}'
			return
		}
		return error('the duplicate insert succeeded')
	})!
	assert db.table('dbtest_guarded').count(ctx)! == 1

	// Without them, PostgreSQL refuses to commit after a failed statement.
	plain := open_with(db.Connection{ url: url }, '')!
	db.exec(plain, 'delete from dbtest_guarded')!
	db.transaction(plain, fn (tx context.Context) ! {
		db.table('dbtest_guarded').insert(tx, {
			'id': 1
		})!
		db.table('dbtest_guarded').insert(tx, {
			'id': 1
		}) or { return }
	}) or {}
	assert db.table('dbtest_guarded').count(plain)! == 0, 'without statement savepoints, the transaction committed after a failed statement'
}

fn test_queries_without_a_database_explain_why() {
	database := db.open(drivers: connection_drivers)!
	mut bg := context.background()
	ctx := db.with_database(bg, database)
	db.table('posts').pluck[string](ctx, 'title') or {
		assert err.msg().contains('no database is configured; set DATABASE_URL'), err.msg()
		return
	}
	assert false, 'a query without a database ran'
}

// max_lifetime replaces a connection that has been open too long, which
// the Go port's MaxLifetime does through database/sql.
fn test_a_connection_past_its_lifetime_is_replaced() {
	dir := os.join_path(os.vtmp_dir(), 'laravel_lifetime_${os.getpid()}')
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	url := 'sqlite:' + os.join_path(dir, 'lifetime.sqlite')
	setup := open_with(db.Connection{ url: url }, '')!
	db.exec(setup, 'create table opens (n integer)')!
	for lifetime, want in {
		time.Duration(0):    1
		30 * time.millisecond: 2
	} {
		db.exec(setup, 'delete from opens')!
		ctx := open_with(db.Connection{
			url:          url
			init:         ['insert into opens (n) values (1)']
			max_lifetime: lifetime
		}, '')!
		db.select_one[int](ctx, 'select 1')!
		time.sleep(60 * time.millisecond)
		db.select_one[int](ctx, 'select 1')!
		opens := db.select_one[int](ctx, 'select count(*) from opens')!
		assert opens == want, 'with a lifetime of ${lifetime}, ${opens} connections opened'
	}
}
