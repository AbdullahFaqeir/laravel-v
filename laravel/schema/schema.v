module schema

import context
import laravel.db

fn run(ctx context.Context, statements []string) ! {
	for statement in statements {
		db.exec(ctx, statement)!
	}
}

// create creates a table. The function adds the table's columns, indexes
// and foreign keys to the blueprint.
pub fn create(ctx context.Context, table string, define fn (mut table Blueprint)) ! {
	mut b := &Blueprint{
		table: table
	}
	define(mut b)
	run(ctx, b.create_sql(db.dialect_of(ctx)!)!)!
}

// alter changes a table that exists: it adds each column you define, and
// rename_column and drop_column change the columns the table has.
pub fn alter(ctx context.Context, table string, define fn (mut table Blueprint)) ! {
	mut b := &Blueprint{
		table: table
	}
	define(mut b)
	run(ctx, b.alter_sql(db.dialect_of(ctx)!)!)!
}

// rename gives a table a new name. Its indexes and foreign keys keep
// their old names.
pub fn rename(ctx context.Context, from string, to string) ! {
	d := db.dialect_of(ctx)!
	db.exec(ctx, 'alter table ${db.quote(d, from)} rename to ${db.quote(d, to)}')!
}

// drop deletes a table and its rows. It fails when the table doesn't exist.
pub fn drop(ctx context.Context, table string) ! {
	db.exec(ctx, 'drop table ${db.quote(db.dialect_of(ctx)!, table)}')!
}

// drop_if_exists deletes a table, or does nothing when it doesn't exist.
pub fn drop_if_exists(ctx context.Context, table string) ! {
	db.exec(ctx, 'drop table if exists ${db.quote(db.dialect_of(ctx)!, table)}')!
}

// tables lists the tables in the database.
pub fn tables(ctx context.Context) ![]string {
	return match db.dialect_of(ctx)! {
		.sqlite {
			db.select[string](ctx, "select name from sqlite_master where type = 'table' and name not like 'sqlite_%' order by name")!
		}
		.postgres {
			db.select[string](ctx, "select table_name from information_schema.tables where table_schema = current_schema() and table_type = 'BASE TABLE' order by table_name")!
		}
		.mysql, .mariadb {
			db.select[string](ctx, "select table_name from information_schema.tables where table_schema = database() and table_type = 'BASE TABLE' order by table_name")!
		}
	}
}

// has_table reports whether a table exists.
pub fn has_table(ctx context.Context, table string) !bool {
	return table in tables(ctx)!
}

// columns lists a table's columns, in order.
pub fn columns(ctx context.Context, table string) ![]string {
	d := db.dialect_of(ctx)!
	return match d {
		.sqlite {
			found := db.rows(ctx, 'pragma table_info(${db.quote(d, table)})')!
			mut names := []string{}
			for row in found {
				names << (row.get('name') or { db.null }).string_or('')
			}
			names
		}
		.postgres {
			db.select[string](ctx, 'select column_name from information_schema.columns where table_schema = current_schema() and table_name = ? order by ordinal_position',
				table)!
		}
		.mysql, .mariadb {
			db.select[string](ctx, 'select column_name from information_schema.columns where table_schema = database() and table_name = ? order by ordinal_position',
				table)!
		}
	}
}

// has_column reports whether a table has a column.
pub fn has_column(ctx context.Context, table string, column string) !bool {
	return column in columns(ctx, table)!
}

// drop_all_tables deletes every table in the database, for migrate:fresh.
pub fn drop_all_tables(ctx context.Context) ! {
	d := db.dialect_of(ctx)!
	names := tables(ctx)!
	match d {
		.sqlite {
			db.exec(ctx, 'pragma foreign_keys = off')!
			for name in names {
				db.exec(ctx, 'drop table if exists ${db.quote(d, name)}')!
			}
			db.exec(ctx, 'pragma foreign_keys = on')!
		}
		.postgres {
			for name in names {
				db.exec(ctx, 'drop table if exists ${db.quote(d, name)} cascade')!
			}
		}
		.mysql, .mariadb {
			db.exec(ctx, 'set foreign_key_checks = 0')!
			for name in names {
				db.exec(ctx, 'drop table if exists ${db.quote(d, name)}')!
			}
			db.exec(ctx, 'set foreign_key_checks = 1')!
		}
	}
}
