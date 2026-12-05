module db

import context
import time

enum CondKind {
	basic
	column
	null
	in_list
	between
	raw
	group
	like
	custom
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
	// build writes a condition that differs from one database to another.
	build Build = unsafe { nil } @[skip]
}

struct Join {
	kind  string
	table string // the table, or the alias of the subquery
	conds []Cond
	sub   []Query // the subquery to join, if there is one
}

struct Order {
	column string
	desc   bool
	build  Build = unsafe { nil } @[skip]
}

// Pick is a selected column: a name, or SQL written when the query runs.
struct Pick {
	column string
	build  Build = unsafe { nil } @[skip]
}

// UnionPart is a query whose rows join another's.
struct UnionPart {
	query Query
	all   bool
}

// ScopeFrame marks where the conditions of a scope begin: see scope.
struct ScopeFrame {
	floor int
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
	from        string  // the table, or the alias of the subquery in source
	source      []Query // a subquery to read from, if there is one
	picks       []Pick
	is_distinct bool
	wheres      []Cond
	joins       []Join
	groups      []string
	havings     []Cond
	orders      []Order
	unions      []UnionPart
	max_rows    int = -1
	skip        int
	per         string   // the column whose every value gets the limit: see limit_per
	lock        string
	wait        string   // how a locking query treats rows that are locked: see skip_locked
	keys        []string // the columns a page is read by: see chunk_by_id
	on          string   // a connection's name, or '' for the context's
	problem     string   // the first mistake in a clause, reported when the query runs
	frame       &ScopeFrame = unsafe { nil } @[skip]
}

// table begins a query for a table, which may have an alias: `orders as o`.
pub fn table(name string) Query {
	return Query{
		from: name
	}
}

// table_sub begins a query that reads a subquery's rows as a table with
// the alias:
//
//	totals := db.table('orders').select('user_id').select_raw('sum(total) as spent').group_by('user_id')
//	average := db.table_sub(totals, 'totals').avg[f64](r, 'spent')!
//
// A query on a subquery reads rows, and can't insert, update or delete
// them.
pub fn table_sub(sub Query, alias string) Query {
	return Query{
		from:   alias
		source: [sub]
	}
}

// fork copies the query with arrays of its own, so that a clause added to
// one query never shows up in another built from the same start.
fn (q &Query) fork() Query {
	return Query{
		from:        q.from
		source:      q.source.clone()
		picks:       q.picks.clone()
		is_distinct: q.is_distinct
		wheres:      q.wheres.clone()
		joins:       q.joins.clone()
		groups:      q.groups.clone()
		havings:     q.havings.clone()
		orders:      q.orders.clone()
		unions:      q.unions.clone()
		max_rows:    q.max_rows
		skip:        q.skip
		per:         q.per
		lock:        q.lock
		wait:        q.wait
		keys:        q.keys.clone()
		on:          q.on
		problem:     q.problem
		frame:       q.frame
	}
}

// fresh begins the query a group or a join's function adds conditions to.
fn (q &Query) fresh() Query {
	return Query{
		from: q.from
	}
}

fn (q &Query) add(c Cond) Query {
	mut f := q.fork()
	f.wheres << c
	return f
}

// custom adds a condition that is written when the query runs.
fn (q &Query) custom(boolean string, build Build) Query {
	return q.add(Cond{
		kind:    .custom
		boolean: boolean
		build:   build
	})
}

// fail keeps a clause's mistake, which the query reports when it runs.
pub fn (q &Query) fail(problem string) Query {
	mut f := q.fork()
	if f.problem == '' {
		f.problem = problem
	}
	return f
}

// checked reports the first mistake of an operator, if it has one.
fn (q &Query) checked(op string) ?Query {
	operator(op) or { return q.fail(err.msg()) }
	return none
}

// connection runs the query on a named connection.
pub fn (q Query) connection(name string) Query {
	mut f := q.fork()
	f.on = name
	return f
}

// select names the columns to read, each of which may have an alias:
// q.select('o.id', 'u.email', 'r.amount as refunded'). A column may reach
// into a JSON document: q.select('options->theme as theme').
pub fn (q Query) select(columns ...string) Query {
	mut f := q.fork()
	for column in columns {
		f.picks << Pick{
			column: column
		}
	}
	return f
}

