module main

import context
import time
import laravel.db
import laravel.db.sqlite

fn memory() context.Context {
	d := db.open(
		drivers:     [sqlite.driver]
		connections: {
			'default': db.Connection{
				url: 'sqlite::memory:'
			}
		}
	) or { panic(err) }
	mut bg := context.background()
	return db.with_database(bg, d)
}

fn create_users(ctx context.Context) ! {
	db.exec(ctx, 'create table users (id integer primary key, name text not null)')!
}

fn create_posts(ctx context.Context) ! {
	db.exec(ctx, 'create table posts (id integer primary key, title text not null)')!
}

fn broken(ctx context.Context) ! {
	db.exec(ctx, 'create table half_done (id integer primary key)')!
	db.exec(ctx, 'insert into half_done (id) values (1)')!
	db.exec(ctx, 'insert into no_such_table (id) values (1)')!
}

fn add_slug(ctx context.Context) ! {
	db.exec(ctx, 'alter table posts add column slug text')!
}

fn none_reported(_ string, _ time.Duration) {}

fn names(states []db.MigrationState) []string {
	return states.map('${it.name}:${it.batch}:${it.status}')
}

fn test_migrate_runs_pending_migrations_once_in_name_order() {
	ctx := memory()
	first := [
		db.Migration{
			name: '2026_01_02_000000_create_posts'
			run:  create_posts
		},
		db.Migration{
			name: '2026_01_01_000000_create_users'
			run:  create_users
		},
	]
	assert db.migrate(ctx, first, none_reported)! == 2
	assert db.migrate(ctx, first, none_reported)! == 0
	assert db.select[string](ctx, 'select migration from migrations order by id')! == [
		'2026_01_01_000000_create_users',
		'2026_01_02_000000_create_posts',
	]

	mut second := first.clone()
	second << db.Migration{
		name: '2026_01_03_000000_add_slug'
		run:  add_slug
	}
	second << db.Migration{
		name: '2025_12_31_000000_older_branch'
		run:  fn (ctx context.Context) ! {}
	}
	assert names(db.migration_states(ctx, second)!) == [
		'2025_12_31_000000_older_branch:0:pending, out of order',
		'2026_01_01_000000_create_users:1:ran',
		'2026_01_02_000000_create_posts:1:ran',
		'2026_01_03_000000_add_slug:0:pending',
	]
	assert db.migrate(ctx, second, none_reported)! == 2
	// a migration the list no longer holds is reported, not hidden
	assert names(db.migration_states(ctx, first)!) == [
		'2025_12_31_000000_older_branch:2:ran, not registered',
		'2026_01_01_000000_create_users:1:ran',
		'2026_01_02_000000_create_posts:1:ran',
		'2026_01_03_000000_add_slug:2:ran, not registered',
	]
}

fn test_a_failed_migration_rolls_back_and_stops_the_run() {
	ctx := memory()
	all := [
		db.Migration{
			name: '1_create_users'
			run:  create_users
		},
		db.Migration{
			name: '2_broken'
			run:  broken
		},
		db.Migration{
			name: '3_create_posts'
			run:  create_posts
		},
	]
	db.migrate(ctx, all, none_reported) or {
		assert err.msg().starts_with('migrations: 2_broken failed: db: no such table: no_such_table')
		// the first stays applied, the broken one left nothing, the third never ran
		assert db.select[string](ctx, "select name from sqlite_master where type = 'table' and name not like 'sqlite_%' order by name")! == [
			'migrations',
			'users',
		]
		assert db.select[string](ctx, 'select migration from migrations')! == ['1_create_users']
		return
	}
	assert false
}

fn test_mistakes_in_the_list() {
	assert db.check_migrations([
		db.Migration{
			name: 'a'
			run:  create_users
		},
		db.Migration{
			name: 'a'
			run:  create_posts
		},
		db.Migration{
			name: 'b'
		},
	]) == ['migrations: a is listed twice', 'migrations: b has no run function']
}
