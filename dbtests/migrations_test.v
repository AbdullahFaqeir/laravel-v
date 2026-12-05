module main

import context
import os
import time
import laravel.db
import laravel.db.mysql
import laravel.db.postgres
import laravel.db.sqlite
import laravel.schema

// These are the Go port's migrate_test.go tests. Its dump test is in
// dump_test.v.

const migration_drivers = [mysql.driver, postgres.driver, sqlite.driver]

fn migration_connect(conn db.Connection) !context.Context {
	database := db.open(
		drivers:     migration_drivers
		connections: {
			'default': conn
		}
	)!
	mut bg := context.background()
	return db.with_database(bg, database)
}

// isolated_urls returns the URL of an empty database on each server, and
// of a SQLite file.
fn isolated_urls(dir string) []string {
	file := os.join_path(dir, 'migrate_${os.ls(dir) or { []string{} }.len}.sqlite')
	mut urls := ['sqlite:' + file]
	for variable in ['LARAVEL_TEST_POSTGRES_URL', 'LARAVEL_TEST_MYSQL_URL', 'LARAVEL_TEST_MARIADB_URL'] {
		url := os.getenv(variable)
		if url == '' {
			continue
		}
		target := db.with_database_name(url, 'dbtest_migrate')
		ctx := migration_connect(db.Connection{ url: target }) or { panic(err) }
		db.exec(ctx, 'select 1') or {
			db.create_database(target, migration_drivers) or { panic(err) }
		}
		schema.drop_all_tables(ctx) or { panic(err) }
		urls << target
	}
	return urls
}

fn work_dir() string {
	dir := os.join_path(os.vtmp_dir(), 'laravel_migrate_${os.getpid()}')
	os.mkdir_all(dir) or { panic(err) }
	return dir
}

fn create_table(name string) fn (ctx context.Context) ! {
	return fn [name] (ctx context.Context) ! {
		schema.create(ctx, name, fn (mut table schema.Blueprint) {
			table.id()
			table.string('name').nullable()
		})!
	}
}

struct Started {
mut:
	names  []string
	inside []bool
}

struct MigrationRow {
	migration string
	batch     int
}

fn test_migrate_runs_pending_migrations_in_name_order_and_records_their_batch() {
	for url in isolated_urls(work_dir()) {
		ctx := migration_connect(db.Connection{ url: url })!
		mut started := &Started{}
		// The posts migration refers to users, so it fails unless it
		// runs second.
		posts := db.Migration{
			name: '2026_11_10_120100_create_posts_table'
			run:  fn (ctx context.Context) ! {
				schema.create(ctx, 'posts', fn (mut table schema.Blueprint) {
					table.id()
					table.foreign_id('user_id').constrained()
				})!
			}
		}
		users := db.Migration{
			name: '2026_11_10_120000_create_users_table'
			run:  create_table('users')
		}
		starting := fn [mut started] (name string) {
			started.names << name
		}
		migrator := db.Migrator{
			migrations: [posts, users]
			starting:   starting
		}
		assert migrator.migrate(ctx)! == 2, url
		assert started.names == ['2026_11_10_120000_create_users_table',
			'2026_11_10_120100_create_posts_table']

		// A second run has nothing to do, and a new migration runs in
		// the next batch.
		assert migrator.migrate(ctx)! == 0
		later := db.Migrator{
			migrations: [users, db.Migration{
				name: '2026_11_11_090000_create_tags_table'
				run:  create_table('tags')
			}]
			starting:   starting
		}
		assert later.migrate(ctx)! == 1

		statuses := later.status(ctx)!
		assert statuses.map(it.name) == ['2026_11_10_120000_create_users_table',
			'2026_11_10_120100_create_posts_table', '2026_11_11_090000_create_tags_table']
		assert statuses.map(it.batch) == [1, 1, 2]
		assert statuses.map(it.registered) == [true, false, true]
		records := db.table('migrations').order_by('id').get[MigrationRow](ctx)!
		assert records.len == 3 && records[2].migration == '2026_11_11_090000_create_tags_table'
		schema.drop_all_tables(ctx)!
	}
}

fn test_a_failed_migration_leaves_no_record() {
	for url in isolated_urls(work_dir()) {
		ctx := migration_connect(db.Connection{ url: url })!
		migrator := db.Migrator{
			migrations: [
				db.Migration{
					name: '2026_11_10_120000_create_users_table'
					run:  create_table('users')
				},
				db.Migration{
					name: '2026_11_10_130000_create_flights_table'
					run:  fn (ctx context.Context) ! {
						create_table('flights')(ctx)!
						return error('the backfill broke')
					}
				},
				db.Migration{
					name: '2026_11_10_140000_create_tags_table'
					run:  create_table('tags')
				},
			]
		}
		migrator.migrate(ctx) or {
			assert err.msg().contains('migration `2026_11_10_130000_create_flights_table` failed')
				&& err.msg().contains('the backfill broke'), err.msg()
		}
		statuses := migrator.status(ctx)!
		assert statuses.map(it.batch) == [1, 0, 0], 'want the failed migration and the one after it pending'
		// MySQL and MariaDB commit when a statement creates a table, so
		// only the databases with transactional DDL roll the table back.
		if db.dialect_of(ctx)! !in [.mysql, .mariadb] {
			assert !schema.has_table(ctx, 'flights')!, 'want the failed migration rolled back'
		}
		schema.drop_all_tables(ctx)!
	}
}

