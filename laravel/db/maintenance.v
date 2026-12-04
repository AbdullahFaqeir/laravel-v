module db

import context

// has_table reports whether a table exists in the context's database.
pub fn has_table(given context.Context, name string) !bool {
	// A read replica may lag behind the table changes, so this reads the
	// writer.
	ctx := writer(given)
	found := match dialect_of(ctx)! {
		.sqlite {
			rows(ctx, "select 1 from sqlite_master where type = 'table' and name = ?", name)!
		}
		.postgres {
			rows(ctx, "select 1 from information_schema.tables where table_schema = current_schema() and table_type = 'BASE TABLE' and table_name = ?",
				name)!
		}
		.mysql, .mariadb {
			rows(ctx, "select 1 from information_schema.tables where table_schema = database() and table_type = 'BASE TABLE' and table_name = ?",
				name)!
		}
	}
	return found.len > 0
}

// without_foreign_keys runs work in a transaction that doesn't check
// foreign keys while it runs, for loading rows in any order or changing
// tables that refer to each other. PostgreSQL checks them at the commit,
// and SQLite checks them before it, so the transaction fails if it leaves
// a row that refers to a missing one. MySQL and MariaDB don't check them
// again.
pub fn without_foreign_keys(ctx context.Context, work fn (ctx context.Context) !) ! {
	match dialect_of(ctx)! {
		.sqlite {
			return sqlite_without_foreign_keys(ctx, true, work)
		}
		.postgres {
			return transaction(ctx, fn [work] (tx context.Context) ! {
				exec(tx, 'set constraints all deferred')!
				work(tx)!
				exec(tx, 'set constraints all immediate')!
			})
		}
		.mysql, .mariadb {
			// The setting is per connection, so it changes on the
			// transaction's, and changes back before the pool has it again.
			return transaction(ctx, fn [work] (tx context.Context) ! {
				exec(tx, 'set foreign_key_checks = 0')!
				work(tx) or {
					exec(tx, 'set foreign_key_checks = 1') or {}
					return err
				}
				exec(tx, 'set foreign_key_checks = 1')!
			})
		}
	}
}

// sqlite_without_foreign_keys runs work in a transaction with SQLite's
// foreign key checks off, on one connection, since the setting is per
// connection and a transaction can't change it. With check, the
// transaction fails if it leaves a row that refers to a missing one. A
// transaction already under way runs work as a savepoint, with the checks
// as they are.
pub fn sqlite_without_foreign_keys(ctx context.Context, check bool, work fn (ctx context.Context) !) ! {
	d := from(ctx)!
	name := connection_name(ctx, d)
	if _ := tx_from(ctx, name) {
		return transaction(ctx, work)
	}
	mut pool := d.pool(name)!
	mut conn := pool.acquire()!
	conn.exec('pragma foreign_keys = off', []Value{}) or {
		pool.release(conn)
		return wrap(err, 'pragma foreign_keys = off')
	}
	// The checks go back on when the transaction ends, before the pool has
	// the connection again: it mustn't hand out one without them.
	mut tx := begin_on(ctx, name, mut pool, mut conn, ['pragma foreign_keys = on'])!
	return tx.complete(fn [work, check] (inner context.Context) ! {
		work(inner)!
		if check {
			check_foreign_keys(inner)!
		}
	})
}

struct ForeignKeyViolation {
	table  string
	parent string
}

fn check_foreign_keys(ctx context.Context) ! {
	violations := select[ForeignKeyViolation](ctx, 'select "table", parent from pragma_foreign_key_check')!
	if violations.len > 0 {
		return error('db: the change leaves rows in `${violations[0].table}` that refer to rows missing from `${violations[0].parent}`')
	}
}

struct SchemaObject {
	name string
	kind string
}

fn drop_statements(d Dialect, views []string, tables []string, suffix string) []string {
	mut statements := []string{}
	for view in views {
		statements << 'drop view if exists ${quote_part(d, view)}${suffix}'
	}
	for name in tables {
		statements << 'drop table if exists ${quote_part(d, name)}${suffix}'
	}
	return statements
}

// drop_all_tables drops every table and view in the database, whatever
// refers to what.
pub fn drop_all_tables(given context.Context) ! {
	// A read replica may lag behind the table changes, so this reads the
	// writer.
	ctx := writer(given)
	d := dialect_of(ctx)!
	match d {
		.postgres {
			views := select[string](ctx, 'select table_name from information_schema.views where table_schema = current_schema()')!
			tables := select[string](ctx, 'select tablename from pg_catalog.pg_tables where schemaname = current_schema()')!
			for statement in drop_statements(d, views, tables, ' cascade') {
				exec(ctx, statement)!
			}
		}
		.mysql, .mariadb {
			objects := select[SchemaObject](ctx, 'select table_name as name, table_type as kind from information_schema.tables where table_schema = database()')!
			if objects.len == 0 {
				return
			}
			views := objects.filter(it.kind.to_upper() == 'VIEW').map(it.name)
			tables := objects.filter(it.kind.to_upper() != 'VIEW').map(it.name)
			without_foreign_keys(ctx, fn [d, views, tables] (tx context.Context) ! {
				for statement in drop_statements(d, views, tables, '') {
					exec(tx, statement)!
				}
			})!
		}
		.sqlite {
			sqlite_without_foreign_keys(ctx, false, fn [d] (tx context.Context) ! {
				objects := select[SchemaObject](tx, "select name, type as kind from sqlite_master where type in ('table', 'view') and name not like 'sqlite\\_%' escape '\\' order by type = 'table'")!
				for object in objects {
					exec(tx, 'drop ${object.kind} if exists ${quote_part(d, object.name)}')!
				}
			})!
		}
	}
}

