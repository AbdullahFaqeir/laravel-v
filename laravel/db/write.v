module db

import context

fn plain_rows(rows []Values) []map[string]Value {
	mut out := []map[string]Value{cap: rows.len}
	for row in rows {
		out << map[string]Value(row)
	}
	return out
}

fn (q &Query) insert_rows(ctx context.Context, verb string, suffix string, rows []Values) !i64 {
	if rows.len == 0 {
		return 0
	}
	scoped := q.scoped(ctx)
	stmt, args := q.insert_sql(dialect_of(scoped)!, verb, plain_rows(rows))!
	return run_exec(scoped, stmt + suffix, args)!.rows_affected
}

// insert adds a row. The query builder doesn't set created_at and
// updated_at; include them yourself, or create a model instead.
//
//	db.table('users').insert(r, {'name': 'Taylor', 'votes': 0})!
//
// A value may be db.raw, as in {'created_at': db.raw('now()')}, or a
// subquery.
pub fn (q Query) insert(ctx context.Context, values Values) ! {
	q.insert_rows(ctx, 'insert into', '', [values])!
}

// insert_many adds several rows in one statement. Every row must set the
// same columns. Each value is a bound parameter, so split a very large
// import into chunks of about a thousand rows.
//
//	db.table('users').insert_many(r, [{'name': 'Taylor', 'votes': 0}, {'name': 'Jess', 'votes': 5}])!
//
// To build the rows in a loop, wrap each one in db.row:
// `rows << db.row({'email': email, 'subscribed': true})`.
pub fn (q Query) insert_many(ctx context.Context, rows []Values) ! {
	q.insert_rows(ctx, 'insert into', '', rows)!
}

// insert_or_ignore adds rows, skipping any that would break a unique
// index. It returns how many it inserted.
pub fn (q Query) insert_or_ignore(ctx context.Context, rows []Values) !i64 {
	return match dialect_of(q.scoped(ctx))! {
		.mysql, .mariadb { q.insert_rows(ctx, 'insert ignore into', '', rows)! }
		.sqlite { q.insert_rows(ctx, 'insert or ignore into', '', rows)! }
		.postgres { q.insert_rows(ctx, 'insert into', ' on conflict do nothing', rows)! }
	}
}

// insert_get_id adds one row and returns its generated id.
pub fn (q Query) insert_get_id(ctx context.Context, values Values) !i64 {
	scoped := q.scoped(ctx)
	dialect := dialect_of(scoped)!
	stmt, args := q.insert_sql(dialect, 'insert into', [map[string]Value(values)])!
	if dialect == .postgres {
		found := run_query(scoped, stmt + ' returning ' + quote(dialect, 'id'), args)!
		if found.len == 0 {
			return NotFoundError{
				table: q.from
			}
		}
		return read[i64](found[0], Source{})
	}
	return run_exec(scoped, stmt, args)!.last_insert_id
}

// insert_using adds the rows another query reads, without bringing them
// to the application. Name the columns the query's columns fill, in
// order:
//
//	archived := db.table('posts').select('id', 'title').where_lt('created_at', cutoff)
//	db.table('old_posts').insert_using(r, ['id', 'title'], archived)!
//
// It returns how many rows it inserted.
pub fn (q Query) insert_using(ctx context.Context, columns []string, query Query) !i64 {
	scoped := q.scoped(ctx)
	dialect := dialect_of(scoped)!
	q.writable()!
	stmt, args := query.select_sql(dialect)!
	mut into := q.into(dialect)
	if columns.len > 0 {
		into += ' (${quote_all(dialect, columns)})'
	}
	return run_exec(scoped, 'insert into ${into} ${stmt}', args)!.rows_affected
}

// UpsertSet is one column an upsert changes in a row that already exists.
struct UpsertSet {
	column string
	value  Value
}

// upsert inserts rows, and updates the ones that already exist: those
// with the same values in the unique columns, which need a unique index
// or a primary key. The last argument names the columns to update in an
// existing row; with none, every column that isn't unique is updated.
//
//	db.table('flights').upsert(r, [
//		{'departure': 'Oakland', 'destination': 'San Diego', 'price': 99},
//		{'departure': 'Chicago', 'destination': 'New York', 'price': 150},
//	], ['departure', 'destination'], ['price'])!
//
// MySQL and MariaDB use the table's own unique indexes, whichever columns
// are named. It returns the number of rows the database reports as
// affected, which MySQL counts twice for an updated row.
pub fn (q Query) upsert(ctx context.Context, rows []Values, unique_by []string, update ?[]string) !i64 {
	if rows.len == 0 {
		return 0
	}
	mut columns := []string{}
	if named := update {
		columns = named.clone()
	} else {
		mut first := resolve_values(rows[0]).keys()
		first.sort()
		columns = first.filter(it !in unique_by)
	}
	sets := columns.map(UpsertSet{
		column: it
		value:  excluded(it)
	})
	return q.upsert_rows(ctx, rows, unique_by, sets)
}

