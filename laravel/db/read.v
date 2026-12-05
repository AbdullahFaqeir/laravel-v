module db

import context
import laravel.pagination

fn (q &Query) scoped(ctx context.Context) context.Context {
	return if q.on != '' { connection(ctx, q.on) } else { ctx }
}

fn (q &Query) fetch(ctx context.Context) ![]Row {
	scoped := q.scoped(ctx)
	stmt, args := q.select_sql(dialect_of(scoped)!)!
	return run_query(scoped, stmt, args)
}

// every_column reports whether the query reads whole rows, so that a
// field without a column is a mistake and not a column left out.
fn (q &Query) every_column() bool {
	return q.picks.all(it.wildcard())
}

// row_set runs the query and returns its rows with its columns' names,
// which say what it read even when no row matched.
pub fn (q Query) row_set(ctx context.Context) !RowSet {
	return q.fetch_set(ctx)
}

// fetch_set runs the query and returns its rows with its columns' names.
fn (q &Query) fetch_set(ctx context.Context) !RowSet {
	scoped := q.scoped(ctx)
	stmt, args := q.select_sql(dialect_of(scoped)!)!
	return run_set(scoped, stmt, args)
}

// read_set returns a result's rows as Ts. A result without rows is still
// checked against T's fields, so a misspelled field is caught by a query
// that matches nothing, as it is by one that does.
fn read_set[T](set RowSet, source Source) ![]T {
	if set.rows.len == 0 {
		check_fields[T](set.columns, source)!
	}
	return read_all[T](set.rows, source)
}

fn read_all[T](found []Row, source Source) ![]T {
	mut out := []T{cap: found.len}
	for row in found {
		out << read[T](row, source)!
	}
	return out
}

// origin says where the query's rows come from, for reading them.
pub fn (q &Query) origin() Source {
	return Source{
		table:        q.from
		every_column: q.every_column()
	}
}

// get runs the query and returns every row as a T.
pub fn (q Query) get[T](ctx context.Context) ![]T {
	return read_set[T](q.fetch_set(ctx)!, q.origin())
}

// rows runs the query and returns every row with its columns' names and
// values, for a result whose shape isn't known ahead.
pub fn (q Query) rows(ctx context.Context) ![]Row {
	return q.fetch(ctx)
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

// qualify names a column by the query's table when the query joins
// others, where a bare name could be any table's.
fn (q &Query) qualify(column string) string {
	if q.joins.len == 0 || column.contains('.') {
		return column
	}
	return q.alias() + '.' + column
}

// find returns the row whose id column equals id.
pub fn (q Query) find[T](ctx context.Context, id Value) !T {
	items := q.grouped().where(q.qualify('id'), '=', id).limit(1).get[T](ctx)!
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
		}
	}
	return items[0]
}

// value returns one column of the first row. No row is a NotFoundError.
// For a column that may be NULL, read a db.Value.
pub fn (q Query) value[T](ctx context.Context, column string) !T {
	found := q.only(column).limit(1).fetch(ctx)!
	if found.len == 0 {
		return NotFoundError{
			table: q.from
		}
	}
	return read[T](found[0], Source{})!
}

// pluck returns one column of every row.
pub fn (q Query) pluck[T](ctx context.Context, column string) ![]T {
	return read_all[T](q.only(column).fetch(ctx)!, Source{})
}

// only reads one column in place of the query's own. A query with unions
// reads the column from the combined rows, by the name it has there.
fn (q &Query) only(column string) Query {
	if q.unions.len == 0 {
		return q.reselect(column)
	}
	mut inner := q.fork()
	inner.orders = []Order{}
	inner.max_rows = -1
	inner.skip = 0
	inner.picks = unique(inner.picks)
	wildcard := inner.picks.any(it.wildcard())
	mut names := []string{}
	mut wanted := [column]
	for o in q.orders {
		if o.column != '' {
			wanted << o.column
		}
	}
	for name in wanted {
		i := inner.union_index(name)
		if i < 0 {
			names << without_table(name)
			continue
		}
		if inner.picks[i].output() == '' || wildcard {
			inner.picks[i] = inner.picks[i].renamed('laravel_value_${i}')
		}
		names << inner.picks[i].output()
	}
	mut outer := table_sub(inner, 'laravel_union').select(names[0])
	outer.on = q.on
	mut next := 1
	for o in q.orders {
		if o.column == '' {
			outer = outer.ordered(o)
		} else {
			outer = outer.ordered(Order{
				column: names[next]
				desc:   o.desc
			})
			next++
		}
	}
	outer.max_rows = q.max_rows
	outer.skip = q.skip
	return outer
}

