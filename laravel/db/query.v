module db

import context
import laravel.pagination

enum CondKind {
	basic
	column
	null
	in_list
	between
	raw
	group
	like
}

struct Cond {
	kind           CondKind
	boolean        string = 'and'
	negate         bool
	column         string
	op             string
	second         string
	values         []Value
	expr           string
	children       []Cond
	case_sensitive bool
}

struct Join {
	kind  string
	table string
	conds []Cond
}

struct Order {
	column string
	desc   bool
	random bool
	expr   string
	args   []Value
}

// Query is a query on one table, built by chaining clauses. Each clause
// returns a new query and leaves the original unchanged, so you may store
// a query, pass it to a function, and run it more than once. Nothing
// reaches the database until you call a method that takes a context, such
// as get, count or update.
//
//	posts := db.table('posts').where_gt('votes', 100).order_by_desc('votes').limit(10).get[Post](r)!
pub struct Query {
mut:
	from        string
	columns     []string
	raw_columns []Raw
	is_distinct bool
	wheres      []Cond
	joins       []Join
	groups      []string
	havings     []Cond
	orders      []Order
	max_rows    int = -1
	skip        int
	lock        string
	on          string // a connection's name, or '' for the context's
	problem     string // the first mistake in a clause, reported when the query runs
}

// table begins a query for a table, which may have an alias: `orders as o`.
pub fn table(name string) Query {
	return Query{
		from: name
	}
}

// fork copies the query with arrays of its own, so that a clause added to
// one query never shows up in another built from the same start.
fn (q &Query) fork() Query {
	return Query{
		from:        q.from
		columns:     q.columns.clone()
		raw_columns: q.raw_columns.clone()
		is_distinct: q.is_distinct
		wheres:      q.wheres.clone()
		joins:       q.joins.clone()
		groups:      q.groups.clone()
		havings:     q.havings.clone()
		orders:      q.orders.clone()
		max_rows:    q.max_rows
		skip:        q.skip
		lock:        q.lock
		on:          q.on
		problem:     q.problem
	}
}

fn (q &Query) add(c Cond) Query {
	mut f := q.fork()
	f.wheres << c
	return f
}

// connection runs the query on a named connection.
pub fn (q Query) connection(name string) Query {
	mut f := q.fork()
	f.on = name
	return f
}

// select names the columns to read, each of which may have an alias:
// q.select('o.id', 'u.email', 'r.amount as refunded').
pub fn (q Query) select(columns ...string) Query {
	mut f := q.fork()
	f.columns << columns
	return f
}

// select_raw adds a column written in SQL: q.select_raw('count(*) as total').
pub fn (q Query) select_raw(expr string, args ...Value) Query {
	mut f := q.fork()
	f.raw_columns << Raw{
		expr: expr
		args: args.clone()
	}
	return f
}

// distinct drops rows that repeat.
pub fn (q Query) distinct() Query {
	mut f := q.fork()
	f.is_distinct = true
	return f
}

fn (q &Query) compare(boolean string, column string, op string, value Value) Query {
	mut f := q.fork()
	operator(op) or {
		if f.problem == '' {
			f.problem = err.msg()
		}
	}
	f.wheres << Cond{
		kind:    .basic
		boolean: boolean
		column:  column
		op:      op
		values:  [value]
	}
	return f
}

// where keeps rows whose column compares to a value with an operator:
// =, <>, !=, <, <=, >, >=, like, or not like. The value is always bound, so
// a string there is never read as SQL. Comparing with db.null writes
// `is null`.
pub fn (q Query) where(column string, op string, value Value) Query {
	return q.compare('and', column, op, value)
}

pub fn (q Query) or_where(column string, op string, value Value) Query {
	return q.compare('or', column, op, value)
}

pub fn (q Query) where_eq(column string, value Value) Query {
	return q.compare('and', column, '=', value)
}

pub fn (q Query) where_ne(column string, value Value) Query {
	return q.compare('and', column, '<>', value)
}

