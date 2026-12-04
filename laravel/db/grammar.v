module db

// quote quotes an identifier for a dialect: posts.user_id becomes
// "posts"."user_id" on PostgreSQL and SQLite and `posts`.`user_id` on
// MySQL and MariaDB. A * stays as it is, and an alias such as `users as u`
// is quoted on both sides. A quote character inside a name is doubled, so
// a name can never end the quoting.
pub fn quote(dialect Dialect, identifier string) string {
	text := identifier.trim_space()
	lower := text.to_lower()
	if at := lower.index(' as ') {
		return quote(dialect, text[..at]) + ' as ' + quote_part(dialect, text[at + 4..].trim_space())
	}
	return text.split('.').map(quote_part(dialect, it)).join('.')
}

fn quote_part(dialect Dialect, part string) string {
	if part == '*' {
		return part
	}
	q := if dialect in [.mysql, .mariadb] { '`' } else { '"' }
	return q + part.replace(q, q + q) + q
}

const operators = ['=', '<>', '!=', '<', '<=', '>', '>=', 'like', 'not like']

fn operator(op string) !string {
	lower := op.trim_space().to_lower()
	if lower !in operators {
		return error('db: the operator "${op}" isn\'t supported; write a database-specific condition with where_raw')
	}
	return if lower == '!=' { '<>' } else { lower }
}

// glob_pattern turns a like pattern into SQLite's glob pattern, which
// never ignores case.
fn glob_pattern(pattern string) string {
	mut out := []rune{}
	for r in pattern.runes() {
		match r {
			`%` {
				out << `*`
			}
			`_` {
				out << `?`
			}
			`*`, `?`, `[` {
				out << `[`
				out << r
				out << `]`
			}
			else {
				out << r
			}
		}
	}
	return out.string()
}

fn (c &Cond) sql(dialect Dialect, mut args []Value) !string {
	match c.kind {
		.basic {
			op := operator(c.op)!
			value := c.values[0]
			if value is Null {
				if op == '=' {
					return '${quote(dialect, c.column)} is null'
				}
				if op == '<>' {
					return '${quote(dialect, c.column)} is not null'
				}
			}
			args << value
			return '${quote(dialect, c.column)} ${op} ?'
		}
		.column {
			op := operator(c.op)!
			return '${quote(dialect, c.column)} ${op} ${quote(dialect, c.second)}'
		}
		.null {
			return quote(dialect, c.column) + if c.negate { ' is not null' } else { ' is null' }
		}
		.in_list {
			if c.values.len == 0 {
				// nothing is in an empty list, and everything is outside it
				return if c.negate { '1 = 1' } else { '0 = 1' }
			}
			args << c.values
			marks := []string{len: c.values.len, init: '?'}.join(', ')
			return quote(dialect, c.column) + if c.negate { ' not in (' } else { ' in (' } + marks + ')'
		}
		.between {
			args << c.values
			return quote(dialect, c.column) + if c.negate { ' not between ? and ?' } else { ' between ? and ?' }
		}
		.raw {
			args << c.values
			return '(${c.expr})'
		}
		.group {
			inner := conds_sql(dialect, c.children, mut args)!
			return if inner == '' { '' } else { '(${inner})' }
		}
		.like {
			left := quote(dialect, c.column)
			not := if c.negate { ' not' } else { '' }
			pattern := c.values[0]
			if dialect == .postgres {
				args << pattern
				return '${left}::text${not} ' + if c.case_sensitive { 'like ?' } else { 'ilike ?' }
			}
			if dialect == .sqlite && c.case_sensitive {
				text := if pattern is string { pattern } else { '' }
				args << Value(glob_pattern(text))
				return '${left}${not} glob ?'
			}
			args << pattern
			if c.case_sensitive {
				return '${left}${not} like ? collate utf8mb4_bin'
			}
			if dialect in [.mysql, .mariadb] {
				return 'lower(${left})${not} like lower(?)'
			}
			return '${left}${not} like ?'
		}
	}
}

fn conds_sql(dialect Dialect, conds []Cond, mut args []Value) !string {
	mut out := ''
	for c in conds {
		part := c.sql(dialect, mut args)!
		if part == '' {
			continue
		}
		out += if out == '' { part } else { ' ${c.boolean} ${part}' }
	}
	return out
}

// select_sql writes the query as a select statement with ? placeholders.
fn (q &Query) select_sql(dialect Dialect) !(string, []Value) {
	if q.problem != '' {
		return error(q.problem)
	}
	mut args := []Value{}
	mut columns := q.columns.map(quote(dialect, it))
	for expr in q.raw_columns {
		columns << expr.expr
		args << expr.args
	}
	if columns.len == 0 {
		columns << '*'
	}
	mut stmt := 'select ' + if q.is_distinct { 'distinct ' } else { '' } + columns.join(', ') +
		' from ' + quote(dialect, q.from)
	stmt += q.tail_sql(dialect, mut args, true)!
	return stmt, args
}