// exists reports whether any row matches.
pub fn (q Query) exists(ctx context.Context) !bool {
	scoped := q.scoped(ctx)
	dialect := dialect_of(scoped)!
	if q.unions.len > 0 {
		inner, args := q.select_sql(dialect)!
		return run_query(scoped, 'select 1 from (${inner}) as laravel_union limit 1', args)!.len > 0
	}
	mut f := q.fork()
	f.picks = [Pick{
		build: fixed('1', []Value{})
	}]
	f.orders = []Order{}
	f.keys = []string{}
	return f.limit(1).fetch(ctx)!.len > 0
}

// doesnt_exist reports whether no row matches.
pub fn (q Query) doesnt_exist(ctx context.Context) !bool {
	return !q.exists(ctx)!
}

// count returns how many rows match. A query with groups, distinct, a
// limit or unions counts the rows it would return.
pub fn (q Query) count(ctx context.Context) !i64 {
	return read[i64](q.aggregate(ctx, 'count(*)', '')!, Source{})
}

// count_distinct returns how many different values a column has in the
// matching rows, not counting NULL.
pub fn (q Query) count_distinct(ctx context.Context, column string) !i64 {
	return read[i64](q.aggregate(ctx, 'count(distinct %s)', column)!, Source{})
}

// sum adds up a column and returns the total as the type in brackets:
// q.sum[i64](r, 'votes')!. It is 0 when no row matches. Read a decimal
// column's total as a numeric.Decimal to keep every digit.
pub fn (q Query) sum[T](ctx context.Context, column string) !T {
	return read[T](q.aggregate(ctx, 'coalesce(sum(%s), 0)', column)!, Source{})
}

// avg returns a column's average as the type in brackets. No matching
// row reads NULL, which only a db.Value holds:
// q.avg[db.Value](r, 'stars')!.f64_or(0).
pub fn (q Query) avg[T](ctx context.Context, column string) !T {
	return read[T](q.aggregate(ctx, 'avg(%s)', column)!, Source{})
}

// min returns a column's smallest value as the type in brackets, or NULL
// when no row matches: see avg.
pub fn (q Query) min[T](ctx context.Context, column string) !T {
	return read[T](q.aggregate(ctx, 'min(%s)', column)!, Source{})
}

// max returns a column's largest value as the type in brackets, or NULL
// when no row matches: see avg.
pub fn (q Query) max[T](ctx context.Context, column string) !T {
	return read[T](q.aggregate(ctx, 'max(%s)', column)!, Source{})
}

// aggregate runs one aggregate over the matching rows and returns its
// row. The format holds the function, with %s where the column goes.
fn (q &Query) aggregate(ctx context.Context, format string, column string) !Row {
	scoped := q.scoped(ctx)
	dialect := dialect_of(scoped)!
	stmt, args := q.aggregate_sql(scoped, dialect, format, column)!
	found := run_query(scoped, stmt, args)!
	if found.len == 0 {
		return NotFoundError{
			table: q.from
		}
	}
	return found[0]
}

fn (q &Query) aggregate_sql(ctx context.Context, dialect Dialect, format string, column string) !(string, []Value) {
	mut c := q.fork()
	c.orders = []Order{}
	c.keys = []string{}
	// A query with groups, distinct, a limit or unions returns rows that
	// differ from the rows it matches, so the aggregate reads them from
	// the query as a subquery.
	derived := q.groups.len > 0 || q.havings.len > 0 || q.is_distinct || q.max_rows >= 0
		|| q.skip > 0 || q.unions.len > 0
	if derived {
		c.orders = q.orders.clone()
		outer := c.derived_aggregate(ctx, dialect, format, column)!
		inner, args := c.select_sql(dialect)!
		return 'select ${outer} from (${inner}) as laravel_aggregate', args
	}
	if q.lock != '' && dialect != .sqlite {
		// An aggregate can't lock rows, so the rows are locked in a
		// subquery and the aggregate reads from it.
		mut outer := format
		if column == '' {
			c.picks = [Pick{
				build: fixed('1', []Value{})
			}]
		} else {
			value := quote(dialect, 'laravel_value')
			c.picks = [
				Pick{
					build: fixed(column_sql(dialect, column)! + ' as ' + value, []Value{})
				},
			]
			outer = format.replace('%s', value)
		}
		inner, args := c.select_sql(dialect)!
		return 'select ${outer} from (${inner}) as laravel_aggregate', args
	}
	mut function := format
	if column != '' {
		function = format.replace('%s', column_sql(dialect, column)!)
	}
	c.picks = [Pick{
		build: fixed(function, []Value{})
	}]
	return c.select_sql(dialect)
}