// The routines, domains, types and sequences that no table owns in the
// search path's schemas, without those of extensions, in the order they
// drop.
const postgres_objects = [
	['drop routine if exists',
		"select p.oid::regprocedure::text from pg_proc p join pg_namespace n on n.oid = p.pronamespace
		where n.nspname = any(current_schemas(false))
		and not exists (select 1 from pg_depend d where d.classid = 'pg_proc'::regclass and d.objid = p.oid and d.deptype = 'e')"],
	['drop domain if exists',
		"select format('%I.%I', n.nspname, t.typname) from pg_type t join pg_namespace n on n.oid = t.typnamespace
		where n.nspname = any(current_schemas(false)) and t.typtype = 'd'
		and not exists (select 1 from pg_depend d where d.classid = 'pg_type'::regclass and d.objid = t.oid and d.deptype = 'e')"],
	['drop type if exists',
		"select format('%I.%I', n.nspname, t.typname) from pg_type t join pg_namespace n on n.oid = t.typnamespace
		left join pg_class c on c.oid = t.typrelid
		where n.nspname = any(current_schemas(false)) and (t.typtype in ('e', 'r') or (t.typtype = 'c' and c.relkind = 'c'))
		and not exists (select 1 from pg_depend d where d.classid = 'pg_type'::regclass and d.objid = t.oid and d.deptype = 'e')"],
	['drop sequence if exists',
		"select format('%I.%I', n.nspname, c.relname) from pg_class c join pg_namespace n on n.oid = c.relnamespace
		where n.nspname = any(current_schemas(false)) and c.relkind = 'S'
		and not exists (select 1 from pg_depend d where d.classid = 'pg_class'::regclass and d.objid = c.oid and d.deptype in ('a', 'i', 'e'))"],
]

// drop_postgres_objects drops what migrations create on PostgreSQL beside
// tables: types (enums included), domains, functions, procedures, and the
// sequences no table owns. It leaves extensions and what they own.
fn drop_postgres_objects(ctx context.Context) ! {
	for objects in postgres_objects {
		names := select[string](ctx, objects[1])!
		if names.len > 0 {
			exec(ctx, '${objects[0]} ${names.join(', ')} cascade')!
		}
	}
}

// create_database creates the database a URL names on its server, by
// connecting to the server's own database with the URL's user, who needs
// permission to create databases. SQLite makes its file when it opens it,
// so this is for PostgreSQL, MySQL and MariaDB.
pub fn create_database(url string, drivers []Driver) ! {
	scheme := scheme_of(url)
	if !url.contains('://') {
		return error('db: Laravel creates PostgreSQL, MySQL, and MariaDB databases, not ${scheme} ones')
	}
	rest := url.all_after('://')
	authority := rest.all_before('/').all_before('?')
	query := if rest.contains('?') { '?' + rest.all_after('?') } else { '' }
	name := database_name(url)
	if name == '' {
		return error("db: the database URL doesn't name a database to create")
	}
	server := match scheme {
		'postgres', 'postgresql' { '${scheme}://${authority}/postgres${query}' }
		'mysql', 'mariadb' { '${scheme}://${authority}/${query}' }
		else { return error('db: Laravel creates PostgreSQL, MySQL, and MariaDB databases, not ${scheme} ones') }
	}
	matching := drivers.filter(scheme in it.schemes)
	if matching.len == 0 {
		return error('db: no driver handles ${scheme}:, so the database can\'t be created')
	}
	driver := matching[0]
	mut conn := driver.open(Options{
		url:    server
		scheme: scheme
	})!
	stmt := 'create database ${quote_part(driver.dialect(scheme), name)}'
	conn.exec(stmt, []Value{}) or {
		conn.close()
		if reachable(url, scheme, driver) {
			// Another process created it first.
			return
		}
		return wrap(err, stmt)
	}
	conn.close()
}

// with_database_name returns a server database's URL with another
// database's name in it.
pub fn with_database_name(url string, name string) string {
	if !url.contains('://') {
		return url
	}
	scheme := url.all_before('://')
	rest := url.all_after('://')
	authority := rest.all_before('/').all_before('?')
	query := if rest.contains('?') { '?' + rest.all_after('?') } else { '' }
	return '${scheme}://${authority}/${name}${query}'
}

// database_name returns the name of the database a URL names.
pub fn database_name(url string) string {
	if !url.contains('://') {
		return url.all_after(':')
	}
	rest := url.all_after('://')
	if !rest.contains('/') {
		return ''
	}
	return rest.all_after('/').all_before('?')
}

fn reachable(url string, scheme string, driver Driver) bool {
	mut conn := driver.open(Options{
		url:    url
		scheme: scheme
	}) or { return false }
	conn.exec('select 1', []Value{}) or {
		conn.close()
		return false
	}
	conn.close()
	return true
}