// tail_sql writes everything after the table: joins, where, group, having,
// and, when ordered is set, order, limit, offset and lock.
fn (q &Query) tail_sql(dialect Dialect, mut args []Value, ordered bool) !string {
	mut stmt := ''
	for j in q.joins {
		stmt += ' ${j.kind} join ${quote(dialect, j.table)}'
		if j.conds.len > 0 {
			stmt += ' on ' + conds_sql(dialect, j.conds, mut args)!
		}
	}
	wheres := conds_sql(dialect, q.wheres, mut args)!
	if wheres != '' {
		stmt += ' where ' + wheres
	}
	if q.groups.len > 0 {
		stmt += ' group by ' + q.groups.map(quote(dialect, it)).join(', ')
	}
	havings := conds_sql(dialect, q.havings, mut args)!
	if havings != '' {
		stmt += ' having ' + havings
	}
	if !ordered {
		return stmt
	}
	if q.orders.len > 0 {
		mut parts := []string{}
		for o in q.orders {
			if o.random {
				parts << if dialect in [.mysql, .mariadb] { 'rand()' } else { 'random()' }
			} else if o.expr != '' {
				parts << o.expr
				args << o.args
			} else {
				parts << quote(dialect, o.column) + if o.desc { ' desc' } else { ' asc' }
			}
		}
		stmt += ' order by ' + parts.join(', ')
	}
	if q.max_rows >= 0 {
		stmt += ' limit ${q.max_rows}'
	} else if q.skip > 0 {
		// SQLite and MySQL need a limit before an offset.
		if dialect == .sqlite {
			stmt += ' limit -1'
		} else if dialect in [.mysql, .mariadb] {
			stmt += ' limit 18446744073709551615'
		}
	}
	if q.skip > 0 {
		stmt += ' offset ${q.skip}'
	}
	if q.lock != '' && dialect != .sqlite {
		stmt += if q.lock == 'update' {
			' for update'
		} else if dialect == .postgres {
			' for share'
		} else {
			' lock in share mode'
		}
	}
	return stmt
}

// plain reports why the query can't be a table-level update or delete.
fn (q &Query) plain(action string) ! {
	if q.problem != '' {
		return error(q.problem)
	}
	if q.joins.len > 0 || q.groups.len > 0 || q.havings.len > 0 || q.orders.len > 0
		|| q.max_rows >= 0 || q.skip > 0 {
		return error('db: ${action} can\'t have joins, groups, ordering or limits; filter with a subquery or where_in instead')
	}
}

// same_columns returns the columns every row sets. (The rows are typed as
// plain maps: V 0.5.2 can't index an array of the Values alias.)
fn same_columns(rows []map[string]Value) ![]string {
	if rows.len == 0 {
		return error('db: insert needs at least one row')
	}
	mut columns := []string{}
	for i, row in rows {
		mut keys := row.keys()
		keys.sort()
		if i == 0 {
			columns = keys.clone()
		} else if keys != columns {
			return error('db: every row of one insert must set the same columns')
		}
	}
	return columns
}

fn insert_sql(dialect Dialect, table_name string, rows []map[string]Value, ignore bool) !(string, []Value) {
	columns := same_columns(rows)!
	mut args := []Value{}
	mut verb := 'insert into'
	if ignore {
		verb = match dialect {
			.sqlite { 'insert or ignore into' }
			.mysql, .mariadb { 'insert ignore into' }
			.postgres { 'insert into' }
		}
	}
	mut stmt := '${verb} ${quote(dialect, table_name)}'
	if columns.len == 0 {
		stmt += if dialect in [.mysql, .mariadb] { ' () values ()' } else { ' default values' }
	} else {
		mut groups := []string{}
		for row in rows {
			for column in columns {
				args << row[column] or { Value(Null{}) }
			}
			groups << '(' + []string{len: columns.len, init: '?'}.join(', ') + ')'
		}
		stmt += ' (' + columns.map(quote(dialect, it)).join(', ') + ') values ' + groups.join(', ')
	}
	if ignore && dialect == .postgres {
		stmt += ' on conflict do nothing'
	}
	return stmt, args
}

fn (q &Query) update_sql(dialect Dialect, values Values) !(string, []Value) {
	q.plain('an update')!
	if values.len == 0 {
		return error('db: update needs at least one value')
	}
	mut args := []Value{}
	mut sets := []string{}
	mut columns := values.keys()
	columns.sort()
	for column in columns {
		value := values[column] or { Value(Null{}) }
		if value is Raw {
			sets << '${quote(dialect, column)} = ${value.expr}'
			args << value.args
		} else {
			sets << '${quote(dialect, column)} = ?'
			args << value
		}
	}
	mut stmt := 'update ${quote(dialect, q.from)} set ' + sets.join(', ')
	stmt += q.tail_sql(dialect, mut args, false)!
	return stmt, args
}

fn (q &Query) delete_sql(dialect Dialect) !(string, []Value) {
	q.plain('a delete')!
	mut args := []Value{}
	mut stmt := 'delete from ${quote(dialect, q.from)}'
	stmt += q.tail_sql(dialect, mut args, false)!
	return stmt, args
}