// derived_aggregate prepares the query to be the subquery an aggregate
// reads, and returns the aggregate as the outer statement writes it.
fn (mut c Query) derived_aggregate(ctx context.Context, dialect Dialect, format string, column string) !string {
	if column == '' && c.picks.len == 0 && c.havings.len == 0 && !c.is_distinct && c.unions.len == 0 {
		c.picks = [Pick{
			build: fixed('1', []Value{})
		}]
		return format
	}
	covered := c.covers(column)
	wildcard := c.picks.len == 0 || c.picks.any(it.wildcard())
	c.expand_wildcards(ctx, dialect)!
	c.picks = unique(c.picks)
	if column == '' {
		return format
	}
	mut i := c.union_index(column)
	mut added := false
	repeatable := format.starts_with('max(') || format.starts_with('min(')
		|| format.starts_with('count(distinct')
	bare := qualifier(column) == ''
	if i >= 0 {
		// The query selects the column.
	} else if c.unnamed_items() {
		return format.replace('%s', column_sql(dialect, without_table(column))!)
	} else if c.unions.len > 0 && (covered || bare) {
		return format.replace('%s', column_sql(dialect, without_table(column))!)
	} else if c.unions.len > 0 {
		return error("db: the aggregate reads ${column} from the rows of a union, but the union doesn't select it: select it in each query")
	} else if covered || (!c.is_distinct && c.groups.len == 0) || column in c.groups
		|| (c.is_distinct && repeatable && c.groups.len == 0 && c.max_rows < 0 && c.skip == 0) {
		if c.picks.len == 0 && c.is_distinct {
			c.picks = [
				Pick{
					column: if dialect in [.mysql, .mariadb] { c.alias() + '.*' } else { '*' }
				},
			]
		}
		c.picks << Pick{
			column: column
		}
		i = c.picks.len - 1
		added = true
	} else if bare {
		return format.replace('%s', column_sql(dialect, column)!)
	} else {
		return error("db: the aggregate reads ${column} from the query's distinct or grouped rows, but the query doesn't select it: select it")
	}
	if added || wildcard || c.picks[i].output() == '' {
		c.picks[i] = c.picks[i].renamed('laravel_value')
	}
	return format.replace('%s', column_sql(dialect, c.picks[i].output())!)
}

// output returns the name a selected column has in the query's rows, or
// '' when it has no plain name: an expression, a JSON path or a wildcard.
fn (p Pick) output() string {
	if p.column == '' {
		return ''
	}
	_, alias, aliased := cut_alias(p.column)
	if aliased {
		return alias
	}
	if p.column.contains('->') || p.column.ends_with('*') {
		return ''
	}
	return without_table(p.column)
}

// origin returns a selected column without its alias.
fn (p Pick) origin() string {
	name, _, aliased := cut_alias(p.column)
	return if aliased { name } else { p.column }
}

fn (p Pick) wildcard() bool {
	return p.column == '*' || p.column.ends_with('.*')
}

// renamed selects the column under another name.
fn (p Pick) renamed(alias string) Pick {
	return Pick{
		column: p.origin() + ' as ' + alias
	}
}

// selected_index finds the selected column that a column's name reads.
fn selected_index(picks []Pick, column string) int {
	for i, item in picks {
		if item.column == '' || item.wildcard() {
			continue
		}
		origin := item.origin()
		if origin == column {
			return i
		}
		if qualifier(column) == '' && item.output() == column {
			return i
		}
		if qualifier(column) != '' && qualifier(origin) == '' && origin == without_table(column) {
			return i
		}
	}
	return -1
}

// union_index finds a column among the query's selected columns, or
// among those of the queries it unites with.
fn (q &Query) union_index(column string) int {
	i := selected_index(q.picks, column)
	if i >= 0 {
		return i
	}
	for u in q.unions {
		j := u.query.union_index(column)
		if j >= 0 && u.query.picks.len == q.picks.len {
			return j
		}
	}
	return -1
}

// covers reports whether the query's selected columns include a column
// through a wildcard.
fn (q &Query) covers(column string) bool {
	if q.picks.len == 0 {
		return true
	}
	name := qualifier(column)
	for item in q.picks {
		if item.column == '*' {
			return true
		}
		if item.wildcard() && (name == '' || item.column.trim_string_right('.*') == name) {
			return true
		}
	}
	return false
}

fn (q &Query) unnamed_items() bool {
	return q.picks.any(it.column == '')
}

// unique renames the selected columns that would repeat a name, which a
// subquery's rows can't.
fn unique(picks []Pick) []Pick {
	mut out := picks.clone()
	mut seen := map[string]bool{}
	for i, item in out {
		name := item.output().to_lower()
		if name == '' {
			continue
		}
		if seen[name] {
			out[i] = item.renamed('laravel_column_${i}')
			continue
		}
		seen[name] = true
	}
	return out
}