// reselect replaces the columns the query reads.
pub fn (q Query) reselect(columns ...string) Query {
	mut f := q.fork()
	f.picks = []Pick{}
	return f.select(...columns)
}

// select_raw adds a column written in SQL: q.select_raw('count(*) as total').
pub fn (q Query) select_raw(expr string, args ...Value) Query {
	mut f := q.fork()
	f.picks << Pick{
		build: fixed(expr, args.clone())
	}
	return f
}

// select_sub adds a column that a subquery computes for each row:
//
//	latest := db.table('posts').select('created_at').where_column('posts.user_id', '=', 'users.id').order_by_desc('created_at').limit(1)
//	users := db.table('users').select('users.*').select_sub(latest, 'last_post_at')
pub fn (q Query) select_sub(sub Query, alias string) Query {
	mut f := q.fork()
	f.picks << Pick{
		build: subquery(sub, alias)
	}
	return f
}

// subquery writes a query in parentheses under an alias.
fn subquery(sub Query, alias string) Build {
	return fn [sub, alias] (dialect Dialect) !Expr {
		stmt, args := sub.select_sql(dialect)!
		return Expr{
			sql:  '(${stmt}) as ${quote_part(dialect, alias)}'
			args: args
		}
	}
}

// distinct drops rows that repeat.
pub fn (q Query) distinct() Query {
	mut f := q.fork()
	f.is_distinct = true
	return f
}

fn (q &Query) compare(boolean string, column string, op string, value Value) Query {
	if failed := q.checked(op) {
		return failed
	}
	return q.add(Cond{
		kind:    .basic
		boolean: boolean
		column:  column
		op:      op
		values:  [value]
	})
}

// where keeps rows whose column compares to a value with an operator:
// =, <>, !=, <, <=, >, >=, like, or not like. The value is always bound, so
// a string there is never read as SQL. Comparing with db.null writes
// `is null`. The value may be db.raw or a subquery, and the column may
// reach into a JSON document: q.where('options->language', '=', 'en').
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
	if failed := q.checked(op) {
		return failed
	}
	return q.add(Cond{
		kind:    .column
		boolean: boolean
		column:  first
		op:      op
		second:  second
	})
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

fn (q &Query) in_sub(column string, word string, sub Query) Query {
	return q.custom('and', fn [column, word, sub] (dialect Dialect) !Expr {
		left := column_sql(dialect, column)!
		right := operand(dialect, Value(sub))!
		return Expr{
			sql:  '${left} ${word} ${right.sql}'
			args: right.args
		}
	})
}

// where_in_sub keeps rows whose column is among the values a subquery
// reads:
//
//	active := db.table('sessions').select('user_id').where_gt('seen_at', since)
//	users := db.table('users').where_in_sub('id', active)
pub fn (q Query) where_in_sub(column string, sub Query) Query {
	return q.in_sub(column, 'in', sub)
}

