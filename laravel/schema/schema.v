module schema

import context
import laravel.db

fn run(ctx context.Context, statements []string) ! {
	for statement in statements {
		db.exec(ctx, statement)!
	}
}

// blueprint collects a table's definition for the context's connection.
fn blueprint(ctx context.Context, table string, creating bool, define fn (mut table Blueprint)) !&Blueprint {
	mut b := &Blueprint{
		table:          table
		dialect:        db.dialect_of(ctx)!
		creating:       creating
		time_precision: db.time_precision(ctx)!
	}
	define(mut b)
	b.finish()!
	return b
}

// create makes a table:
//
//	schema.create(ctx, 'posts', fn (mut table schema.Blueprint) {
//		table.id()
//		table.string('title')
//		table.timestamps()
//	})!
pub fn create(given context.Context, table string, define fn (mut table Blueprint)) ! {
	// A read replica may lag behind the table changes, so this reads the
	// writer.
	ctx := db.writer(given)
	b := blueprint(ctx, table, true, define)!
	run(ctx, b.create_sql()!)!
}

// alter changes a table: it adds the columns and indexes the function
// defines, and runs the changes it asks for, in order. SQLite can't make
// some changes to a table, so Laravel rebuilds the table for those, and
// keeps its rows.
pub fn alter(given context.Context, table string, define fn (mut table Blueprint)) ! {
	// A read replica may lag behind the table changes, so this reads the
	// writer.
	ctx := db.writer(given)
	b := blueprint(ctx, table, false, define)!
	if b.dialect == .sqlite {
		return alter_sqlite(ctx, b)
	}
	mut statements := []string{}
	for command in b.commands {
		statements << b.alter_sql(command)!
	}
	run(ctx, statements)!
}

// to_sql returns the statements create or alter would run on a dialect,
// to see them, with time columns of time_precision digits. SQLite's alter
// may rebuild the table instead.
pub fn to_sql(dialect db.Dialect, table string, creating bool, time_precision int, define fn (mut table Blueprint)) ![]string {
	mut b := &Blueprint{
		table:          table
		dialect:        dialect
		creating:       creating
		time_precision: time_precision
	}
	define(mut b)
	b.finish()!
	if creating {
		return b.create_sql()
	}
	mut statements := []string{}
	for command in b.commands {
		statements << b.alter_sql(command)!
	}
	return statements
}

pub fn rename(given context.Context, from string, to string) ! {
	// A read replica may lag behind the table changes, so this reads the
	// writer.
	ctx := db.writer(given)
	d := db.dialect_of(ctx)!
	if d in [.mysql, .mariadb] {
		db.exec(ctx, 'rename table ${db.quote(d, from)} to ${db.quote(d, to)}')!
		return
	}
	db.exec(ctx, 'alter table ${db.quote(d, from)} rename to ${db.quote(d, to)}')!
}

pub fn drop(given context.Context, table string) ! {
	// A read replica may lag behind the table changes, so this reads the
	// writer.
	ctx := db.writer(given)
	db.exec(ctx, 'drop table ${db.quote(db.dialect_of(ctx)!, table)}')!
}

pub fn drop_if_exists(given context.Context, table string) ! {
	// A read replica may lag behind the table changes, so this reads the
	// writer.
	ctx := db.writer(given)
	db.exec(ctx, 'drop table if exists ${db.quote(db.dialect_of(ctx)!, table)}')!
}

fn exists(ctx context.Context, query string, args ...db.Value) !bool {
	return db.select_one[i64](ctx, query, ...args)! > 0
}

pub fn has_table(given context.Context, table string) !bool {
	// A read replica may lag behind the table changes, so this reads the
	// writer.
	ctx := db.writer(given)
	return match db.dialect_of(ctx)! {
		.postgres {
			exists(ctx, "select count(*) from information_schema.tables where table_schema = current_schema() and table_name = ? and table_type = 'BASE TABLE'",
				table)!
		}
		.mysql, .mariadb {
			exists(ctx, "select count(*) from information_schema.tables where table_schema = database() and table_name = ? and table_type = 'BASE TABLE'",
				table)!
		}
		.sqlite {
			exists(ctx, "select count(*) from sqlite_master where type = 'table' and name = ?",
				table)!
		}
	}
}

pub fn has_column(given context.Context, table string, column string) !bool {
	// A read replica may lag behind the table changes, so this reads the
	// writer.
	ctx := db.writer(given)
	return match db.dialect_of(ctx)! {
		.postgres {
			exists(ctx, 'select count(*) from information_schema.columns where table_schema = current_schema() and table_name = ? and column_name = ?',
				table, column)!
		}
		.mysql, .mariadb {
			exists(ctx, 'select count(*) from information_schema.columns where table_schema = database() and table_name = ? and column_name = ?',
				table, column)!
		}
		.sqlite {
			exists(ctx, 'select count(*) from pragma_table_xinfo(?) where name = ?', table,
				column)!
		}
	}
}

// has_columns reports whether a table has every column named.
pub fn has_columns(given context.Context, table string, names ...string) !bool {
	// A read replica may lag behind the table changes, so this reads the
	// writer.
	ctx := db.writer(given)
	existing := columns(ctx, table)!.map(it.name.to_lower())
	for name in names {
		if name.to_lower() !in existing {
			return false
		}
	}
	return true
}

pub fn has_view(given context.Context, view string) !bool {
	// A read replica may lag behind the table changes, so this reads the
	// writer.
	ctx := db.writer(given)
	found := views(ctx)!
	return found.any(it.name.to_lower() == view.to_lower())
}

// ensure_vector_extension makes vector columns available: it creates
// PostgreSQL's pgvector extension, which the server must have installed.
// MariaDB has vectors built in.
pub fn ensure_vector_extension(given context.Context) ! {
	// A read replica may lag behind the table changes, so this reads the
	// writer.
	ctx := db.writer(given)
	d := db.dialect_of(ctx)!
	match d {
		.postgres {
			db.exec(ctx, 'create extension if not exists vector')!
		}
		.mariadb {}
		else {
			return error("schema: vectors run on PostgreSQL with pgvector and on MariaDB 11.7 or later, not ${d}")
		}
	}
}

// drop_all_tables drops every table and view, whatever refers to what.
pub fn drop_all_tables(given context.Context) ! {
	// A read replica may lag behind the table changes, so this reads the
	// writer.
	ctx := db.writer(given)
	db.drop_all_tables(ctx)!
}

// without_foreign_key_constraints runs work in a transaction that doesn't
// check foreign keys while it runs.
pub fn without_foreign_key_constraints(given context.Context, work fn (ctx context.Context) !) ! {
	// A read replica may lag behind the table changes, so this reads the
	// writer.
	ctx := db.writer(given)
	db.without_foreign_keys(ctx, work)!
}