pub fn (q Query) where_lt(column string, value Value) Query {
	return q.compare('and', column, '<', value)
}

pub fn (q Query) where_le(column string, value Value) Query {
	return q.compare('and', column, '<=', value)
}

pub fn (q Query) where_gt(column string, value Value) Query {
	return q.compare('and', column, '>', value)
}

pub fn (q Query) where_ge(column string, value Value) Query {
	return q.compare('and', column, '>=', value)
}

pub fn (q Query) or_where_eq(column string, value Value) Query {
	return q.compare('or', column, '=', value)
}

pub fn (q Query) or_where_ne(column string, value Value) Query {
	return q.compare('or', column, '<>', value)
}

pub fn (q Query) or_where_lt(column string, value Value) Query {
	return q.compare('or', column, '<', value)
}

pub fn (q Query) or_where_le(column string, value Value) Query {
	return q.compare('or', column, '<=', value)
}

pub fn (q Query) or_where_gt(column string, value Value) Query {
	return q.compare('or', column, '>', value)
}

pub fn (q Query) or_where_ge(column string, value Value) Query {
	return q.compare('or', column, '>=', value)
}

fn (q &Query) column_cond(boolean string, first string, op string, second string) Query {
	mut f := q.fork()
	operator(op) or {
		if f.problem == '' {
			f.problem = err.msg()
		}
	}
	f.wheres << Cond{
		kind:    .column
		boolean: boolean
		column:  first
		op:      op
		second:  second
	}
	return f
}

// where_column compares two columns of the same row:
// q.where_column('updated_at', '>', 'created_at').
pub fn (q Query) where_column(first string, op string, second string) Query {
	return q.column_cond('and', first, op, second)
}

pub fn (q Query) or_where_column(first string, op string, second string) Query {
	return q.column_cond('or', first, op, second)
}

fn (q &Query) like_cond(boolean string, column string, pattern string, case_sensitive bool, negate bool) Query {
	return q.add(Cond{
		kind:           .like
		boolean:        boolean
		negate:         negate
		column:         column
		values:         [Value(pattern)]
		case_sensitive: case_sensitive
	})
}

// where_like matches a pattern (% for any text, _ for one character) the
// same way on every database; the last argument says whether case matters.
pub fn (q Query) where_like(column string, pattern string, case_sensitive bool) Query {
	return q.like_cond('and', column, pattern, case_sensitive, false)
}

pub fn (q Query) where_not_like(column string, pattern string, case_sensitive bool) Query {
	return q.like_cond('and', column, pattern, case_sensitive, true)
}

pub fn (q Query) or_where_like(column string, pattern string, case_sensitive bool) Query {
	return q.like_cond('or', column, pattern, case_sensitive, false)
}

pub fn (q Query) or_where_not_like(column string, pattern string, case_sensitive bool) Query {
	return q.like_cond('or', column, pattern, case_sensitive, true)
}

pub fn (q Query) where_null(column string) Query {
	return q.add(Cond{
		kind:   .null
		column: column
	})
}

pub fn (q Query) where_not_null(column string) Query {
	return q.add(Cond{
		kind:   .null
		column: column
		negate: true
	})
}

pub fn (q Query) or_where_null(column string) Query {
	return q.add(Cond{
		kind:    .null
		boolean: 'or'
		column:  column
	})
}

pub fn (q Query) or_where_not_null(column string) Query {
	return q.add(Cond{
		kind:    .null
		boolean: 'or'
		column:  column
		negate:  true
	})
}

fn to_values[T](items []T) []Value {
	mut values := []Value{cap: items.len}
	for item in items {
		values << Value(item)
	}
	return values
}

// where_in keeps rows whose column is in a list. An empty list matches no
// rows.
pub fn (q Query) where_in[T](column string, items []T) Query {
	return q.add(Cond{
		kind:   .in_list
		column: column
		values: to_values(items)
	})
}

