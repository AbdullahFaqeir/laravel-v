module main

import context
import os
import laravel.db
import laravel.db.mysql
import laravel.db.postgres
import laravel.db.sqlite
import laravel.schema

const dump_drivers = [mysql.driver, postgres.driver, sqlite.driver]

fn dump_connect(url string) !context.Context {
	database := db.open(
		drivers:     dump_drivers
		connections: {
			'default': db.Connection{
				url: url
			}
		}
	)!
	mut bg := context.background()
	return db.with_database(bg, database)
}

// fresh_database makes an empty database named dbtest_dump on a server.
fn fresh_database(variable string) ?string {
	url := os.getenv(variable)
	if url == '' {
		eprintln('skipped: ${variable} is not set')
		return none
	}
	target := db.with_database_name(url, 'dbtest_dump')
	ctx := dump_connect(target) or { panic(err) }
	db.exec(ctx, 'select 1') or {
		if db.failure_of(err) != .missing_database {
			panic(err)
		}
		db.create_database(target, dump_drivers) or { panic(err) }
	}
	return target
}

fn temp_dir() string {
	dir := os.join_path(os.vtmp_dir(), 'laravel_dump_${os.getpid()}')
	os.mkdir_all(dir) or { panic(err) }
	return dir
}

// The Go port's test: a dump squashes a migration that makes PostgreSQL
// objects of every kind, and loads after fresh has dropped them.
fn test_fresh_on_postgres_drops_types_routines_and_sequences_so_a_dump_loads_again() {
	url := fresh_database('LARAVEL_TEST_POSTGRES_URL') or { return }
	ctx := dump_connect(url)!
	// Raw SQL creates each object without "if not exists", so a second
	// run fails unless fresh dropped the first.
	objects := db.Migration{
		name: '2026_11_10_120000_create_objects'
		run:  fn (ctx context.Context) ! {
			for statement in ['create extension if not exists citext',
				"create type mood as enum ('happy', 'sad')",
				'create domain positive as integer check (value > 0)',
				"create function add_one(i positive) returns integer language sql as 'select i + 1'",
				'create sequence tickets',
				'create table people (id bigserial primary key, email citext not null, mood mood, age positive)'] {
				db.exec(ctx, statement)!
			}
		}
	}
	migrator := db.Migrator{
		migrations: [objects]
	}
	for _ in 0 .. 2 {
		migrator.fresh(ctx)!
	}

	path := os.join_path(temp_dir(), 'postgres-schema.sql')
	db.dump_schema(ctx, path, false)!
	contents := os.read_file(path)!

	// The dump squashes the migration, and loads after fresh drops what
	// it creates.
	squashed := db.Migrator{
		schema: db.SchemaDump{
			path:     'postgres-schema.sql'
			contents: contents
		}
	}
	assert squashed.fresh(ctx)! == 0
	got := db.select[string](ctx, "select concat_ws(' ',
		(select count(*) from pg_type where typname in ('mood', 'positive')),
		add_one(1), nextval('tickets'),
		(select count(*) from migrations),
		(select count(*) from pg_extension where extname = 'citext'))")!
	assert got == ['2 2 1 1 1']
	db.table('people').insert(ctx, {
		'email': 'Taylor@Laravel.com'
		'mood':  'happy'
		'age':   40
	})!
	schema.drop_all_tables(ctx)!
}

fn create_notes(ctx context.Context) ! {
	schema.create(ctx, 'dump_notes', fn (mut table schema.Blueprint) {
		table.id()
		table.string('title').unique()
		table.timestamps()
	})!
}

fn add_body(ctx context.Context) ! {
	schema.alter(ctx, 'dump_notes', fn (mut table schema.Blueprint) {
		table.text('body').nullable()
	})!
}

