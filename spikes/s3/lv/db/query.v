module db

pub struct Where {
pub:
	column  string
	op      string
	values  []Value
	boolean string = 'and'
}

pub struct Order {
pub:
	column    string
	direction string
}

// Query is the runtime, chainable query builder (Laravel's DB::table()).
// Methods return a modified copy so a base query can be reused safely.
pub struct Query {
pub mut:
	table   string
	columns []string = ['*']
	wheres  []Where
	orders  []Order
	limit   int = -1
	offset  int = -1
}

pub fn table(name string) Query {
	return Query{
		table: name
	}
}

pub fn (q Query) select(columns ...string) Query {
	mut c := q
	c.columns = columns
	return c
}

pub fn (q Query) where(column string, op string, value Value) Query {
	if op !in ['=', '!=', '<>', '<', '>', '<=', '>=', 'like'] {
		panic('db: unsupported operator "${op}"')
	}
	mut c := q
	c.wheres << Where{
		column: column
		op:     op
		values: [value]
	}
	return c
}

pub fn (q Query) where_eq(column string, value Value) Query {
	return q.where(column, '=', value)
}

pub fn (q Query) or_where(column string, op string, value Value) Query {
	mut c := q.where(column, op, value)
	last := c.wheres.pop()
	c.wheres << Where{
		...last
		boolean: 'or'
	}
	return c
}

pub fn (q Query) where_in(column string, values []Value) Query {
	mut c := q
	c.wheres << Where{
		column: column
		op:     'in'
		values: values
	}
	return c
}

pub fn (q Query) where_null(column string) Query {
	mut c := q
	c.wheres << Where{
		column: column
		op:     'null'
	}
	return c
}

pub fn (q Query) where_not_null(column string) Query {
	mut c := q
	c.wheres << Where{
		column: column
		op:     'not null'
	}
	return c
}

pub fn (q Query) order_by(column string, direction string) Query {
	d := direction.to_lower()
	if d !in ['asc', 'desc'] {
		panic('db: order direction must be asc or desc')
	}
	mut c := q
	c.orders << Order{column, d}
	return c
}

pub fn (q Query) latest(column string) Query {
	return q.order_by(column, 'desc')
}

pub fn (q Query) take(n int) Query {
	mut c := q
	c.limit = n
	return c
}

pub fn (q Query) skip(n int) Query {
	mut c := q
	c.offset = n
	return c
}

pub fn quote(d Dialect, ident string) string {
	if ident == '*' {
		return ident
	}
	q := if d == .mysql { '`' } else { '"' }
	return ident.split('.').map(q + it.replace(q, q + q) + q).join('.')
}

fn placeholder(d Dialect, n int) string {
	return if d == .postgres { '$${n}' } else { '?' }
}

fn (q Query) where_sql(d Dialect, mut args []Value) string {
	if q.wheres.len == 0 {
		return ''
	}
	mut parts := []string{}
	for i, w in q.wheres {
		col := quote(d, w.column)
		clause := match w.op {
			'null' {
				'${col} is null'
			}
			'not null' {
				'${col} is not null'
			}
			'in' {
				if w.values.len == 0 {
					'0 = 1'
				} else {
					mut ph := []string{}
					for v in w.values {
						args << v
						ph << placeholder(d, args.len)
					}
					'${col} in (${ph.join(', ')})'
				}
			}
			else {
				args << w.values[0]
				'${col} ${w.op} ${placeholder(d, args.len)}'
			}
		}
		parts << if i == 0 { clause } else { '${w.boolean} ${clause}' }
	}
	return ' where ' + parts.join(' ')
}

// to_select builds SQL and its bound arguments; values never enter the SQL text.
pub fn (q Query) to_select(d Dialect) (string, []Value) {
	mut args := []Value{}
	cols := q.columns.map(quote(d, it)).join(', ')
	mut stmt_sql := 'select ${cols} from ${quote(d, q.table)}'
	stmt_sql += q.where_sql(d, mut args)
	if q.orders.len > 0 {
		stmt_sql += ' order by ' + q.orders.map('${quote(d, it.column)} ${it.direction}').join(', ')
	}
	if q.limit >= 0 {
		stmt_sql += ' limit ${q.limit}'
	}
	if q.offset >= 0 {
		stmt_sql += ' offset ${q.offset}'
	}
	return stmt_sql, args
}

pub fn (q Query) get(mut conn Driver) ![]Row {
	stmt_sql, args := q.to_select(conn.dialect())
	return conn.query(stmt_sql, args)
}

pub fn (q Query) first(mut conn Driver) !Row {
	rows := q.take(1).get(mut conn)!
	if rows.len == 0 {
		return NotFoundError{
			model: q.table
		}
	}
	return rows[0]
}

pub fn (q Query) count(mut conn Driver) !i64 {
	mut c := q
	c.columns = []
	c.orders = []
	mut args := []Value{}
	stmt_sql := 'select count(*) as aggregate from ${quote(conn.dialect(), q.table)}' +
		c.where_sql(conn.dialect(), mut args)
	rows := conn.query(stmt_sql, args)!
	return rows[0].values[0].to_i64()
}

pub fn insert(mut conn Driver, table_name string, columns []string, values []Value) !ExecResult {
	d := conn.dialect()
	mut ph := []string{}
	for i in 0 .. values.len {
		ph << placeholder(d, i + 1)
	}
	stmt_sql := 'insert into ${quote(d, table_name)} (${columns.map(quote(d, it)).join(', ')}) values (${ph.join(', ')})'
	return conn.exec(stmt_sql, values)
}

pub fn (q Query) update(mut conn Driver, columns []string, values []Value) !ExecResult {
	d := conn.dialect()
	mut args := values.clone()
	mut sets := []string{}
	for i, c in columns {
		sets << '${quote(d, c)} = ${placeholder(d, i + 1)}'
	}
	stmt_sql := 'update ${quote(d, q.table)} set ${sets.join(', ')}' + q.where_sql(d, mut args)
	return conn.exec(stmt_sql, args)
}

pub fn (q Query) delete(mut conn Driver) !ExecResult {
	mut args := []Value{}
	stmt_sql := 'delete from ${quote(conn.dialect(), q.table)}' + q.where_sql(conn.dialect(), mut args)
	return conn.exec(stmt_sql, args)
}