// where_not_in keeps rows whose column isn't in a list. An empty list
// matches every row.
pub fn (q Query) where_not_in[T](column string, items []T) Query {
	return q.add(Cond{
		kind:   .in_list
		column: column
		negate: true
		values: to_values(items)
	})
}

pub fn (q Query) or_where_in[T](column string, items []T) Query {
	return q.add(Cond{
		kind:    .in_list
		boolean: 'or'
		column:  column
		values:  to_values(items)
	})
}

// where_between keeps rows whose column is in an inclusive range.
pub fn (q Query) where_between(column string, low Value, high Value) Query {
	return q.add(Cond{
		kind:   .between
		column: column
		values: [low, high]
	})
}

pub fn (q Query) where_not_between(column string, low Value, high Value) Query {
	return q.add(Cond{
		kind:   .between
		column: column
		negate: true
		values: [low, high]
	})
}

// where_raw writes a condition in SQL, for operators that have no method:
// q.where_raw('email ~* ?', pattern). Never put user input in expr.
pub fn (q Query) where_raw(expr string, args ...Value) Query {
	return q.add(Cond{
		kind:   .raw
		expr:   expr
		values: args.clone()
	})
}

pub fn (q Query) or_where_raw(expr string, args ...Value) Query {
	return q.add(Cond{
		kind:    .raw
		boolean: 'or'
		expr:    expr
		values:  args.clone()
	})
}

fn (q &Query) group_cond(boolean string, build fn (q Query) Query) Query {
	built := build(Query{
		from: q.from
	})
	mut f := q.fork()
	if built.problem != '' && f.problem == '' {
		f.problem = built.problem
	}
	f.wheres << Cond{
		kind:     .group
		boolean:  boolean
		children: built.wheres
	}
	return f
}

// where_group wraps the conditions a function adds in parentheses:
//
//	q.where_not_null('published_at').where_group(fn (q db.Query) db.Query {
//		return q.where_eq('featured', true).or_where_ge('votes', 50)
//	})
pub fn (q Query) where_group(build fn (q Query) Query) Query {
	return q.group_cond('and', build)
}

pub fn (q Query) or_where_group(build fn (q Query) Query) Query {
	return q.group_cond('or', build)
}

// when applies a function's clauses only when a condition is true, such as
// a filter the request may leave out.
pub fn (q Query) when(condition bool, apply fn (q Query) Query) Query {
	return if condition { apply(q) } else { q }
}

fn (q &Query) join_with(kind string, table_name string, conds []Cond) Query {
	mut f := q.fork()
	f.joins << Join{
		kind:  kind
		table: table_name
		conds: conds
	}
	return f
}

fn (q &Query) join_on(kind string, table_name string, first string, op string, second string) Query {
	mut f := q.join_with(kind, table_name, [
		Cond{
			kind:   .column
			column: first
			op:     op
			second: second
		},
	])
	operator(op) or {
		if f.problem == '' {
			f.problem = err.msg()
		}
	}
	return f
}

// join joins another table, which may have an alias, where two columns
// compare: q.join('users as u', 'u.id', '=', 'o.user_id').
pub fn (q Query) join(table_name string, first string, op string, second string) Query {
	return q.join_on('inner', table_name, first, op, second)
}

// left_join keeps the rows that have no match; read its columns into
// optional fields.
pub fn (q Query) left_join(table_name string, first string, op string, second string) Query {
	return q.join_on('left', table_name, first, op, second)
}

pub fn (q Query) right_join(table_name string, first string, op string, second string) Query {
	return q.join_on('right', table_name, first, op, second)
}

// cross_join pairs every row with every row of another table.
pub fn (q Query) cross_join(table_name string) Query {
	return q.join_with('cross', table_name, []Cond{})
}

// order_by sorts by a column, smallest first. Chain it to sort by more.
pub fn (q Query) order_by(column string) Query {
	mut f := q.fork()
	f.orders << Order{
		column: column
	}
	return f
}

pub fn (q Query) order_by_desc(column string) Query {
	mut f := q.fork()
	f.orders << Order{
		column: column
		desc:   true
	}
	return f
}

