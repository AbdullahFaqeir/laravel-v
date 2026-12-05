module db

import context
import time
import laravel.meta
import laravel.pagination

// cursor_paginate returns one page of rows read after a cursor, which
// marks the last row of the page before: the database goes straight to
// the page, however deep it is, and a row inserted meanwhile can't shift
// rows from one page onto the next.
//
//	posts := db.table('posts').latest('created_at').latest('id').cursor_paginate[Post](r, r.page(15))!
//	return web.json(posts)
//
// Order by columns that together name one row, such as a time and then
// the id, and that can't be NULL. A query without an order pages by id.
// A cursor that doesn't fit the query, as one from another list or one
// written by hand, reads the first page.
pub fn (q Query) cursor_paginate[T](ctx context.Context, page pagination.Page) !pagination.CursorPaginator[T] {
	mut cursor := page.cursor
	orders := q.cursor_orders(ctx)!
	if !cursor_fits[T](q, cursor, orders) {
		cursor = pagination.Cursor{}
	}
	rows, previous, next := q.cursor_rows(ctx, orders, mut cursor, page.size)!
	return pagination.new_cursor[T](read_all[T](rows, q.origin())!, pagination.Page{
		...page
		cursor: cursor
	}, previous, next)
}

// cursor_paginate_with is cursor_paginate, with a function that builds
// the values from the page's rows.
pub fn (q Query) cursor_paginate_with[T](ctx context.Context, page pagination.Page, read fn (context.Context, RowSet) ![]T) !pagination.CursorPaginator[T] {
	mut cursor := page.cursor
	orders := q.cursor_orders(ctx)!
	if !cursor_fits[T](q, cursor, orders) {
		cursor = pagination.Cursor{}
	}
	rows, previous, next := q.cursor_rows(ctx, orders, mut cursor, page.size)!
	return pagination.new_cursor[T](read(ctx, RowSet{
		rows: rows
	})!, pagination.Page{
		...page
		cursor: cursor
	}, previous, next)
}

// cursor_orders returns the columns a cursor page is ordered by: the
// query's own order, or its id.
pub fn (q Query) cursor_orders(ctx context.Context) ![]Order {
	orders := if q.orders.len > 0 {
		q.orders.clone()
	} else {
		[Order{
			column: q.qualify('id')
		}]
	}
	for o in orders {
		if o.column == '' {
			expr := o.build(dialect_of(q.scoped(ctx))!) or { Expr{} }
			return error('db: cursor_paginate orders by columns only, but the query orders by ${expr.sql}')
		}
	}
	return orders
}

// cursor_rows reads one page of rows after a cursor, with the cursors of
// the pages before and after it. A cursor the database can't compare
// with the ordered columns is set to the zero cursor, and the first page
// is read. A caller that builds its own values from rows, as models do,
// reads pages with it.
pub fn (q Query) cursor_rows(ctx context.Context, orders []Order, mut cursor pagination.Cursor, page_size int) !([]Row, pagination.Cursor, pagination.Cursor) {
	size := if page_size < 1 { 1 } else { page_size }
	mut rows, mut keys := q.cursor_fetch(ctx, orders, cursor, size) or {
		if failure_of(err) != .invalid_value || cursor.is_zero() {
			return err
		}
		cursor = pagination.Cursor{}
		q.cursor_fetch(ctx, orders, cursor, size)!
	}
	backwards := !cursor.is_zero() && cursor.before
	has_more := rows.len > size
	if has_more {
		rows = rows[..size].clone()
		keys = keys[..size].clone()
	}
	if backwards {
		rows.reverse_in_place()
		keys.reverse_in_place()
	}
	mut values := []map[string]pagination.CursorValue{cap: keys.len}
	for row in keys {
		values << cursor_values(row, orders)!
	}
	mut previous := pagination.Cursor{}
	mut next := pagination.Cursor{}
	if rows.len > 0 {
		if !cursor.is_zero() && (!backwards || has_more) {
			previous = pagination.Cursor{
				values: values[0]
				before: true
			}
		}
		if backwards || has_more {
			next = pagination.Cursor{
				values: values[values.len - 1]
			}
		}
	}
	return rows, previous, next
}

// cursor_fetch runs a cursor page's query, and returns its rows and the
// values of the ordered columns in each.
fn (q &Query) cursor_fetch(ctx context.Context, orders []Order, cursor pagination.Cursor, size int) !([]Row, [][]Value) {
	mut page := q.cursor_page(orders, cursor, !cursor.is_zero() && cursor.before, size)
	page.keys = orders.map(it.column)
	scoped := q.scoped(ctx)
	mut found := []Row{}
	// A cursor that PostgreSQL can't read fails the statement, which
	// would end a transaction the request is in, so the page is read in
	// a savepoint there.
	if cursor.is_zero() || dialect_of(scoped)! != .postgres || !unguarded_transaction(scoped) {
		found = page.fetch(scoped)!
	} else {
		mut holder := &RowsHolder{}
		transaction(scoped, fn [page, mut holder] (tx context.Context) ! {
			holder.rows = page.fetch(tx)!
		})!
		found = holder.rows.clone()
	}
	mut out := []Row{cap: found.len}
	mut keys := [][]Value{cap: found.len}
	for row in found {
		at := row.columns.len - orders.len
		out << Row{
			columns: row.columns[..at]
			values:  row.values[..at]
			ctx:     row.ctx
		}
		keys << row.values[at..].clone()
	}
	return out, keys
}