fn slow_migration(name string) db.Migration {
	return db.Migration{
		name: name
		run:  fn [name] (ctx context.Context) ! {
			db.table('runs').insert(ctx, {
				'migration': name
			})!
			time.sleep(50 * time.millisecond)
			create_table('table_' + name[name.len - 1..])(ctx)!
		}
	}
}

fn migrate_in_a_process(url string, done chan string) {
	ctx := migration_connect(db.Connection{ url: url }) or {
		done <- err.msg()
		return
	}
	db.Migrator{
		migrations: [slow_migration('2026_11_10_120000_a'), slow_migration('2026_11_10_120000_b')]
	}.migrate(ctx) or {
		done <- err.msg()
		return
	}
	done <- ''
}

fn test_migrations_run_once_when_two_processes_migrate_at_once() {
	for url in isolated_urls(work_dir()) {
		ctx := migration_connect(db.Connection{ url: url })!
		schema.create(ctx, 'runs', fn (mut table schema.Blueprint) {
			table.string('migration')
		})!
		// A second run of a migration either adds a row to runs or fails
		// to create a table that exists.
		done := chan string{cap: 2}
		for _ in 0 .. 2 {
			spawn migrate_in_a_process(url, done)
		}
		for _ in 0 .. 2 {
			problem := <-done
			assert problem == '', '${url}: ${problem}'
		}
		runs := db.table('runs').order_by('migration').pluck[string](ctx, 'migration')!
		assert runs == ['2026_11_10_120000_a', '2026_11_10_120000_b'], url
		schema.drop_all_tables(ctx)!
	}
}

fn test_migrate_on_a_pool_of_one_connection() {
	for url in isolated_urls(work_dir()) {
		ctx := migration_connect(db.Connection{
			url:             url
			max_connections: 1
		})!
		// The lock holds the pool's only connection, so a migration
		// waiting for another would wait forever.
		migrator := db.Migrator{
			migrations: [
				db.Migration{
					name: '2026_11_10_120000_create_users_table'
					run:  create_table('users')
				},
			]
		}
		if db.dialect_of(ctx)! == .sqlite {
			assert migrator.migrate(ctx)! == 1
		} else {
			migrator.migrate(ctx) or {
				assert err.msg().contains('two or more connections'), err.msg()
				continue
			}
			assert false, '${url}: migrate ran on one connection'
		}
	}
}

fn test_fresh_drops_every_table_then_migrates() {
	for url in isolated_urls(work_dir()) {
		ctx := migration_connect(db.Connection{ url: url })!
		schema.create(ctx, 'parents', fn (mut table schema.Blueprint) {
			table.id()
		})!
		schema.create(ctx, 'children', fn (mut table schema.Blueprint) {
			table.id()
			table.foreign_id('parent_id').constrained()
		})!
		parent := db.table('parents').insert_get_id(ctx, {
			'id': 1
		})!
		db.table('children').insert(ctx, {
			'parent_id': parent
		})!
		db.exec(ctx, 'create view parent_ids as select id from parents')!

		migrator := db.Migrator{
			migrations: [
				db.Migration{
					name: '2026_11_10_120000_create_users_table'
					run:  create_table('users')
				},
			]
		}
		assert migrator.fresh(ctx)! == 1
		assert !schema.has_table(ctx, 'parents')! && !schema.has_table(ctx, 'children')!
		assert schema.has_table(ctx, 'users')! && schema.has_table(ctx, 'migrations')!
		if _ := db.exec(ctx, 'select * from parent_ids') {
			assert false, 'the view outlived fresh'
		}
		schema.drop_all_tables(ctx)!
	}
}

fn test_migrate_goes_on_after_work_that_failed_after_a_migration_committed() {
	for url in isolated_urls(work_dir()) {
		ctx := migration_connect(db.Connection{ url: url })!
		migrator := db.Migrator{
			migrations: [
				db.Migration{
					name: '2026_11_10_120000_notify_admins'
					run:  fn (ctx context.Context) ! {
						db.after_commit(ctx, fn (_ context.Context) ! {
							return error('the mailer is down')
						})!
					}
				},
				db.Migration{
					name: '2026_11_10_130000_create_flights_table'
					run:  create_table('flights')
				},
			]
		}
		// The first migration committed, so migrate goes on to the next.
		assert migrator.migrate(ctx)! == 2
		schema.drop_all_tables(ctx)!
	}
}