// latest sorts by a date column, newest first.
pub fn (q Query) latest(column string) Query {
	return q.order_by_desc(column)
}

// oldest sorts by a date column, oldest first.
pub fn (q Query) oldest(column string) Query {
	return q.order_by(column)
}

pub fn (q Query) in_random_order() Query {
	mut f := q.fork()
	f.orders << Order{
		random: true
	}
	return f
}

// reorder drops the orderings so far, for a query reused elsewhere.
pub fn (q Query) reorder() Query {
	mut f := q.fork()
	f.orders = []Order{}
	return f
}

pub fn (q Query) group_by(columns ...string) Query {
	mut f := q.fork()
	f.groups << columns
	return f
}

// having filters groups: q.group_by('user_id').having_raw('count(*) > ?', 5).
pub fn (q Query) having_raw(expr string, args ...Value) Query {
	mut f := q.fork()
	f.havings << Cond{
		kind:   .raw
		expr:   expr
		values: args.clone()
	}
	return f
}

// limit keeps at most n rows.
pub fn (q Query) limit(n int) Query {
	mut f := q.fork()
	f.max_rows = if n < 0 { 0 } else { n }
	return f
}

// offset skips the first n rows.
pub fn (q Query) offset(n int) Query {
	mut f := q.fork()
	f.skip = if n < 0 { 0 } else { n }
	return f
}

// lock_for_update locks the rows the query reads until the transaction
// ends, so no one else changes them. SQLite locks the whole database
// instead.
pub fn (q Query) lock_for_update() Query {
	mut f := q.fork()
	f.lock = 'update'
	return f
}

// shared_lock lets others read the rows but not change them.
pub fn (q Query) shared_lock() Query {
	mut f := q.fork()
	f.lock = 'share'
	return f
}

// to_sql returns the select statement and its values for a dialect, to
// see what a query will run.
pub fn (q Query) to_sql(dialect Dialect) !(string, []Value) {
	stmt, args := q.select_sql(dialect)!
	return prepare(dialect, stmt, args)!
}

fn (q &Query) scoped(ctx context.Context) context.Context {
	return if q.on != '' { connection(ctx, q.on) } else { ctx }
}

fn (q &Query) fetch(ctx context.Context) ![]Row {
	scoped := q.scoped(ctx)
	stmt, args := q.select_sql(dialect_of(scoped)!)!
	return run_query(scoped, stmt, args)
}

// get runs the query and returns every row as a T.
pub fn (q Query) get[T](ctx context.Context) ![]T {
	found := q.fetch(ctx)!
	strict := q.columns.len == 0 && q.raw_columns.len == 0 && q.joins.len == 0
	mut out := []T{cap: found.len}
	for row in found {
		out << read[T](row, strict)!
	}
	return out
}

// first returns the first row. No row is a NotFoundError, which answers
// with a 404.
pub fn (q Query) first[T](ctx context.Context) !T {
	items := q.limit(1).get[T](ctx)!
	if items.len == 0 {
		return NotFoundError{
			table: q.from
		}
	}
	return items[0]
}

// find returns the row whose id column equals id.
pub fn (q Query) find[T](ctx context.Context, id Value) !T {
	items := q.where_eq('id', id).limit(1).get[T](ctx)!
	if items.len == 0 {
		return NotFoundError{
			table: q.from
			key:   to_string('id', normalize(id)) or { '' }
		}
	}
	return items[0]
}

// sole returns the only matching row. No row is a NotFoundError, and
// several are a MultipleRowsError.
pub fn (q Query) sole[T](ctx context.Context) !T {
	items := q.limit(2).get[T](ctx)!
	if items.len == 0 {
		return NotFoundError{
			table: q.from
		}
	}
	if items.len > 1 {
		return MultipleRowsError{
			table: q.from
			count: items.len
		}
	}
	return items[0]
}