// expand_wildcards names each column a wildcard reads. MySQL and MariaDB
// refuse a subquery whose joined tables repeat a column's name, as two
// id columns do, so each column is selected by name and unique renames
// the repeats.
fn (mut q Query) expand_wildcards(ctx context.Context, dialect Dialect) ! {
	joined := q.joined()
	if dialect !in [.mysql, .mariadb] || joined.len == 0 {
		return
	}
	mut columns := q.picks.clone()
	if columns.len == 0 {
		columns = [Pick{
			column: '*'
		}]
	}
	mut tables := [if q.source.len == 0 { q.from } else { '' }]
	tables << joined
	mut expanded := []Pick{}
	for item in columns {
		if !item.wildcard() {
			expanded << item
			continue
		}
		wanted := item.column.trim_string_right('.*')
		mut reads := []Pick{}
		mut known := true
		for name in tables {
			mut table_name := name
			mut alias := name
			cut_name, cut_as, aliased := cut_alias(name)
			if aliased {
				table_name = cut_name
				alias = cut_as
			}
			if item.column != '*' && wanted != alias {
				continue
			}
			if name == '' {
				known = false
				break
			}
			info := column_names(ctx, dialect, table_name)!
			if info.len == 0 {
				known = false
				break
			}
			for column in info {
				reads << Pick{
					column: alias + '.' + column
				}
			}
		}
		if !known || reads.len == 0 {
			expanded << item
			continue
		}
		expanded << reads
	}
	q.picks = expanded
}

// column_names returns the names of a table's columns, in order.
pub fn column_names(ctx context.Context, dialect Dialect, table_name string) ![]string {
	found := match dialect {
		.postgres {
			run_query(ctx, 'select a.attname as name from pg_attribute a where a.attrelid = to_regclass(?) and a.attnum > 0 and not a.attisdropped order by a.attnum',
				[Value(quote(dialect, table_name))])!
		}
		.mysql, .mariadb {
			run_query(ctx, 'select column_name as `name` from information_schema.columns where table_schema = database() and table_name = ? order by ordinal_position',
				[Value(table_name)])!
		}
		.sqlite {
			run_query(ctx, 'select name from pragma_table_xinfo(?) where hidden <> 1 order by cid',
				[Value(table_name)])!
		}
	}
	mut names := []string{cap: found.len}
	for row in found {
		names << to_string('name', row.values[0])!
	}
	return names
}

// paginate returns one page of rows with the total number of rows, which
// takes a second query to count. Always order the query, so each row
// lands on the same page from one request to the next.
//
//	users := db.table('users').order_by('email').paginate[User](r, r.page(15))!
//	return web.json(users)
pub fn (q Query) paginate[T](ctx context.Context, page pagination.Page) !pagination.Paginator[T] {
	mut counted := q.fork()
	counted.max_rows = -1
	counted.skip = 0
	total := counted.count(ctx)!
	mut items := []T{}
	offset := page.offset()
	if offset < total {
		items = q.offset(clamp(offset)).limit(if page.size < 1 { 1 } else { page.size }).get[T](ctx)!
	}
	return pagination.new[T](items, total, page)
}


// paginate_with is paginate, with a function that builds the values from
// the page's rows, as the model package's queries load relationships.
pub fn (q Query) paginate_with[T](ctx context.Context, page pagination.Page, read fn (context.Context, RowSet) ![]T) !pagination.Paginator[T] {
	mut counted := q.fork()
	counted.max_rows = -1
	counted.skip = 0
	total := counted.count(ctx)!
	mut items := []T{}
	offset := page.offset()
	if offset < total {
		items = read(ctx, q.offset(clamp(offset)).limit(if page.size < 1 { 1 } else { page.size }).fetch_set(ctx)!)!
	}
	return pagination.new[T](items, total, page)
}

// simple_paginate_with is simple_paginate, with a function that builds
// the values from the page's rows.
pub fn (q Query) simple_paginate_with[T](ctx context.Context, page pagination.Page, read fn (context.Context, RowSet) ![]T) !pagination.SimplePaginator[T] {
	size := if page.size < 1 { 1 } else { page.size }
	items := read(ctx, q.offset(clamp(page.offset())).limit(size + 1).fetch_set(ctx)!)!
	return pagination.simple[T](items, page)
}

// simple_paginate returns one page of rows without counting them all, for
// "Previous" and "Next" links on a large table.
pub fn (q Query) simple_paginate[T](ctx context.Context, page pagination.Page) !pagination.SimplePaginator[T] {
	size := if page.size < 1 { 1 } else { page.size }
	items := q.offset(clamp(page.offset())).limit(size + 1).get[T](ctx)!
	return pagination.simple[T](items, page)
}

// clamp narrows a number of rows to what a limit or an offset takes.
fn clamp(n i64) int {
	return if n > max_i32 { int(max_i32) } else { int(n) }
}