// upsert_set inserts rows, and gives the ones that already exist the
// values of set, which may be computed from the row's own columns and
// from the values the insert carried: db.excluded names one of those.
//
//	db.table('page_views').upsert_set(r, [{'path': path, 'views': 1}], ['path'], {
//		'views': db.raw('page_views.views + ?', db.excluded('views'))
//	})!
pub fn (q Query) upsert_set(ctx context.Context, rows []Values, unique_by []string, given Values) !i64 {
	set := resolve_values(given)
	mut columns := set.keys()
	columns.sort()
	mut sets := []UpsertSet{cap: columns.len}
	for column in columns {
		sets << UpsertSet{
			column: column
			value:  set[column] or { Value(Null{}) }
		}
	}
	return q.upsert_rows(ctx, rows, unique_by, sets)
}

const mysql_upsert_alias = 'laravel_upsert'

fn (q &Query) upsert_rows(ctx context.Context, rows []Values, unique_by []string, update []UpsertSet) !i64 {
	if rows.len == 0 {
		return 0
	}
	scoped := q.scoped(ctx)
	dialect := dialect_of(scoped)!
	mut stmt, mut args := q.insert_sql(dialect, 'insert into', plain_rows(rows))!
	mut sets := []string{cap: update.len}
	for set in update {
		value := resolve_excluded(dialect, operand(dialect, set.value)!)!
		sets << '${quote(dialect, set.column)} = ${value.sql}'
		args << value.args
	}
	if update.len == 0 && dialect in [.mysql, .mariadb] {
		// MySQL has no way to do nothing, so a column is set to itself.
		mut first := rows[0].keys()
		first.sort()
		noop := quote(dialect, first[0])
		stmt += ' on duplicate key update ${noop} = ${noop}'
	} else if update.len == 0 {
		stmt += ' on conflict (${quote_all(dialect, unique_by)}) do nothing'
	} else if dialect == .mysql {
		stmt += ' as ${quote(dialect, mysql_upsert_alias)} on duplicate key update ' + sets.join(', ')
	} else if dialect == .mariadb {
		stmt += ' on duplicate key update ' + sets.join(', ')
	} else {
		stmt += ' on conflict (${quote_all(dialect, unique_by)}) do update set ' + sets.join(', ')
	}
	return run_exec(scoped, stmt, args)!.rows_affected
}

// resolve_excluded writes the incoming columns an upsert's value names,
// as each database names them.
fn resolve_excluded(dialect Dialect, expr Expr) !Expr {
	text, flat := expand(expr.sql, expr.args)!
	if !flat.any(it is Excluded) {
		return Expr{
			sql:  text
			args: flat
		}
	}
	mut args := []Value{cap: flat.len}
	for arg in flat {
		if arg is Excluded {
			args << Value(Raw{
				expr: match dialect {
					.mysql { quote(dialect, mysql_upsert_alias + '.' + arg.column) }
					.mariadb { 'values(${quote(dialect, arg.column)})' }
					else { quote(dialect, 'excluded.' + arg.column) }
				}
			})
		} else {
			args << arg
		}
	}
	stmt, bound := expand(text, args)!
	return Expr{
		sql:  stmt
		args: bound
	}
}

// update changes the rows that match and returns how many it matched. A
// value may be db.raw: {'votes': db.raw('votes + ?', 1)}. A column may
// reach into a JSON document, to change one value of it:
// {'options->theme': 'dark'}.
pub fn (q Query) update(ctx context.Context, given Values) !i64 {
	values := resolve_values(given)
	if values.len == 0 {
		return 0
	}
	scoped := q.scoped(ctx)
	stmt, args := q.update_sql(dialect_of(scoped)!, values)!
	return run_exec(scoped, stmt, args)!.rows_affected
}

// increment adds an amount to a numeric column.
pub fn (q Query) increment(ctx context.Context, column string, amount Value) !i64 {
	dialect := dialect_of(q.scoped(ctx))!
	return q.update(ctx, {
		column: raw('${quote(dialect, column)} + ?', amount)
	})
}

// decrement subtracts an amount from a numeric column.
pub fn (q Query) decrement(ctx context.Context, column string, amount Value) !i64 {
	dialect := dialect_of(q.scoped(ctx))!
	return q.update(ctx, {
		column: raw('${quote(dialect, column)} - ?', amount)
	})
}

// update_or_insert updates the row that has these attributes, or inserts
// one with the attributes and the values. Two requests at once may both
// insert; a unique index on the attributes prevents that.
pub fn (q Query) update_or_insert(ctx context.Context, attributes Values, given Values) ! {
	values := resolve_values(given)
	mut matching := q.grouped()
	mut columns := attributes.keys()
	columns.sort()
	for column in columns {
		matching = matching.where(column, '=', attributes[column] or { Value(Null{}) })
	}
	if matching.exists(ctx)! {
		if values.len > 0 {
			matching.update(ctx, values)!
		}
		return
	}
	mut merged := attributes.clone()
	for column, value in values {
		merged[column] = value
	}
	q.insert(ctx, merged)!
}