// value returns one column of the first row. No row is a NotFoundError.
// For a column that may be NULL, read a db.Value.
pub fn (q Query) value[T](ctx context.Context, column string) !T {
	mut f := q.fork()
	f.columns = [column]
	f.raw_columns = []Raw{}
	found := f.limit(1).fetch(ctx)!
	if found.len == 0 {
		return NotFoundError{
			table: q.from
		}
	}
	return read[T](found[0], false)!
}

// pluck returns one column of every row.
pub fn (q Query) pluck[T](ctx context.Context, column string) ![]T {
	mut f := q.fork()
	f.columns = [column]
	f.raw_columns = []Raw{}
	found := f.fetch(ctx)!
	mut out := []T{cap: found.len}
	for row in found {
		out << read[T](row, false)!
	}
	return out
}

// exists reports whether any row matches.
pub fn (q Query) exists(ctx context.Context) !bool {
	mut f := q.fork()
	f.columns = []string{}
	f.raw_columns = [Raw{
		expr: '1'
	}]
	f.orders = []Order{}
	return f.limit(1).fetch(ctx)!.len > 0
}

// paginate returns one page of rows with the total number of rows, which
// takes a second query to count. Always order the query, so each row
// lands on the same page from one request to the next.
//
//	users := db.table('users').order_by('email').paginate[User](r, r.page(15))!
//	return web.json(users)
pub fn (q Query) paginate[T](ctx context.Context, page pagination.Page) !pagination.Paginator[T] {
	total := q.count(ctx)!
	number := if page.number < 1 { 1 } else { page.number }
	items := q.limit(page.size).offset((number - 1) * page.size).get[T](ctx)!
	return pagination.new[T](items, total, page)
}

// simple_paginate returns one page of rows without counting them all, for
// "Previous" and "Next" links on a large table.
pub fn (q Query) simple_paginate[T](ctx context.Context, page pagination.Page) !pagination.SimplePaginator[T] {
	number := if page.number < 1 { 1 } else { page.number }
	items := q.limit(page.size + 1).offset((number - 1) * page.size).get[T](ctx)!
	return pagination.simple[T](items, page)
}

// aggregate runs one aggregate function over the matching rows. A query
// with groups, distinct or a limit is counted as a subquery, so the
// aggregate covers the rows the query would return.
fn (q &Query) aggregate(ctx context.Context, function string, column string) !Value {
	scoped := q.scoped(ctx)
	dialect := dialect_of(scoped)!
	target := if column == '*' { '*' } else { quote(dialect, column) }
	mut stmt := ''
	mut args := []Value{}
	if q.groups.len > 0 || q.is_distinct || q.max_rows >= 0 || q.skip > 0 {
		inner, inner_args := q.select_sql(dialect)!
		stmt = 'select ${function}(${target}) as aggregate from (${inner}) as laravel_aggregate'
		args = inner_args.clone()
	} else {
		if q.problem != '' {
			return error(q.problem)
		}
		stmt = 'select ${function}(${target}) as aggregate from ${quote(dialect, q.from)}' +
			q.tail_sql(dialect, mut args, false)!
	}
	found := run_query(scoped, stmt, args)!
	if found.len == 0 || found[0].values.len == 0 {
		return Value(Null{})
	}
	return found[0].values[0]
}

// count returns how many rows match.
pub fn (q Query) count(ctx context.Context) !i64 {
	return q.aggregate(ctx, 'count', '*')!.i64_or(0)
}

// sum adds up a column. It is 0 when no row matches.
pub fn (q Query) sum(ctx context.Context, column string) !f64 {
	return q.aggregate(ctx, 'sum', column)!.f64_or(0)
}

// avg, min and max return a db.Value, which is NULL when no row matches:
// q.max(r, 'votes')!.i64_or(0).
pub fn (q Query) avg(ctx context.Context, column string) !Value {
	return q.aggregate(ctx, 'avg', column)
}

pub fn (q Query) min(ctx context.Context, column string) !Value {
	return q.aggregate(ctx, 'min', column)
}