// where_not_in_sub keeps rows whose column is not among the values a
// subquery reads.
pub fn (q Query) where_not_in_sub(column string, sub Query) Query {
	return q.in_sub(column, 'not in', sub)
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
	built := build(q.fresh())
	if built.problem != '' {
		return q.fail(built.problem)
	}
	if built.wheres.len == 0 {
		return *q
	}
	return q.add(Cond{
		kind:     .group
		boolean:  boolean
		children: built.wheres
	})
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

// scope applies a function's clauses, keeping its conditions apart from
// the query's own: the conditions the function adds go in parentheses,
// and so do the query's earlier conditions when they hold an `or`, so an
// `or` on one side can never widen the other.
//
//	fn published(q db.Query) db.Query {
//		return q.where_not_null('published_at').or_where_eq('pinned', true)
//	}
//
//	posts := db.table('posts').where_eq('user_id', id).scope(published)
//
// reads `where "user_id" = ? and ("published_at" is not null or "pinned" = ?)`.
// The function may add any clause; only its conditions are grouped.
pub fn (q Query) scope(apply fn (q Query) Query) Query {
	parent_floor := if q.frame != unsafe { nil } { q.frame.floor } else { 0 }
	mut before := q.wheres.clone()
	segment := before[parent_floor..].clone()
	if segment.len > 1 && segment[1..].any(it.boolean == 'or') {
		before = before[..parent_floor].clone()
		before << Cond{
			kind:     .group
			children: segment
		}
	}
	frame := &ScopeFrame{
		floor: before.len
	}
	mut base := q.fork()
	base.wheres = before.clone()
	base.frame = frame
	scoped := apply(base)
	if q.problem != '' {
		return q
	}
	if scoped.problem != '' {
		return scoped
	}
	mut added := scoped.wheres.clone()
	if voidptr(scoped.frame) == voidptr(frame) {
		added = scoped.wheres[frame.floor..].clone()
	}
	mut f := scoped.fork()
	f.frame = q.frame
	if added.len == 0 {
		f.wheres = q.wheres.clone()
		return f
	}
	f.wheres = before.clone()
	f.wheres << Cond{
		kind:     .group
		children: added
	}
	return f
}

// grouped wraps the conditions so far in parentheses, so that a condition
// added next applies to all of them, whatever `or` they hold.
fn (q &Query) grouped() Query {
	if q.wheres.len < 2 {
		return *q
	}
	mut f := q.fork()
	f.wheres = [
		Cond{
			kind:     .group
			children: q.wheres.clone()
		},
	]
	return f
}

// when applies a function's clauses only when a condition is true, such as
// a filter the request may leave out.
pub fn (q Query) when(condition bool, apply fn (q Query) Query) Query {
	return if condition { apply(q) } else { q }
}

fn (q &Query) join_with(kind string, table_name string, sub []Query, on fn (q Query) Query) Query {
	inner := on(q.fresh())
	if inner.problem != '' {
		return q.fail(inner.problem)
	}
	if inner.wheres.len == 0 {
		return q.fail('db: a ${kind} join needs a condition: add one in the function, or use cross_join')
	}
	mut f := q.fork()
	f.joins << Join{
		kind:  kind
		table: table_name
		conds: inner.wheres
		sub:   sub
	}
	return f
}

fn on_columns(first string, op string, second string) fn (q Query) Query {
	return fn [first, op, second] (q Query) Query {
		return q.where_column(first, op, second)
	}
}

// join joins another table, which may have an alias, where two columns
// compare: q.join('users as u', 'u.id', '=', 'o.user_id').
pub fn (q Query) join(table_name string, first string, op string, second string) Query {
	return q.join_with('inner', table_name, []Query{}, on_columns(first, op, second))
}

// left_join keeps the rows that have no match; read its columns into
// optional fields.
pub fn (q Query) left_join(table_name string, first string, op string, second string) Query {
	return q.join_with('left', table_name, []Query{}, on_columns(first, op, second))
}

pub fn (q Query) right_join(table_name string, first string, op string, second string) Query {
	return q.join_with('right', table_name, []Query{}, on_columns(first, op, second))
}

// cross_join pairs every row with every row of another table.
pub fn (q Query) cross_join(table_name string) Query {
	mut f := q.fork()
	f.joins << Join{
		kind:  'cross'
		table: table_name
	}
	return f
}

// join_on joins another table on the conditions a function adds, when
// one comparison of two columns isn't enough:
//
//	q.join_on('contacts', fn (j db.Query) db.Query {
//		return j.where_column('users.id', '=', 'contacts.user_id').where_gt('contacts.user_id', 5)
//	})
pub fn (q Query) join_on(table_name string, on fn (q Query) Query) Query {
	return q.join_with('inner', table_name, []Query{}, on)
}

pub fn (q Query) left_join_on(table_name string, on fn (q Query) Query) Query {
	return q.join_with('left', table_name, []Query{}, on)
}

pub fn (q Query) right_join_on(table_name string, on fn (q Query) Query) Query {
	return q.join_with('right', table_name, []Query{}, on)
}

// join_sub joins a subquery's rows under an alias:
//
//	latest := db.table('posts').select('user_id').select_raw('max(created_at) as last_post_at').group_by('user_id')
//	users := db.table('users').join_sub(latest, 'latest', 'users.id', '=', 'latest.user_id')
pub fn (q Query) join_sub(sub Query, alias string, first string, op string, second string) Query {
	return q.join_with('inner', alias, [sub], on_columns(first, op, second))
}

pub fn (q Query) left_join_sub(sub Query, alias string, first string, op string, second string) Query {
	return q.join_with('left', alias, [sub], on_columns(first, op, second))
}

// joined returns the tables the query joins. A subquery has no table.
fn (q &Query) joined() []string {
	return q.joins.map(if it.sub.len > 0 { '' } else { it.table })
}

fn (q &Query) ordered(o Order) Query {
	mut f := q.fork()
	f.orders << o
	return f
}

// order_by sorts by a column, smallest first. Chain it to sort by more.
// The column may reach into a JSON document.
pub fn (q Query) order_by(column string) Query {
	return q.ordered(Order{
		column: column
	})
}

pub fn (q Query) order_by_desc(column string) Query {
	return q.ordered(Order{
		column: column
		desc:   true
	})
}

// Direction is the way a column sorts.
pub enum Direction {
	asc
	desc
}

// DirectionError is a sort direction that is neither asc nor desc. Passed
// to web.fail, it answers with a 400.
pub struct DirectionError {
	Error
pub:
	input string
}

pub fn (e DirectionError) msg() string {
	return 'db: the sort direction must be asc or desc, but it was "${e.input}"'
}

pub fn (e DirectionError) code() int {
	return 400
}

// parse_direction reads a sort direction from input, such as a query
// string: asc or desc, in any case. Anything else is a DirectionError.
pub fn parse_direction(input string) !Direction {
	return match input.to_lower() {
		'asc' {
			Direction.asc
		}
		'desc' {
			Direction.desc
		}
		else {
			DirectionError{
				input: input
			}
		}
	}
}

// order_by_direction sorts by a column in a direction read from input:
//
//	direction := db.parse_direction(r.query('direction') or { 'asc' })!
//	q.order_by_direction('created_at', direction)
//
// The column is quoted, but not checked: compare it with the columns you
// allow before you sort by a name from the request.
pub fn (q Query) order_by_direction(column string, direction Direction) Query {
	return q.ordered(Order{
		column: column
		desc:   direction == .desc
	})
}

// in_order_of sorts the rows by the place of a column's value in a list:
// q.in_order_of('status', 'draft', 'review', 'published'). Rows with any
// other value come last.
pub fn (q Query) in_order_of(column string, values ...Value) Query {
	if values.len == 0 {
		return q
	}
	listed := values.clone()
	return q.ordered(Order{
		build: fn [column, listed] (dialect Dialect) !Expr {
			left, bound := compared(dialect, column, listed)!
			mut text := 'case'
			mut args := []Value{}
			for i, value in bound {
				if value is Null {
					text += ' when ${left} is null then ${i}'
					continue
				}
				right := operand(dialect, value)!
				text += ' when ${left} = ${right.sql} then ${i}'
				args << right.args
			}
			text += ' else ${listed.len} end'
			return Expr{
				sql:  text
				args: args
			}
		}
	})
}

// order_by_sub sorts by the value a subquery computes for each row,
// smallest first.
pub fn (q Query) order_by_sub(sub Query) Query {
	return q.sub_order(sub, false)
}

pub fn (q Query) order_by_sub_desc(sub Query) Query {
	return q.sub_order(sub, true)
}

fn (q &Query) sub_order(sub Query, desc bool) Query {
	return q.ordered(Order{
		desc:  desc
		build: fn [sub, desc] (dialect Dialect) !Expr {
			stmt, args := sub.select_sql(dialect)!
			return Expr{
				sql:  '(${stmt})' + direction_sql(desc)
				args: args
			}
		}
	})
}

// order_by_raw sorts by an expression written in SQL:
// q.order_by_raw('updated_at - created_at desc'). Never put user input in
// expr.
pub fn (q Query) order_by_raw(expr string, args ...Value) Query {
	return q.ordered(Order{
		build: fixed(expr, args.clone())
	})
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
	return q.ordered(Order{
		build: fn (dialect Dialect) !Expr {
			return Expr{
				sql: if dialect in [.mysql, .mariadb] { 'rand()' } else { 'random()' }
			}
		}
	})
}

// reorder drops the orderings so far, for a query reused elsewhere.
pub fn (q Query) reorder() Query {
	mut f := q.fork()
	f.orders = []Order{}
	return f
}

// group_by groups the rows by columns, for aggregates of each group.
pub fn (q Query) group_by(columns ...string) Query {
	mut f := q.fork()
	f.groups << columns
	return f
}

fn (q &Query) having_cond(boolean string, column string, op string, value Value) Query {
	checked := operator(op) or { return q.fail(err.msg()) }
	mut f := q.fork()
	f.havings << Cond{
		kind:    .custom
		boolean: boolean
		build:   fn [column, checked, value] (dialect Dialect) !Expr {
			left := aggregated(dialect, column)!
			return comparison(dialect, Expr{ sql: left }, checked, value)
		}
	}
	return f
}

// having filters groups by a grouped column, or by an aggregate of a
// column: q.group_by('user_id').having('count(*)', '>', 5). The aggregate
// is count, sum, avg, min or max of a column, or count(*), and the column
// in it is quoted.
pub fn (q Query) having(column string, op string, value Value) Query {
	return q.having_cond('and', column, op, value)
}

pub fn (q Query) or_having(column string, op string, value Value) Query {
	return q.having_cond('or', column, op, value)
}

// having_raw filters groups by a condition written in SQL:
// q.group_by('user_id').having_raw('sum(total) > ?', 100).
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

// for_page keeps the rows of one page: q.for_page(3, 15) skips 30 rows
// and keeps 15. Pages count from 1.
pub fn (q Query) for_page(page int, per_page int) Query {
	number := if page < 1 { 1 } else { page }
	size := if per_page < 0 { 0 } else { per_page }
	return q.offset((number - 1) * size).limit(per_page)
}

// limit_per applies the query's limit and offset to each group of rows
// that share a column's value, in the query's order: the three newest
// posts of each user are
//
//	db.table('posts').order_by_desc('created_at').limit(3).limit_per('user_id')
pub fn (q Query) limit_per(column string) Query {
	mut f := q.fork()
	f.per = column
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

fn (q &Query) waiting(wait string) Query {
	mut f := q.fork()
	f.wait = wait
	if f.lock == '' {
		f.lock = 'update'
	}
	return f
}

// skip_locked makes a locking query pass over the rows another
// transaction has locked, as workers that share a queue do. It locks for
// update unless the query already has a lock. SQLite has no row locks,
// and ignores it.
pub fn (q Query) skip_locked() Query {
	return q.waiting('skip locked')
}

// no_wait makes a locking query fail at once when another transaction
// has locked one of its rows, in place of waiting: db.failure_of(err) is
// then .lock_timeout.
pub fn (q Query) no_wait() Query {
	return q.waiting('nowait')
}

fn (q &Query) united(other Query, all bool) Query {
	mut f := q.fork()
	f.unions << UnionPart{
		query: other
		all:   all
	}
	return f
}

// union adds another query's rows and drops the rows that repeat. Both
// queries select the same number of columns. The first query's order,
// limit and offset apply to the combined rows.
pub fn (q Query) union(other Query) Query {
	return q.united(other, false)
}

// union_all adds another query's rows and keeps the rows that repeat.
pub fn (q Query) union_all(other Query) Query {
	return q.united(other, true)
}

// to_sql returns the select statement and its values for a dialect, to
// see what a query will run. A time read from the application's clock,
// as where_past compares with, is the computer's time here.
pub fn (q Query) to_sql(dialect Dialect) !(string, []Value) {
	stmt, args := q.select_sql(dialect)!
	final, bound := prepare(dialect, stmt, args)!
	return final, settle(context.background(), bound, 6, fn () time.Time {
		return time.utc()
	})!
}