// A dump takes the place of the migrations it squashes, and the ones
// added after it still run.
fn dump_round_trip(ctx context.Context, name string) ! {
	first := db.Migration{
		name: '2026_01_01_000000_create_dump_notes'
		run:  create_notes
	}
	second := db.Migration{
		name: '2026_01_02_000000_add_body_to_dump_notes'
		run:  add_body
	}
	assert db.Migrator{
		migrations: [first]
	}.fresh(ctx)! == 1
	db.table('dump_notes').insert(ctx, {
		'title': 'A row that a dump leaves out'
	})!
	path := os.join_path(temp_dir(), '${name}-schema.sql')
	db.dump_schema(ctx, path, false)!
	contents := os.read_file(path)!
	assert contents.contains('dump_notes') && contents.contains('2026_01_01_000000_create_dump_notes'), contents
	assert !contents.contains('A row that a dump leaves out')

	mut loaded := []string{}
	mut loaded_ref := &loaded
	squashed := db.Migrator{
		migrations: [second]
		schema:     db.SchemaDump{
			path:     path
			contents: contents
		}
		loading:    fn [mut loaded_ref] (path string) {
			loaded_ref << path
		}
	}
	assert squashed.fresh(ctx)! == 1, 'the migration after the dump ran'
	assert loaded.len == 1
	assert schema.has_columns(ctx, 'dump_notes', 'id', 'title', 'body')!
	assert schema.has_unique(ctx, 'dump_notes', 'title')!
	assert db.table('dump_notes').count(ctx)! == 0
	statuses := squashed.status(ctx)!
	assert statuses.map(it.name) == ['2026_01_01_000000_create_dump_notes',
		'2026_01_02_000000_add_body_to_dump_notes']
	assert statuses.map(it.batch) == [1, 2]
	// A database that has run migrations doesn't load the dump again.
	assert squashed.migrate(ctx)! == 0
	assert loaded.len == 1

	// Without the migration data, the dump has the tables alone.
	db.dump_schema(ctx, path, true)!
	bare := os.read_file(path)!
	assert bare.contains('dump_notes') && !bare.contains('2026_01_01_000000_create_dump_notes')
	schema.drop_all_tables(ctx)!
}

fn test_a_dump_squashes_migrations_on_postgres() {
	url := fresh_database('LARAVEL_TEST_POSTGRES_URL') or { return }
	dump_round_trip(dump_connect(url)!, 'postgres')!
}

fn test_a_dump_squashes_migrations_on_mysql() {
	url := fresh_database('LARAVEL_TEST_MYSQL_URL') or { return }
	dump_round_trip(dump_connect(url)!, 'mysql')!
}

fn test_a_dump_squashes_migrations_on_mariadb() {
	url := fresh_database('LARAVEL_TEST_MARIADB_URL') or { return }
	dump_round_trip(dump_connect(url)!, 'mariadb')!
}

fn test_a_dump_squashes_migrations_on_sqlite() {
	file := os.join_path(temp_dir(), 'contents.sqlite')
	os.rm(file) or {}
	dump_round_trip(dump_connect('sqlite:' + file)!, 'sqlite')!
}

fn test_a_database_in_memory_cant_be_dumped_but_loads_a_dump() {
	ctx := dump_connect('sqlite::memory:')!
	db.dump_schema(ctx, os.join_path(temp_dir(), 'memory.sql'), false) or {
		assert err.msg().contains("can't open an in-memory database")
		squashed := db.Migrator{
			schema: db.SchemaDump{
				path:     'memory-schema.sql'
				contents: 'create table loaded (id integer primary key);\ncreate table migrations (id integer primary key autoincrement, migration varchar not null, batch integer not null);\ninsert into migrations (migration, batch) values (\'2026_01_01_000000_create_loaded\', 1);\n'
			}
		}
		assert squashed.migrate(ctx)! == 0
		assert schema.has_table(ctx, 'loaded')!
		assert squashed.status(ctx)!.map(it.name) == ['2026_01_01_000000_create_loaded']
		return
	}
	assert false, 'an in-memory database was dumped'
}