// unguarded_transaction reports whether the context is in a transaction
// that a failed statement would end.
fn unguarded_transaction(ctx context.Context) bool {
	d := from(ctx) or { return false }
	tx := tx_from(ctx, connection_name(ctx, d)) or { return false }
	return !tx.ended && !tx.core.guarded
}

@[heap]
struct RowsHolder {
mut:
	rows []Row
}

// cursor_page builds the query of a cursor page: the rows past the
// cursor, in the query's order or, for the page before, its reverse.
fn (q &Query) cursor_page(orders []Order, cursor pagination.Cursor, backwards bool, size int) Query {
	mut page := q.grouped().fork()
	if !cursor.is_zero() {
		mut values := map[string]Value{}
		for column, value in cursor.values {
			values[column] = from_cursor(value)
		}
		page = every_query(*q, orders, values, backwards)
	}
	page.orders = []Order{}
	for o in orders {
		page.orders << Order{
			column: o.column
			desc:   o.desc != backwards
		}
	}
	page.skip = 0
	return page.limit(size + 1)
}

// every_query adds the cursor's condition to a query and to each query
// it unites with.
fn every_query(q Query, orders []Order, values map[string]Value, backwards bool) Query {
	mut c := q.grouped().where_group(fn [orders, values, backwards] (g Query) Query {
		return past(g, orders, values, backwards)
	})
	for i, u in c.unions {
		mut member := u.query
		if member.max_rows >= 0 || member.skip > 0 {
			member = table_sub(member, 'laravel_cursor')
		}
		c.unions[i] = UnionPart{
			query: every_query(member, orders, values, backwards)
			all:   u.all
		}
	}
	return c
}

// past keeps the rows that come after the cursor's row in the order, or
// before it when reading backwards.
fn past(q Query, orders []Order, values map[string]Value, backwards bool) Query {
	o := orders[0]
	op := if o.desc != backwards { '<' } else { '>' }
	value := values[o.column] or { Value(Null{}) }
	if orders.len == 1 {
		return q.where(o.column, op, value)
	}
	column := o.column
	rest := orders[1..].clone()
	return q.where(column, op + '=', value).where_group(fn [column, op, value, rest, values, backwards] (g Query) Query {
		return g.where(column, op, value).or_where_group(fn [column, value, rest, values, backwards] (g Query) Query {
			return g.where(column, '=', value).where_group(fn [rest, values, backwards] (g Query) Query {
				return past(g, rest, values, backwards)
			})
		})
	})
}

const null_cursor = "a row holds NULL in it, and a cursor can't place a row past NULL: order by columns that can't be NULL"

fn cursor_values(row []Value, orders []Order) !map[string]pagination.CursorValue {
	mut values := map[string]pagination.CursorValue{}
	for i, o in orders {
		values[o.column] = to_cursor(row[i]) or {
			return error("db: cursor_paginate can't order by ${o.column}: ${err.msg()}")
		}
	}
	return values
}

// to_cursor gives a column's value as a cursor holds one.
fn to_cursor(value Value) !pagination.CursorValue {
	match value {
		Null { return error(null_cursor) }
		bool { return pagination.CursorValue(value) }
		int { return pagination.CursorValue(i64(value)) }
		i64 { return pagination.CursorValue(value) }
		u64 { return pagination.CursorValue(value) }
		f64 { return pagination.CursorValue(value) }
		string { return pagination.CursorValue(value) }
		time.Time { return pagination.CursorValue(value) }
		[]u8 { return pagination.CursorValue(value) }
		else { return error("a cursor can't hold a ${value.type_name()}") }
	}
}

// from_cursor gives a cursor's value as a query binds one.
fn from_cursor(value pagination.CursorValue) Value {
	return match value {
		bool { Value(value) }
		i64 { Value(value) }
		u64 { Value(value) }
		f64 { Value(value) }
		string { Value(value) }
		time.Time { Value(value) }
		[]u8 { Value(value) }
	}
}

// own_column reports whether a column is one of the query's own table.
fn (q &Query) own_column(column string) bool {
	name := qualifier(column)
	return name == '' || name == q.alias()
}

// cursor_fits reports whether a cursor belongs to the query: it holds a
// value for each ordered column, of a kind the row's field for the column
// can hold. A cursor that doesn't fit is someone else's, or was changed.
fn cursor_fits[T](q Query, cursor pagination.Cursor, orders []Order) bool {
	for o in orders {
		held := cursor.values[o.column] or { return false }
		value := from_cursor(held)
		$if T is $struct {
			$if T is time.Time {
				if !fits[T](value) {
					return false
				}
			} $else {
				if q.own_column(o.column) && !field_fits[T](without_table(o.column), value) {
					return false
				}
			}
		} $else {
			if !fits[T](value) {
				return false
			}
		}
	}
	return true
}

// fits reports whether a value can be read into a T.
fn fits[T](value Value) bool {
	mut holder := []T{len: 1}
	scan(mut holder[0], value, 'cursor') or { return false }
	return true
}

// field_fits reports whether a value can be read into the field of T
// that a column fills. A column T has no field for fits.
fn field_fits[T](column string, value Value) bool {
	mut m := T{}
	$for field in T.fields {
		name := meta.value(field.attrs, 'Column', 'name') or { field.name }
		if !meta.has(field.attrs, 'Skip') && name == column {
			$if field.is_embed {
			} $else $if field.typ is $option {
				scan(mut m.$(field.name), value, column) or { return false }
			} $else $if field.typ is time.Time {
				scan(mut m.$(field.name), value, column) or { return false }
			} $else $if field.typ is $struct {
			} $else {
				scan(mut m.$(field.name), value, column) or { return false }
			}
		}
	}
	return true
}