// delete removes the rows that match and returns how many.
pub fn (q Query) delete(ctx context.Context) !i64 {
	scoped := q.scoped(ctx)
	stmt, args := q.delete_sql(dialect_of(scoped)!)!
	return run_exec(scoped, stmt, args)!.rows_affected
}

// truncate removes every row and resets the table's auto-increment counter.
pub fn (q Query) truncate(ctx context.Context) ! {
	scoped := q.scoped(ctx)
	dialect := dialect_of(scoped)!
	q.writable()!
	name := q.table_name()
	match dialect {
		.sqlite {
			run_exec(scoped, 'delete from ${quote(dialect, name)}', []Value{})!
			// sqlite_sequence exists only once a table has used autoincrement
			run_exec(scoped, 'delete from sqlite_sequence where name = ?', [Value(name)]) or {}
		}
		.postgres {
			run_exec(scoped, 'truncate table ${quote(dialect, name)} restart identity',
				[]Value{})!
		}
		.mysql, .mariadb {
			run_exec(scoped, 'truncate table ${quote(dialect, name)}', []Value{})!
		}
	}
}

// insert_returning adds a row and returns it as the database stored it,
// with the values it generated: an id, defaults and the like. It returns
// the columns the query selects, or every column.
//
//	user := db.table('users').insert_returning[User](r, {'email': email})!
//
// PostgreSQL, SQLite and MariaDB have a returning clause; MySQL has none.
pub fn (q Query) insert_returning[T](ctx context.Context, values Values) !T {
	items := q.insert_many_returning[T](ctx, [values])!
	if items.len == 0 {
		return NotFoundError{
			table: q.from
		}
	}
	return items[0]
}

// insert_many_returning adds several rows in one statement and returns
// them as the database stored them.
pub fn (q Query) insert_many_returning[T](ctx context.Context, rows []Values) ![]T {
	if rows.len == 0 {
		return error('db: insert_many_returning needs at least one row')
	}
	scoped := q.scoped(ctx)
	dialect := dialect_of(scoped)!
	stmt, args := q.insert_sql(dialect, 'insert into', plain_rows(rows))!
	return read_all[T](q.returning(scoped, dialect, 'insert', stmt, args)!, q.origin())
}

// insert_returning_row adds a row and returns it as the database stored
// it, without mapping it to a type, for code that fills a struct of its
// own from it.
pub fn (q Query) insert_returning_row(ctx context.Context, values Values) !Row {
	scoped := q.scoped(ctx)
	dialect := dialect_of(scoped)!
	stmt, args := q.insert_sql(dialect, 'insert into', plain_rows([values]))!
	found := q.returning(scoped, dialect, 'insert', stmt, args)!
	if found.len == 0 {
		return NotFoundError{
			table: q.from
		}
	}
	return found[0]
}

// update_returning_rows changes the rows that match and returns them as
// they are after the update, without mapping them to a type.
pub fn (q Query) update_returning_rows(ctx context.Context, given Values) ![]Row {
	values := resolve_values(given)
	if values.len == 0 {
		return error('db: update_returning_rows needs at least one column to update')
	}
	scoped := q.scoped(ctx)
	dialect := dialect_of(scoped)!
	stmt, args := q.update_sql(dialect, values)!
	return q.returning(scoped, dialect, 'update', stmt, args)
}

// update_returning changes the rows that match and returns them as they
// are after the update. PostgreSQL and SQLite have a returning clause for
// updates; MySQL and MariaDB have none.
pub fn (q Query) update_returning[T](ctx context.Context, given Values) ![]T {
	values := resolve_values(given)
	if values.len == 0 {
		return error('db: update_returning needs at least one column to update')
	}
	scoped := q.scoped(ctx)
	dialect := dialect_of(scoped)!
	stmt, args := q.update_sql(dialect, values)!
	return read_all[T](q.returning(scoped, dialect, 'update', stmt, args)!, q.origin())
}

// delete_returning removes the rows that match and returns them as they
// were. PostgreSQL, SQLite and MariaDB have a returning clause for
// deletes; MySQL has none.
pub fn (q Query) delete_returning[T](ctx context.Context) ![]T {
	scoped := q.scoped(ctx)
	dialect := dialect_of(scoped)!
	stmt, args := q.delete_sql(dialect)!
	return read_all[T](q.returning(scoped, dialect, 'delete', stmt, args)!, q.origin())
}

fn product_name(dialect Dialect) string {
	return match dialect {
		.postgres { 'PostgreSQL' }
		.mysql { 'MySQL' }
		.mariadb { 'MariaDB' }
		.sqlite { 'SQLite' }
	}
}

// returning runs a write that returns the rows it wrote.
fn (q &Query) returning(ctx context.Context, dialect Dialect, verb string, statement string, bound []Value) ![]Row {
	if dialect == .mysql || (dialect == .mariadb && verb == 'update') {
		return error('db: ${product_name(dialect)} has no returning clause for ${verb} statements: run the ${verb}, then read the rows')
	}
	mut args := bound.clone()
	columns := q.picks_sql(dialect, mut args)!
	clause := if columns.len > 0 { ' returning ' + columns.join(', ') } else { ' returning *' }
	return run_query(ctx, statement + clause, args)
}