pub fn (q Query) max(ctx context.Context, column string) !Value {
	return q.aggregate(ctx, 'max', column)
}

// insert adds a row. The query builder doesn't set created_at and
// updated_at; include them yourself, or create a model instead.
//
//	db.table('users').insert(r, {'name': 'Taylor', 'votes': 0})!
pub fn (q Query) insert(ctx context.Context, values Values) ! {
	scoped := q.scoped(ctx)
	stmt, args := insert_sql(dialect_of(scoped)!, q.from, [map[string]Value(values)], false)!
	run_exec(scoped, stmt, args)!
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
	scoped := q.scoped(ctx)
	stmt, args := insert_sql(dialect_of(scoped)!, q.from, plain_rows(rows), false)!
	run_exec(scoped, stmt, args)!
}

fn plain_rows(rows []Values) []map[string]Value {
	mut out := []map[string]Value{cap: rows.len}
	for row in rows {
		out << map[string]Value(row)
	}
	return out
}

// insert_or_ignore adds rows, skipping any that would break a unique
// index. It returns how many it inserted.
pub fn (q Query) insert_or_ignore(ctx context.Context, rows []Values) !i64 {
	scoped := q.scoped(ctx)
	stmt, args := insert_sql(dialect_of(scoped)!, q.from, plain_rows(rows), true)!
	return run_exec(scoped, stmt, args)!.rows_affected
}

// insert_get_id adds one row and returns its generated id.
pub fn (q Query) insert_get_id(ctx context.Context, values Values) !i64 {
	scoped := q.scoped(ctx)
	dialect := dialect_of(scoped)!
	stmt, args := insert_sql(dialect, q.from, [map[string]Value(values)], false)!
	if dialect == .postgres {
		found := run_query(scoped, stmt + ' returning ' + quote(dialect, 'id'), args)!
		if found.len == 0 || found[0].values.len == 0 {
			return error('db: the insert returned no id')
		}
		return found[0].values[0].i64_or(0)
	}
	return run_exec(scoped, stmt, args)!.last_insert_id
}

// update changes the rows that match and returns how many it matched. A
// value may be db.raw: {'votes': db.raw('votes + ?', 1)}.
pub fn (q Query) update(ctx context.Context, values Values) !i64 {
	scoped := q.scoped(ctx)
	stmt, args := q.update_sql(dialect_of(scoped)!, values)!
	return run_exec(scoped, stmt, args)!.rows_affected
}

// increment adds an amount to a numeric column.
pub fn (q Query) increment(ctx context.Context, column string, amount Value) !i64 {
	scoped := q.scoped(ctx)
	dialect := dialect_of(scoped)!
	return q.update(ctx, {
		column: raw('${quote(dialect, column)} + ?', amount)
	})
}

pub fn (q Query) decrement(ctx context.Context, column string, amount Value) !i64 {
	scoped := q.scoped(ctx)
	dialect := dialect_of(scoped)!
	return q.update(ctx, {
		column: raw('${quote(dialect, column)} - ?', amount)
	})
}

// update_or_insert updates the row that has these attributes, or inserts
// one with the attributes and the values. Two requests at once may both
// insert; a unique index on the attributes prevents that.
pub fn (q Query) update_or_insert(ctx context.Context, attributes Values, values Values) ! {
	mut matching := q.fork()
	for column, value in attributes {
		matching = matching.where_eq(column, value)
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
	name := quote(dialect, q.from)
	match dialect {
		.sqlite {
			run_exec(scoped, 'delete from ${name}', []Value{})!
			// sqlite_sequence exists only once a table has used autoincrement
			run_exec(scoped, 'delete from sqlite_sequence where name = ?', [Value(q.from)]) or {}
		}
		.postgres {
			run_exec(scoped, 'truncate table ${name} restart identity', []Value{})!
		}
		.mysql, .mariadb {
			run_exec(scoped, 'truncate table ${name}', []Value{})!
		}
	}
}
