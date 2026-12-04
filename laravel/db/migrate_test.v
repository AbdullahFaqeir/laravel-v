module main

import context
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

fn names(statuses []db.MigrationStatus) []string {
	return statuses.map('${it.name}:${it.batch}:${if it.registered { 'listed' } else { 'not listed' }}')
}

@[heap]
struct Started {
mut:
	names []string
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
	// status reads the database, and creates nothing in it
	assert names(db.Migrator{ migrations: first }.status(ctx)!) == [
		'2026_01_01_000000_create_users:0:listed',
		'2026_01_02_000000_create_posts:0:listed',
	]
	assert !db.has_table(ctx, 'migrations')!
	mut started := &Started{}
	migrator := db.Migrator{
		migrations: first
		starting:   fn [mut started] (name string) {
			started.names << name
		}
	}
	assert migrator.migrate(ctx)! == 2
	assert migrator.migrate(ctx)! == 0
	assert started.names == ['2026_01_01_000000_create_users', '2026_01_02_000000_create_posts']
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
	assert names(db.Migrator{ migrations: second }.status(ctx)!) == [
		'2025_12_31_000000_older_branch:0:listed',
		'2026_01_01_000000_create_users:1:listed',
		'2026_01_02_000000_create_posts:1:listed',
		'2026_01_03_000000_add_slug:0:listed',
	]
	assert db.Migrator{ migrations: second }.migrate(ctx)! == 2
	// a migration the list no longer holds is reported, not hidden
	assert names(db.Migrator{ migrations: first }.status(ctx)!) == [
		'2025_12_31_000000_older_branch:2:not listed',
		'2026_01_01_000000_create_users:1:listed',
		'2026_01_02_000000_create_posts:1:listed',
		'2026_01_03_000000_add_slug:2:not listed',
	]
	// fresh drops everything and runs every migration again, in one batch
	assert db.Migrator{ migrations: second }.fresh(ctx)! == 4
	assert db.select[int](ctx, 'select distinct batch from migrations')! == [1]
}

fn create_parents_and_children(ctx context.Context) ! {
	db.exec(ctx, 'create table parents (id integer primary key)')!
	db.exec(ctx, 'create table children (id integer primary key, parent_id integer not null references parents (id))')!
	db.exec(ctx, 'insert into parents (id) values (1)')!
	db.exec(ctx, 'insert into children (id, parent_id) values (1, 1)')!
}

fn test_sqlite_migrations_check_foreign_keys_once_before_the_commit() {
	ctx := memory()
	// A migration may drop and remake a table that others refer to...
	remake := fn (ctx context.Context) ! {
		db.exec(ctx, 'drop table parents')!
		db.exec(ctx, 'create table parents (id integer primary key, name text)')!
		db.exec(ctx, 'insert into parents (id) values (1)')!
	}
	assert db.Migrator{
		migrations: [db.Migration{
			name: '1_create'
			run:  create_parents_and_children
		}, db.Migration{
			name: '2_remake'
			run:  remake
		}]
	}.migrate(ctx)! == 2
	assert db.select[i64](ctx, 'select count(*) from children')! == [i64(1)]
	// ...but not leave rows that refer to rows that are gone.
	orphan := fn (ctx context.Context) ! {
		db.exec(ctx, 'delete from parents')!
	}
	db.Migrator{
		migrations: [db.Migration{
			name: '3_orphan'
			run:  orphan
		}]
	}.migrate(ctx) or {
		assert err.msg() == 'migration `3_orphan` failed: db: the change leaves rows in `children` that refer to rows missing from `parents`'
		assert db.select[i64](ctx, 'select count(*) from parents')! == [i64(1)]
		// the connection checks foreign keys again
		db.exec(ctx, 'insert into children (id, parent_id) values (2, 99)') or {
			assert db.failure_of(err) == .foreign_key_violation
			return
		}
		assert false, 'foreign keys were left off'
		return
	}
	assert false
}

fn test_migrations_refuse_to_run_inside_a_transaction() {
	ctx := memory()
	db.transaction(ctx, fn (tx context.Context) ! {
		db.Migrator{
			migrations: [db.Migration{
				name: '1_create_users'
				run:  create_users
			}]
		}.migrate(tx) or {
			assert err.msg() == 'db: migrations need a connection pool, but this context is in a transaction'
			return
		}
		assert false
	})!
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
	db.Migrator{ migrations: all }.migrate(ctx) or {
		assert err.msg().starts_with('migration `2_broken` failed: db: no such table: no_such_table')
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
	]) == ['db: two migrations are named `a`', 'db: the migration `b` has no run function']
}
