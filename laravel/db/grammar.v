module db

// quote quotes an identifier for a dialect: posts.user_id becomes
// "posts"."user_id" on PostgreSQL and SQLite and `posts`.`user_id` on
// MySQL and MariaDB. A * stays as it is, and an alias such as `users as u`
// is quoted on both sides. A quote character inside a name is doubled, so
// a name can never end the quoting.
pub fn quote(dialect Dialect, identifier string) string {
	name, alias, aliased := cut_alias(identifier)
	if aliased {
		return quote(dialect, name) + ' as ' + quote_part(dialect, alias)
	}
	return identifier.trim_space().split('.').map(quote_part(dialect, it)).join('.')
}

// cut_alias splits `users as u` into users and u, in any case.
fn cut_alias(identifier string) (string, string, bool) {
	at := identifier.to_lower().last_index(' as ') or { return '', '', false }
	return identifier[..at].trim_space(), identifier[at + 4..].trim_space(), true
}

// quote_all quotes a list of identifiers, separated by commas.
fn quote_all(dialect Dialect, identifiers []string) string {
	return identifiers.map(quote(dialect, it)).join(', ')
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
		return error('db: "${op}" isn\'t an operator: use one of ${operators.join(', ')}')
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

// Expr is a piece of SQL with the values for its ? placeholders.
pub struct Expr {
pub:
	sql  string
	args []Value
}

// Build writes a piece of SQL for a database when the query runs.
type Build = fn (dialect Dialect) !Expr

// fixed is SQL that is the same on every database.
fn fixed(text string, args []Value) Build {
	return fn [text, args] (_ Dialect) !Expr {
		return Expr{
			sql:  text
			args: args
		}
	}
}

// operand writes a value where one goes: a placeholder for a plain value,
// the SQL of a raw expression, a subquery in parentheses, or a vector as
// the database reads one.
fn operand(dialect Dialect, value Value) !Expr {
	match value {
		Raw {
			return Expr{
				sql:  value.expr
				args: value.args
			}
		}
		Query {
			stmt, args := value.select_sql(dialect)!
			return Expr{
				sql:  '(${stmt})'
				args: args
			}
		}
		Vector {
			return vector_value(dialect, value)
		}
		else {
			return Expr{
				sql:  '?'
				args: [value]
			}
		}
	}
}

// comparison writes `left op value`. Comparing with NULL by = or <> asks
// whether the left side is NULL, which is what the comparison means.
fn comparison(dialect Dialect, left Expr, op string, value Value) !Expr {
	if value is Null {
		if op == '=' {
			return Expr{
				sql:  left.sql + ' is null'
				args: left.args
			}
		}
		if op == '<>' {
			return Expr{
				sql:  left.sql + ' is not null'
				args: left.args
			}
		}
	}
	right := operand(dialect, value)!
	mut args := left.args.clone()
	args << right.args
	return Expr{
		sql:  '${left.sql} ${op} ${right.sql}'
		args: args
	}
}

// key_name names the column a page's key is read under.
fn key_name(i int) string {
	return 'laravel_key_${i}'
}

fn (c &Cond) sql(dialect Dialect, mut args []Value) !string {
	match c.kind {
		.basic {
			op := operator(c.op)!
			left, bound := compared(dialect, c.column, [c.values[0]])!
			expr := comparison(dialect, Expr{ sql: left }, op, bound[0])!
			args << expr.args
			return expr.sql
		}
		.column {
			op := operator(c.op)!
			return '${column_sql(dialect, c.column)!} ${op} ${column_sql(dialect, c.second)!}'
		}
		.null {
			return column_sql(dialect, c.column)! + if c.negate { ' is not null' } else { ' is null' }
		}
		.in_list {
			if c.values.len == 0 {
				// nothing is in an empty list, and everything is outside it
				return if c.negate { '1 = 1' } else { '0 = 1' }
			}
			left, bound := compared(dialect, c.column, c.values)!
			mut marks := []string{cap: bound.len}
			for value in bound {
				right := operand(dialect, value)!
				marks << right.sql
				args << right.args
			}
			return left + if c.negate { ' not in (' } else { ' in (' } + marks.join(', ') + ')'
		}
		.between {
			left, bound := compared(dialect, c.column, c.values)!
			low := operand(dialect, bound[0])!
			high := operand(dialect, bound[1])!
			args << low.args
			args << high.args
			return left + if c.negate { ' not between ' } else { ' between ' } + '${low.sql} and ${high.sql}'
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
			left := column_sql(dialect, c.column)!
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
		.custom {
			expr := c.build(dialect)!
			args << expr.args
			return expr.sql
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
	if q.unions.len > 0 {
		return q.union_sql(dialect)
	}
	if q.per != '' && (q.max_rows >= 0 || q.skip > 0) {
		return q.limit_per_sql(dialect)
	}
	mut args := []Value{}
	mut stmt := q.body_sql(dialect, mut args)!
	stmt += order_sql(dialect, q.orders, q.groups, mut args)!
	stmt += q.limit_sql(dialect) + q.lock_sql(dialect)
	return stmt, args
}

// picks_sql writes the selected columns, in the order they were named.
fn (q &Query) picks_sql(dialect Dialect, mut args []Value) ![]string {
	mut columns := []string{cap: q.picks.len}
	for pick in q.picks {
		if pick.build != unsafe { nil } {
			expr := pick.build(dialect)!
			columns << expr.sql
			args << expr.args
		} else {
			columns << column_sql(dialect, pick.column)!
		}
	}
	return columns
}

// from_sql writes what the query reads from: its table, or a subquery
// under an alias.
fn (q &Query) from_sql(dialect Dialect, mut args []Value) !string {
	if q.source.len > 0 {
		stmt, sub_args := q.source[0].select_sql(dialect)!
		args << sub_args
		return '(${stmt}) as ${quote_part(dialect, q.from)}'
	}
	return quote(dialect, q.from)
}

// body_sql writes the statement up to its groups: everything but the
// order, the limit and the lock.
fn (q &Query) body_sql(dialect Dialect, mut args []Value) !string {
	mut columns := q.picks_sql(dialect, mut args)!
	mut list := if columns.len == 0 { '*' } else { columns.join(', ') }
	// The keys a page is read by come back under names of their own.
	for i, key in q.keys {
		list += ', ${column_sql(dialect, key)!} as ${quote(dialect, key_name(i))}'
	}
	mut stmt := 'select ' + if q.is_distinct { 'distinct ' } else { '' } + list + ' from ' +
		q.from_sql(dialect, mut args)!
	stmt += q.tail_sql(dialect, mut args)!
	return stmt
}

// tail_sql writes what follows the table: joins, where, group and having.
fn (q &Query) tail_sql(dialect Dialect, mut args []Value) !string {
	mut stmt := ''
	for j in q.joins {
		if j.sub.len > 0 {
			sub, sub_args := j.sub[0].select_sql(dialect)!
			args << sub_args
			stmt += ' ${j.kind} join (${sub}) as ${quote_part(dialect, j.table)}'
		} else {
			stmt += ' ${j.kind} join ${quote(dialect, j.table)}'
		}
		if j.conds.len > 0 {
			stmt += ' on ' + conds_sql(dialect, j.conds, mut args)!
		}
	}
	wheres := conds_sql(dialect, q.wheres, mut args)!
	if wheres != '' {
		stmt += ' where ' + wheres
	}
	if q.groups.len > 0 {
		mut groups := []string{cap: q.groups.len}
		for column in q.groups {
			groups << column_sql(dialect, column)!
		}
		stmt += ' group by ' + groups.join(', ')
	}
	havings := conds_sql(dialect, q.havings, mut args)!
	if havings != '' {
		stmt += ' having ' + havings
	}
	return stmt
}

// orders_sql writes each ordering. A JSON path that the query groups by
// is sorted as the group writes it, since the database sorts groups by
// the expressions they are grouped by.
fn orders_sql(dialect Dialect, orders []Order, groups []string, mut args []Value) ![]string {
	mut parts := []string{cap: orders.len}
	for o in orders {
		if o.build != unsafe { nil } {
			expr := o.build(dialect)!
			parts << expr.sql
			args << expr.args
		} else if o.column.contains('->') && o.column in groups {
			parts << column_sql(dialect, o.column)! + direction_sql(o.desc)
		} else {
			parts << ordered_sql(dialect, o.column)! + direction_sql(o.desc)
		}
	}
	return parts
}

fn direction_sql(desc bool) string {
	return if desc { ' desc' } else { ' asc' }
}

// order_sql writes the order by clause.
fn order_sql(dialect Dialect, orders []Order, groups []string, mut args []Value) !string {
	parts := orders_sql(dialect, orders, groups, mut args)!
	return if parts.len == 0 { '' } else { ' order by ' + parts.join(', ') }
}

fn (q &Query) limit_sql(dialect Dialect) string {
	if q.max_rows >= 0 && q.skip > 0 {
		return ' limit ${q.max_rows} offset ${q.skip}'
	}
	if q.max_rows >= 0 {
		return ' limit ${q.max_rows}'
	}
	if q.skip > 0 {
		// SQLite and MySQL need a limit before an offset.
		return match dialect {
			.sqlite { ' limit -1 offset ${q.skip}' }
			.mysql, .mariadb { ' limit 18446744073709551615 offset ${q.skip}' }
			.postgres { ' offset ${q.skip}' }
		}
	}
	return ''
}

fn (q &Query) lock_sql(dialect Dialect) string {
	if q.lock == '' || dialect == .sqlite {
		return ''
	}
	mut clause := ' for share'
	if q.lock == 'update' {
		clause = ' for update'
	} else if dialect == .mariadb {
		clause = ' lock in share mode'
	}
	if q.wait != '' {
		clause += ' ' + q.wait
	}
	return clause
}

// without_table drops the table from a column's name: posts.title is
// title, and posts.options->theme is options->theme.
fn without_table(column string) string {
	mut name := column
	mut path := ''
	if at := column.index('->') {
		name = column[..at]
		path = column[at..]
	}
	return name.all_after_last('.') + path
}

// qualifier returns the table a column names, or '' when it names none.
fn qualifier(column string) string {
	name := column.all_before('->')
	if at := name.last_index('.') {
		return name[..at]
	}
	return ''
}

// union_sql writes a query with unions. The first query's order, limit
// and offset apply to the combined rows.
fn (q &Query) union_sql(dialect Dialect) !(string, []Value) {
	if q.lock != '' || q.per != '' {
		return error("db: a query with a union can't lock its rows or use limit_per")
	}
	opening := if dialect == .sqlite { 'select * from (' } else { '(' }
	mut args := []Value{}
	first := q.body_sql(dialect, mut args)!
	mut stmt := opening + first + ')'
	for u in q.unions {
		// Each query of the union reads the page's keys, so every row
		// holds them.
		mut united := u.query
		if q.keys.len > 0 {
			united = u.query.fork()
			united.keys = q.keys.clone()
		}
		member, member_args := united.select_sql(dialect)!
		stmt += if u.all { ' union all ' } else { ' union ' }
		stmt += opening + member + ')'
		args << member_args
	}
	// The combined rows have columns, not tables, so an order by
	// posts.title sorts by title.
	mut orders := []Order{cap: q.orders.len}
	for o in q.orders {
		orders << if o.build != unsafe { nil } {
			o
		} else {
			Order{
				column: without_table(o.column)
				desc:   o.desc
			}
		}
	}
	stmt += order_sql(dialect, orders, []string{}, mut args)!
	return stmt + q.limit_sql(dialect), args
}

// alias returns the name the query's columns name its table by: its
// alias, or its name.
fn (q &Query) alias() string {
	_, alias, aliased := cut_alias(q.from)
	return if aliased { alias } else { q.from }
}

// table_name returns the table the query reads, without its alias.
fn (q &Query) table_name() string {
	name, _, aliased := cut_alias(q.from)
	return if aliased { name } else { q.from }
}

// outer_names returns the names that a subquery's selected columns have
// outside it, or nothing when one of them has no plain name.
fn outer_names(columns []string) []string {
	mut names := []string{}
	for column in columns {
		mut name := column
		_, alias, aliased := cut_alias(column)
		if aliased {
			name = alias
		} else if dot := column.last_index('.') {
			name = column[dot + 1..]
		}
		if name == '*' || name.contains('(') || name.contains(' ') {
			return []string{}
		}
		names << name
	}
	return names
}

// limit_per_sql writes a query whose limit applies to each group of rows
// with the same value in one column, by numbering the rows of each group.
fn (q &Query) limit_per_sql(dialect Dialect) !(string, []Value) {
	partition := column_sql(dialect, q.per)!
	mut order_args := []Value{}
	order := order_sql(dialect, q.orders, q.groups, mut order_args)!
	mut over := 'partition by ' + partition
	if order != '' {
		over += order
	}
	mut pick_args := []Value{}
	columns := q.picks_sql(dialect, mut pick_args)!
	mut outer := outer_names(columns)
	if outer.len == 0 {
		outer = ['*']
	} else {
		for i in 0 .. q.keys.len {
			outer << quote(dialect, key_name(i))
		}
	}
	mut inner := q.fork()
	inner.per = ''
	inner.max_rows = -1
	inner.skip = 0
	inner.orders = []Order{}
	inner.lock = ''
	inner.wait = ''
	if inner.picks.len == 0 {
		inner.picks = [Pick{
			column: q.alias() + '.*'
		}]
	}
	inner.picks << Pick{
		build: fixed('row_number() over (${over}) as laravel_row', order_args)
	}
	stmt, args := inner.select_sql(dialect)!
	mut bounds := []string{}
	if q.skip > 0 {
		bounds << 'laravel_row > ${q.skip}'
	}
	if q.max_rows >= 0 {
		bounds << 'laravel_row <= ${q.skip + q.max_rows}'
	}
	return 'select ${outer.join(', ')} from (${stmt}) as laravel_table where ${bounds.join(' and ')} order by laravel_row', args
}

// aggregated writes what a having clause compares: a column, or an
// aggregate of one, such as count(*), count(distinct email) or sum(total).
// The column is quoted wherever it stands, so the text can't carry SQL.
fn aggregated(dialect Dialect, column string) !string {
	text := column.trim_space()
	lower := text.to_lower()
	mut function := ''
	for name in ['count', 'sum', 'avg', 'min', 'max'] {
		if lower.starts_with(name + '(') {
			function = name
		}
	}
	if function == '' || !text.ends_with(')') {
		return column_sql(dialect, column)
	}
	mut inner := text[function.len + 1..text.len - 1].trim_left(' \t\n\r')
	mut distinct := false
	if inner.len > 8 && inner[..8].to_lower() == 'distinct' && inner[8].is_space() {
		rest := inner[8..].trim_left(' \t\n\r')
		if rest.trim_right(' \t\n\r') != '' {
			distinct = true
			inner = rest
		}
	}
	inner = inner.trim_right(' \t\n\r')
	if inner == '' {
		return column_sql(dialect, column)
	}
	if inner == '*' {
		if function != 'count' || distinct {
			return error('db: ${column} isn\'t an aggregate: only count takes *')
		}
		return 'count(*)'
	}
	return function + '(' + if distinct { 'distinct ' } else { '' } + column_sql(dialect, inner)! + ')'
}

// writable reports why the query can't change rows.
fn (q &Query) writable() ! {
	if q.problem != '' {
		return error(q.problem)
	}
	if q.source.len > 0 {
		return error('db: the query reads the subquery ${q.from}, so it can\'t insert, update, or delete rows')
	}
}

// into names the table an insert writes to. MySQL and MariaDB take no
// alias there.
fn (q &Query) into(dialect Dialect) string {
	return quote(dialect, if dialect in [.mysql, .mariadb] { q.table_name() } else { q.from })
}

// insert_sql writes an insert of rows that set the same columns. (The rows
// are typed as plain maps: V 0.5.2 can't index an array of the Values
// alias.)
fn (q &Query) insert_sql(dialect Dialect, verb string, given []map[string]Value) !(string, []Value) {
	rows := resolve_rows(given)
	q.writable()!
	mut columns := rows[0].keys()
	columns.sort()
	if columns.len == 0 {
		return error('db: an insert needs at least one column')
	}
	mut groups := []string{cap: rows.len}
	mut args := []Value{}
	for i, row in rows {
		if row.len != columns.len {
			return error('db: every inserted row needs the same columns, but row ${i} has ${row.len} and row 0 has ${columns.len}')
		}
		mut marks := []string{cap: columns.len}
		for column in columns {
			if column !in row {
				return error('db: every inserted row needs the same columns, but row ${i} has no ${column}')
			}
			value := operand(dialect, row[column] or { Value(Null{}) })!
			marks << value.sql
			args << value.args
		}
		groups << '(' + marks.join(', ') + ')'
	}
	return '${verb} ${q.into(dialect)} (${quote_all(dialect, columns)}) values ${groups.join(', ')}', args
}

// unqualified drops the table from a column an update sets.
fn unqualified(column string) string {
	return column.all_after_last('.')
}

fn (q &Query) update_sql(dialect Dialect, values Values) !(string, []Value) {
	// Several paths into one JSON column are written as one assignment.
	mut writes := map[string][]JsonWrite{}
	mut paths := map[string]JsonPath{}
	mut columns := values.keys()
	columns.sort()
	for column in columns {
		if !column.contains('->') {
			continue
		}
		path := parse_column(column)!
		target := unqualified(path.column)
		paths[column] = JsonPath{
			column: target
			steps:  path.steps
		}
		writes[target] << JsonWrite{
			steps: path.steps
			value: values[column] or { Value(Null{}) }
		}
	}
	mut args := []Value{}
	mut sets := []string{}
	mut written := map[string]bool{}
	for column in columns {
		if path := paths[column] {
			if written[path.column] {
				continue
			}
			written[path.column] = true
			mut ordered := writes[path.column].clone()
			ordered.sort_with_compare(fn (a &JsonWrite, b &JsonWrite) int {
				return compare_strings(path_literal(a.steps), path_literal(b.steps))
			})
			expr := json_assignment(dialect, path.column, ordered)!
			sets << expr.sql
			args << expr.args
			continue
		}
		value := operand(dialect, values[column] or { Value(Null{}) })!
		sets << '${quote(dialect, unqualified(column))} = ${value.sql}'
		args << value.args
	}
	return q.write_sql(dialect, 'update ${quote(dialect, q.from)} set ' + sets.join(', '), args)
}

fn (q &Query) delete_sql(dialect Dialect) !(string, []Value) {
	return q.write_sql(dialect, 'delete from ${quote(dialect, q.from)}', []Value{})
}

// write_sql adds the conditions to an update or a delete, which can't
// have the clauses a table-level write has no place for.
fn (q &Query) write_sql(dialect Dialect, statement string, bound []Value) !(string, []Value) {
	q.writable()!
	if q.joins.len > 0 || q.groups.len > 0 || q.havings.len > 0 || q.orders.len > 0
		|| q.max_rows >= 0 || q.skip > 0 {
		return error("db: an update or delete can't have joins, groups, an order, or a limit: filter by a subquery instead, such as where_in_sub('id', subquery)")
	}
	mut stmt := statement
	mut args := bound.clone()
	wheres := conds_sql(dialect, q.wheres, mut args)!
	if wheres != '' {
		stmt += ' where ' + wheres
	}
	return stmt, args
}