fn test_no_transaction_migrations_run_on_the_pool() {
	for url in isolated_urls(work_dir()) {
		ctx := migration_connect(db.Connection{ url: url })!
		mut seen := &Started{}
		run := fn [mut seen] (ctx context.Context) ! {
			seen.inside << db.in_transaction(ctx)
		}
		migrator := db.Migrator{
			migrations: [
				db.Migration{
					name: '2026_11_10_120000_a'
					run:  run
				},
				db.Migration{
					name:           '2026_11_10_120000_b'
					run:            run
					no_transaction: true
				},
			]
		}
		migrator.migrate(ctx)!
		assert seen.inside == [true, false], url
		schema.drop_all_tables(ctx)!
	}
}

fn test_sqlite_migrations_change_tables_that_others_refer_to() {
	file := os.join_path(work_dir(), 'refer.sqlite')
	os.rm(file) or {}
	ctx := migration_connect(db.Connection{ url: 'sqlite:' + file })!
	first := db.Migration{
		name: '2026_11_10_120000_create_tables'
		run:  fn (ctx context.Context) ! {
			create_table('users')(ctx)!
			schema.create(ctx, 'posts', fn (mut table schema.Blueprint) {
				table.id()
				table.foreign_id('user_id').constrained().cascade_on_delete()
			})!
		}
	}
	db.Migrator{
		migrations: [first]
	}.migrate(ctx)!
	user := db.table('users').insert_get_id(ctx, {
		'name': 'Taylor'
	})!
	db.table('posts').insert(ctx, {
		'user_id': user
	})!
	db.Migrator{
		migrations: [first, db.Migration{
			name: '2026_11_10_130000_require_names'
			run:  fn (ctx context.Context) ! {
				schema.alter(ctx, 'users', fn (mut table schema.Blueprint) {
					table.string('name').length(100).change()
				})!
			}
		}]
	}.migrate(ctx)!
	assert db.table('posts').count(ctx)! == 1, 'the posts were deleted when users was rebuilt'
}

fn test_create_database_creates_a_missing_database() {
	for variable in ['LARAVEL_TEST_POSTGRES_URL', 'LARAVEL_TEST_MYSQL_URL', 'LARAVEL_TEST_MARIADB_URL'] {
		url := os.getenv(variable)
		if url == '' {
			eprintln('skipped: ${variable} is not set')
			continue
		}
		missing := db.with_database_name(url, 'missing_dbtest_migrate')
		server := migration_connect(db.Connection{ url: url })!
		drop := 'drop database if exists ${db.quote(db.dialect_of(server)!, 'missing_dbtest_migrate')}'
		db.exec(server, drop)!
		ctx := migration_connect(db.Connection{ url: missing })!
		db.exec(ctx, 'select 1') or {
			assert db.failure_of(err) == .missing_database, err.msg()
			db.create_database(missing, migration_drivers)!
			db.exec(ctx, 'select 1')!
			// Creating it again does nothing.
			db.create_database(missing, migration_drivers)!
			mut database := db.from(ctx)!
			database.close()
			db.exec(server, drop)!
			continue
		}
		assert false, '${variable}: a missing database answered'
	}
}

fn test_sqlite_skips_a_migration_that_ran_while_it_waited_for_the_write_lock() {
	url := 'sqlite:' + os.join_path(work_dir(), 'migrate_waited.sqlite')
	migrations := [db.Migration{
		name: '2026_11_10_120000_create_users_table'
		run:  create_table('users')
	}]
	// The first process finds the migration pending, then waits while the
	// second one runs it.
	waiting := chan bool{cap: 1}
	ran_elsewhere := chan bool{cap: 1}
	result := chan string{cap: 1}
	spawn fn [url, migrations, waiting, ran_elsewhere, result] () {
		ctx := migration_connect(db.Connection{ url: url }) or {
			result <- err.msg()
			return
		}
		db.Migrator{
			migrations: migrations
			starting:   fn [waiting, ran_elsewhere] (_ string) {
				waiting <- true
				_ := <-ran_elsewhere
			}
		}.migrate(ctx) or {
			result <- err.msg()
			return
		}
		result <- ''
	}()
	_ := <-waiting
	second := migration_connect(db.Connection{ url: url })!
	ran := db.Migrator{
		migrations: migrations
	}.migrate(second)!
	assert ran == 1, 'the second process ran ${ran}, want 1'
	ran_elsewhere <- true
	problem := <-result
	assert problem == '', 'the first process failed with ${problem}, want it to skip the migration'
}
