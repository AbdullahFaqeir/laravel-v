module model

import context
import laravel.db
import laravel.pagination

// Builder is a query for models of one type. It has the query builder's
// clauses, and its reads return models:
//
//	posts := model.query[Post]().where_not_null('published_at').latest('published_at').limit(10).get(r)!
//
// A clause checks the column it names against the model, so a misspelt
// name fails when the query runs, with the model's columns in the error,
// and it writes the column with its table, so it stays unambiguous after
// a join.
@[heap]
pub struct Builder[T] {
mut:
	q db.Query
	// unioned says the query has a union, whose order names the columns
	// without the table.
	unioned bool
	// loading is what a read loads into the models it returns.
	loading Loading
}

// query starts a query for models of type T.
pub fn query[T]() Builder[T] {
	table := table_of[T]()
	b := Builder[T]{
		q: db.table(table).select(table + '.*')
	}
	// A mistake in the model's relationships is the query's to report.
	s := schema_of[T]() or { return b.failed(err.msg()) }
	if s.holder != '' {
		return b.failed('model: ${s.holder} holds a ${s.name} with its join row, so it\'s read through the relationship that joins them, with model.related[${s.holder}, ...] or with')
	}
	return b
}

// using returns the builder with another query in place of its own.
fn (b Builder[T]) using(q db.Query) Builder[T] {
	return Builder[T]{
		q:       q
		unioned: b.unioned
		loading: b.loading
	}
}

// source says where the query's rows come from, for reading them.
fn (b Builder[T]) source() db.Source {
	return b.q.origin()
}

// failed returns the builder with a mistake that its query reports when
// it runs.
fn (b Builder[T]) failed(problem string) Builder[T] {
	return b.using(b.q.fail(problem))
}

// Checked is a column that a clause named, with its table, and the
// mistake in the name, if there is one.
struct Checked {
	name    string
	problem string
}

// column checks a column that a clause names and writes it with the
// table. A column of another table, such as users.name, is left as it is.
// A JSON path, as in options->language, is checked by its column.
fn column_of[T](column string) Checked {
	base := column.all_before('->')
	path := if column.contains('->') { '->' + column.all_after('->') } else { '' }
	table := table_of[T]()
	trimmed := base.trim_space()
	mut name := trimmed
	if trimmed.contains('.') {
		if trimmed.all_before('.') != table {
			return Checked{
				name: base + path
			}
		}
		name = trimmed.all_after('.')
	}
	columns := columns_of[T]()
	if name !in columns {
		return Checked{
			name:    column
			problem: 'model: ${name_of[T]()} has no column "${name}": its columns are ${columns.join(', ')}'
		}
	}
	return Checked{
		name: table + '.' + name + path
	}
}

// checked returns the builder with a query, or with the mistake of one of
// the columns the clause named, which the query reports when it runs.
//
// No method of Builder takes a variable number of arguments: V 0.5.2
// refuses a call chained after such a method of a generic struct, as in
// group_by('status').get(r), so these methods take lists.
fn (b Builder[T]) checked(q db.Query, columns []Checked) Builder[T] {
	for column in columns {
		if column.problem != '' {
			return b.using(q.fail(column.problem))
		}
	}
	return b.using(q)
}

// order_column is a column to order by: without the table in a union,
// whose order names the columns of its result.
fn (b Builder[T]) order_column(column string) Checked {
	checked := column_of[T](column)
	if !b.unioned {
		return checked
	}
	return Checked{
		name:    checked.name.trim_string_left(table_of[T]() + '.')
		problem: checked.problem
	}
}

// to_query returns the query builder's query, for a read that returns
// something other than models: pluck, value, sum, avg, min and max take
// the type they return, which a method of Builder can't.
//
//	titles := model.query[Post]().order_by('title').to_query().pluck[string](r, 'title')!
pub fn (b Builder[T]) to_query() db.Query {
	return b.q
}

// column returns a read of one column of the matching models, checked and
// written with the table as a clause's column is, for the reads whose type
// a method of Builder can't take:
//
//	votes := model.query[Post]().where_eq('user_id', user.id).column('votes').sum[i64](r)!
//	titles := model.query[Post]().order_by('title').column('title').pluck[string](r)!
pub fn (b Builder[T]) column(name string) ColumnRead {
	checked := column_of[T](name)
	return ColumnRead{
		q:    if checked.problem != '' { b.q.fail(checked.problem) } else { b.q }
		name: checked.name
	}
}

// ColumnRead reads one column of a model query's rows: see Builder.column.
pub struct ColumnRead {
	q    db.Query
	name string
}

// sum returns the column's total, 0 when no model matches.
pub fn (c ColumnRead) sum[V](ctx context.Context) !V {
	return c.q.sum[V](ctx, c.name)
}

// avg returns the column's average. No matching model reads NULL, which
// only a db.Value holds.
pub fn (c ColumnRead) avg[V](ctx context.Context) !V {
	return c.q.avg[V](ctx, c.name)
}

// min returns the column's smallest value: see avg.
pub fn (c ColumnRead) min[V](ctx context.Context) !V {
	return c.q.min[V](ctx, c.name)
}

// max returns the column's largest value: see avg.
pub fn (c ColumnRead) max[V](ctx context.Context) !V {
	return c.q.max[V](ctx, c.name)
}

// value returns the column of the first matching model, or a
// db.NotFoundError when none matches.
pub fn (c ColumnRead) value[V](ctx context.Context) !V {
	return c.q.value[V](ctx, c.name)
}

// pluck returns the column of every matching model.
pub fn (c ColumnRead) pluck[V](ctx context.Context) ![]V {
	return c.q.pluck[V](ctx, c.name)
}

// select returns a query of the columns named, in place of the model's
// own, for a read of rows that aren't whole models.
pub fn (b Builder[T]) select(columns []string) db.Query {
	table := table_of[T]()
	mut names := []string{}
	mut q := b.q
	for column in columns {
		checked := column_of[T](column)
		if checked.problem != '' {
			q = q.fail(checked.problem)
		}
		names << if b.unioned { checked.name.trim_string_left(table + '.') } else { checked.name }
	}
	if !b.unioned {
		return q.reselect(...names)
	}
	return db.table_sub(q, 'laravel_union').select(...names)
}

// to_sql returns the query's SQL and the values it binds, on a dialect.
pub fn (b Builder[T]) to_sql(dialect db.Dialect) !(string, []db.Value) {
	return b.q.to_sql(dialect)
}

// when applies a function's clauses only when a condition holds.
pub fn (b Builder[T]) when(condition bool, apply fn (Builder[T]) Builder[T]) Builder[T] {
	if !condition {
		return b
	}
	return apply(b)
}

// scope applies a function of your own that adds clauses, so a condition
// has one name wherever it is used: model.query[Post]().scope(published).
// The conditions it adds go in parentheses, so an `or` among them can't
// widen the query's other conditions.
pub fn (b Builder[T]) scope(apply fn (Builder[T]) Builder[T]) Builder[T] {
	unioned := b.unioned
	loading := b.loading
	// The scope's builder keeps what else it adds, such as eager loads,
	// as the Go port's Scope does.
	mut held := &ScopedState{
		unioned: unioned
		loading: loading
	}
	q := b.q.scope(fn [apply, unioned, loading, mut held] [T](q db.Query) db.Query {
		scoped := apply(Builder[T]{
			q:       q
			unioned: unioned
			loading: loading
		})
		held.unioned = scoped.unioned
		held.loading = scoped.loading
		return scoped.q
	})
	return Builder[T]{
		q:       q
		unioned: held.unioned
		loading: held.loading
	}
}

// ScopedState is what a scope's builder holds besides its query.
@[heap]
struct ScopedState {
mut:
	unioned bool
	loading Loading
}

// where_group puts the conditions a function adds in parentheses.
pub fn (b Builder[T]) where_group(group fn (Builder[T]) Builder[T]) Builder[T] {
	return b.using(b.q.where_group(inner(b, group)))
}

pub fn (b Builder[T]) or_where_group(group fn (Builder[T]) Builder[T]) Builder[T] {
	return b.using(b.q.or_where_group(inner(b, group)))
}

fn inner[T](b Builder[T], group fn (Builder[T]) Builder[T]) fn (db.Query) db.Query {
	unioned := b.unioned
	return fn [group, unioned] [T](q db.Query) db.Query {
		return group(Builder[T]{
			q:       q
			unioned: unioned
		}).q
	}
}

// union adds the rows of another query of the same model.
pub fn (b Builder[T]) union(other Builder[T]) Builder[T] {
	return Builder[T]{
		q:       b.q.union(other.q)
		unioned: true
		loading: b.loading
	}
}

pub fn (b Builder[T]) union_all(other Builder[T]) Builder[T] {
	return Builder[T]{
		q:       b.q.union_all(other.q)
		unioned: true
		loading: b.loading
	}
}

pub fn (b Builder[T]) where_full_text(search db.FullText) Builder[T] {
	found, problem := search_of[T](search)
	return b.checked(b.q.where_full_text(found), [problem])
}

pub fn (b Builder[T]) order_by_relevance(search db.FullText) Builder[T] {
	found, problem := search_of[T](search)
	return b.checked(b.q.order_by_relevance(found), [problem])
}

// search_of checks and qualifies the columns of a full-text search.
fn search_of[T](search db.FullText) (db.FullText, Checked) {
	mut columns := []string{}
	mut problem := Checked{}
	for column in search.columns {
		checked := column_of[T](column)
		if checked.problem != '' && problem.problem == '' {
			problem = checked
		}
		columns << checked.name
	}
	return db.FullText{
		...search
		columns: columns
	}, problem
}

pub fn (b Builder[T]) group_by(columns []string) Builder[T] {
	mut names := []string{}
	mut q := b.q
	for column in columns {
		checked := column_of[T](column)
		if checked.problem != '' {
			q = q.fail(checked.problem)
		}
		names << checked.name
	}
	return b.using(q.group_by(...names))
}

pub fn (b Builder[T]) where_in(column string, values []db.Value) Builder[T] {
	c := column_of[T](column)
	return b.checked(b.q.where_in[db.Value](c.name, values), [c])
}

pub fn (b Builder[T]) where_not_in(column string, values []db.Value) Builder[T] {
	c := column_of[T](column)
	return b.checked(b.q.where_not_in[db.Value](c.name, values), [c])
}

// where_in_sub keeps the rows whose column is among a query's results.
pub fn (b Builder[T]) where_in_sub(column string, sub db.Query) Builder[T] {
	c := column_of[T](column)
	return b.checked(b.q.where_in_sub(c.name, sub), [c])
}

pub fn (b Builder[T]) where_not_in_sub(column string, sub db.Query) Builder[T] {
	c := column_of[T](column)
	return b.checked(b.q.where_not_in_sub(c.name, sub), [c])
}

// in_order_of orders the rows by where their column's value is in a list.
pub fn (b Builder[T]) in_order_of(column string, values []db.Value) Builder[T] {
	c := b.order_column(column)
	return b.checked(b.q.in_order_of(c.name, ...values), [c])
}

// where_raw adds a condition written in SQL, with the list of the values
// it binds: where_raw('votes > ? and votes < ?', [10, 100]).
pub fn (b Builder[T]) where_raw(expr string, args []db.Value) Builder[T] {
	return b.using(b.q.where_raw(expr, ...args))
}

pub fn (b Builder[T]) or_where_raw(expr string, args []db.Value) Builder[T] {
	return b.using(b.q.or_where_raw(expr, ...args))
}

pub fn (b Builder[T]) having_raw(expr string, args []db.Value) Builder[T] {
	return b.using(b.q.having_raw(expr, ...args))
}

pub fn (b Builder[T]) order_by_raw(expr string, args []db.Value) Builder[T] {
	return b.using(b.q.order_by_raw(expr, ...args))
}

// where adds a condition on a column: where('votes', '>', 100).
pub fn (b Builder[T]) where(column string, op string, value db.Value) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.where(c_column.name, op, value), [c_column])
}

pub fn (b Builder[T]) or_where(column string, op string, value db.Value) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.or_where(c_column.name, op, value), [c_column])
}

pub fn (b Builder[T]) where_eq(column string, value db.Value) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.where_eq(c_column.name, value), [c_column])
}

pub fn (b Builder[T]) where_ne(column string, value db.Value) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.where_ne(c_column.name, value), [c_column])
}

pub fn (b Builder[T]) where_gt(column string, value db.Value) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.where_gt(c_column.name, value), [c_column])
}

pub fn (b Builder[T]) where_ge(column string, value db.Value) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.where_ge(c_column.name, value), [c_column])
}

pub fn (b Builder[T]) where_lt(column string, value db.Value) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.where_lt(c_column.name, value), [c_column])
}

pub fn (b Builder[T]) where_le(column string, value db.Value) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.where_le(c_column.name, value), [c_column])
}

pub fn (b Builder[T]) or_where_eq(column string, value db.Value) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.or_where_eq(c_column.name, value), [c_column])
}

pub fn (b Builder[T]) or_where_ne(column string, value db.Value) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.or_where_ne(c_column.name, value), [c_column])
}

pub fn (b Builder[T]) or_where_gt(column string, value db.Value) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.or_where_gt(c_column.name, value), [c_column])
}

pub fn (b Builder[T]) or_where_ge(column string, value db.Value) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.or_where_ge(c_column.name, value), [c_column])
}

pub fn (b Builder[T]) or_where_lt(column string, value db.Value) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.or_where_lt(c_column.name, value), [c_column])
}

pub fn (b Builder[T]) or_where_le(column string, value db.Value) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.or_where_le(c_column.name, value), [c_column])
}

pub fn (b Builder[T]) where_distinct_from(column string, value db.Value) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.where_distinct_from(c_column.name, value), [c_column])
}

pub fn (b Builder[T]) where_not_distinct_from(column string, value db.Value) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.where_not_distinct_from(c_column.name, value), [c_column])
}

pub fn (b Builder[T]) where_json_contains(column string, value db.Value) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.where_json_contains(c_column.name, value), [c_column])
}

pub fn (b Builder[T]) where_json_doesnt_contain(column string, value db.Value) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.where_json_doesnt_contain(c_column.name, value), [c_column])
}

pub fn (b Builder[T]) where_null(column string) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.where_null(c_column.name), [c_column])
}

pub fn (b Builder[T]) where_not_null(column string) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.where_not_null(c_column.name), [c_column])
}

pub fn (b Builder[T]) or_where_null(column string) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.or_where_null(c_column.name), [c_column])
}

pub fn (b Builder[T]) or_where_not_null(column string) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.or_where_not_null(c_column.name), [c_column])
}

pub fn (b Builder[T]) where_past(column string) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.where_past(c_column.name), [c_column])
}

pub fn (b Builder[T]) where_future(column string) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.where_future(c_column.name), [c_column])
}

pub fn (b Builder[T]) where_now_or_past(column string) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.where_now_or_past(c_column.name), [c_column])
}

pub fn (b Builder[T]) where_now_or_future(column string) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.where_now_or_future(c_column.name), [c_column])
}

pub fn (b Builder[T]) where_today(column string) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.where_today(c_column.name), [c_column])
}

pub fn (b Builder[T]) where_before_today(column string) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.where_before_today(c_column.name), [c_column])
}

pub fn (b Builder[T]) where_after_today(column string) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.where_after_today(c_column.name), [c_column])
}

pub fn (b Builder[T]) where_today_or_before(column string) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.where_today_or_before(c_column.name), [c_column])
}

pub fn (b Builder[T]) where_today_or_after(column string) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.where_today_or_after(c_column.name), [c_column])
}

pub fn (b Builder[T]) where_json_contains_key(column string) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.where_json_contains_key(c_column.name), [c_column])
}

pub fn (b Builder[T]) where_json_doesnt_contain_key(column string) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.where_json_doesnt_contain_key(c_column.name), [c_column])
}

pub fn (b Builder[T]) limit_per(column string) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.limit_per(c_column.name), [c_column])
}

pub fn (b Builder[T]) where_between(column string, low db.Value, high db.Value) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.where_between(c_column.name, low, high), [c_column])
}

pub fn (b Builder[T]) where_not_between(column string, low db.Value, high db.Value) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.where_not_between(c_column.name, low, high), [c_column])
}

pub fn (b Builder[T]) where_column(first string, op string, second string) Builder[T] {
	c_first := column_of[T](first)
	c_second := column_of[T](second)
	return b.checked(b.q.where_column(c_first.name, op, c_second.name), [c_first, c_second])
}

pub fn (b Builder[T]) or_where_column(first string, op string, second string) Builder[T] {
	c_first := column_of[T](first)
	c_second := column_of[T](second)
	return b.checked(b.q.or_where_column(c_first.name, op, c_second.name), [c_first, c_second])
}

pub fn (b Builder[T]) where_date(column string, op string, value db.Value) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.where_date(c_column.name, op, value), [c_column])
}

pub fn (b Builder[T]) where_time(column string, op string, value db.Value) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.where_time(c_column.name, op, value), [c_column])
}

pub fn (b Builder[T]) where_year(column string, op string, year int) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.where_year(c_column.name, op, year), [c_column])
}

pub fn (b Builder[T]) where_month(column string, op string, month int) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.where_month(c_column.name, op, month), [c_column])
}

pub fn (b Builder[T]) where_day(column string, op string, day int) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.where_day(c_column.name, op, day), [c_column])
}

pub fn (b Builder[T]) where_json_length(column string, op string, length int) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.where_json_length(c_column.name, op, length), [c_column])
}

pub fn (b Builder[T]) where_like(column string, pattern string, case_sensitive bool) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.where_like(c_column.name, pattern, case_sensitive), [c_column])
}

pub fn (b Builder[T]) where_not_like(column string, pattern string, case_sensitive bool) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.where_not_like(c_column.name, pattern, case_sensitive), [c_column])
}

pub fn (b Builder[T]) or_where_like(column string, pattern string, case_sensitive bool) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.or_where_like(c_column.name, pattern, case_sensitive), [c_column])
}

pub fn (b Builder[T]) or_where_not_like(column string, pattern string, case_sensitive bool) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.or_where_not_like(c_column.name, pattern, case_sensitive), [c_column])
}

pub fn (b Builder[T]) where_vector_similar_to(column string, embedding []f32, min_similarity f64) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.where_vector_similar_to(c_column.name, embedding, min_similarity), [c_column])
}

pub fn (b Builder[T]) order_by_vector_distance(column string, embedding []f32) Builder[T] {
	c_column := column_of[T](column)
	return b.checked(b.q.order_by_vector_distance(c_column.name, embedding), [c_column])
}

pub fn (b Builder[T]) join(table_name string, first string, op string, second string) Builder[T] {
	c_first := column_of[T](first)
	c_second := column_of[T](second)
	return b.checked(b.q.join(table_name, c_first.name, op, c_second.name), [c_first, c_second])
}

pub fn (b Builder[T]) left_join(table_name string, first string, op string, second string) Builder[T] {
	c_first := column_of[T](first)
	c_second := column_of[T](second)
	return b.checked(b.q.left_join(table_name, c_first.name, op, c_second.name), [
		c_first,
		c_second,
	])
}

pub fn (b Builder[T]) right_join(table_name string, first string, op string, second string) Builder[T] {
	c_first := column_of[T](first)
	c_second := column_of[T](second)
	return b.checked(b.q.right_join(table_name, c_first.name, op, c_second.name), [
		c_first,
		c_second,
	])
}

pub fn (b Builder[T]) cross_join(table_name string) Builder[T] {
	return b.using(b.q.cross_join(table_name))
}

pub fn (b Builder[T]) join_on(table_name string, on fn (q db.Query) db.Query) Builder[T] {
	return b.using(b.q.join_on(table_name, on))
}

pub fn (b Builder[T]) left_join_on(table_name string, on fn (q db.Query) db.Query) Builder[T] {
	return b.using(b.q.left_join_on(table_name, on))
}

pub fn (b Builder[T]) right_join_on(table_name string, on fn (q db.Query) db.Query) Builder[T] {
	return b.using(b.q.right_join_on(table_name, on))
}

pub fn (b Builder[T]) where_exists(sub db.Query) Builder[T] {
	return b.using(b.q.where_exists(sub))
}

pub fn (b Builder[T]) where_not_exists(sub db.Query) Builder[T] {
	return b.using(b.q.where_not_exists(sub))
}

pub fn (b Builder[T]) order_by_sub(sub db.Query) Builder[T] {
	return b.using(b.q.order_by_sub(sub))
}

pub fn (b Builder[T]) order_by_sub_desc(sub db.Query) Builder[T] {
	return b.using(b.q.order_by_sub_desc(sub))
}

pub fn (b Builder[T]) where_sub(sub db.Query, op string, value db.Value) Builder[T] {
	return b.using(b.q.where_sub(sub, op, value))
}

pub fn (b Builder[T]) having(column string, op string, value db.Value) Builder[T] {
	return b.using(b.q.having(column, op, value))
}

pub fn (b Builder[T]) or_having(column string, op string, value db.Value) Builder[T] {
	return b.using(b.q.or_having(column, op, value))
}

pub fn (b Builder[T]) order_by(column string) Builder[T] {
	c_column := b.order_column(column)
	return b.checked(b.q.order_by(c_column.name), [c_column])
}

pub fn (b Builder[T]) order_by_desc(column string) Builder[T] {
	c_column := b.order_column(column)
	return b.checked(b.q.order_by_desc(c_column.name), [c_column])
}

pub fn (b Builder[T]) latest(column string) Builder[T] {
	c_column := b.order_column(column)
	return b.checked(b.q.latest(c_column.name), [c_column])
}

pub fn (b Builder[T]) oldest(column string) Builder[T] {
	c_column := b.order_column(column)
	return b.checked(b.q.oldest(c_column.name), [c_column])
}

pub fn (b Builder[T]) order_by_direction(column string, direction db.Direction) Builder[T] {
	c_column := b.order_column(column)
	return b.checked(b.q.order_by_direction(c_column.name, direction), [c_column])
}

pub fn (b Builder[T]) distinct() Builder[T] {
	return b.using(b.q.distinct())
}

pub fn (b Builder[T]) in_random_order() Builder[T] {
	return b.using(b.q.in_random_order())
}

pub fn (b Builder[T]) reorder() Builder[T] {
	return b.using(b.q.reorder())
}

pub fn (b Builder[T]) lock_for_update() Builder[T] {
	return b.using(b.q.lock_for_update())
}

pub fn (b Builder[T]) shared_lock() Builder[T] {
	return b.using(b.q.shared_lock())
}

pub fn (b Builder[T]) skip_locked() Builder[T] {
	return b.using(b.q.skip_locked())
}

pub fn (b Builder[T]) no_wait() Builder[T] {
	return b.using(b.q.no_wait())
}

pub fn (b Builder[T]) limit(n int) Builder[T] {
	return b.using(b.q.limit(n))
}

pub fn (b Builder[T]) offset(n int) Builder[T] {
	return b.using(b.q.offset(n))
}

pub fn (b Builder[T]) for_page(page int, per_page int) Builder[T] {
	return b.using(b.q.for_page(page, per_page))
}

// get returns the models that match, and an empty list when none does.
pub fn (b Builder[T]) get(ctx context.Context) ![]T {
	return b.read(ctx, b.q.row_set(ctx)!)
}

// read builds models from a query's rows, with their join rows, and
// loads what the query asked for into them.
fn (b Builder[T]) read(ctx context.Context, set db.RowSet) ![]T {
	mut models := read_set[T](set, b.source())!
	load_models(ctx, mut models, b.loading)!
	return models
}

// one returns the only model among at most `most` that match.
fn (b Builder[T]) one(ctx context.Context, most int) !T {
	found := b.limit(most).get(ctx)!
	if found.len == 0 {
		return db.NotFoundError{
			table: table_of[T]()
		}
	}
	if found.len > 1 {
		return db.MultipleRowsError{
			table: table_of[T]()
		}
	}
	return found[0]
}

// first returns the first model that matches. None is a NotFoundError,
// which web.fail answers with a 404.
pub fn (b Builder[T]) first(ctx context.Context) !T {
	return b.one(ctx, 1)
}

// sole returns the only model that matches: none is a NotFoundError, and
// several a MultipleRowsError.
pub fn (b Builder[T]) sole(ctx context.Context) !T {
	return b.one(ctx, 2)
}

// find returns the model with a key, among those that match. A key that
// arrives as text, from a URL, is read as the id field's type: text that
// isn't a number finds no model with a numeric id, in place of an error
// from the database.
pub fn (b Builder[T]) find(ctx context.Context, key db.Value) !T {
	if key is string {
		parsed := parse_key[T](key) or {
			return db.NotFoundError{
				table: table_of[T]()
				key:   key
			}
		}
		return b.where(key_column, '=', parsed).first(ctx)
	}
	return b.where(key_column, '=', key).first(ctx)
}

// find_many returns the models with the keys given, in the query's order,
// and skips a key that has no row.
pub fn (b Builder[T]) find_many(ctx context.Context, keys []db.Value) ![]T {
	if keys.len == 0 {
		return []T{}
	}
	return b.where_in(key_column, keys).get(ctx)
}

pub fn (b Builder[T]) count(ctx context.Context) !i64 {
	return b.q.count(ctx)
}

pub fn (b Builder[T]) exists(ctx context.Context) !bool {
	return b.q.exists(ctx)
}

// count_distinct counts the different values of a column.
pub fn (b Builder[T]) count_distinct(ctx context.Context, column string) !i64 {
	c := column_of[T](column)
	checked := b.checked(b.q, [c])
	return checked.q.count_distinct(ctx, c.name)
}

// chunk reads the models a page at a time, in the order of their ids:
// call next until it returns an empty list.
pub fn (b Builder[T]) chunk(ctx context.Context, size int) Pages[T] {
	ordered := b.order_by(key_column)
	return Pages[T]{
		ctx:     ctx
		rows:    ordered.q.row_pages(ctx, size)
		source:  b.source()
		loading: b.loading
	}
}

// chunk_by_id reads the models a page at a time by their ids, which
// stays correct while the loop changes the rows it reads.
pub fn (b Builder[T]) chunk_by_id(ctx context.Context, size int) Pages[T] {
	return Pages[T]{
		ctx:     ctx
		rows:    b.q.row_pages_by_id(ctx, size, key_column, false)
		source:  b.source()
		loading: b.loading
	}
}

pub fn (b Builder[T]) chunk_by_id_desc(ctx context.Context, size int) Pages[T] {
	return Pages[T]{
		ctx:     ctx
		rows:    b.q.row_pages_by_id(ctx, size, key_column, true)
		source:  b.source()
		loading: b.loading
	}
}

// lazy_by_id reads the models one at a time, fetching them a page at a
// time by their ids.
pub fn (b Builder[T]) lazy_by_id(ctx context.Context, size int) Lazy[T] {
	return Lazy[T]{
		pages: b.chunk_by_id(ctx, size)
	}
}

pub fn (b Builder[T]) lazy_by_id_desc(ctx context.Context, size int) Lazy[T] {
	return Lazy[T]{
		pages: b.chunk_by_id_desc(ctx, size)
	}
}

// cursor reads the models one at a time from one query.
pub fn (b Builder[T]) cursor(ctx context.Context) !db.Cursor[T] {
	return b.q.cursor[T](ctx)
}

// update changes every row that matches, and sets updated_at. It returns
// how many rows it changed.
pub fn (b Builder[T]) update(ctx context.Context, given db.Values) !i64 {
	values := db.resolve_values(given)
	if values.len == 0 {
		return 0
	}
	mut touched := values.clone()
	for column, _ in values {
		check_column[T](column)!
	}
	if 'updated_at' in columns_of[T]() && 'updated_at' !in touched {
		touched['updated_at'] = db.Value(stamp_time(ctx)!)
	}
	return b.q.update(ctx, db.seal_plain[T](touched, name_of[T]())!)
}

// increment adds to a column of every row that matches, and sets
// updated_at.
pub fn (b Builder[T]) increment(ctx context.Context, column string, by i64) !i64 {
	quoted := db.quote(db.dialect_of(ctx)!, column)
	return b.update(ctx, {
		column: db.raw('${quoted} + ?', by)
	})
}

pub fn (b Builder[T]) decrement(ctx context.Context, column string, by i64) !i64 {
	return b.increment(ctx, column, -by)
}

// delete removes every row that matches, and returns how many.
pub fn (b Builder[T]) delete(ctx context.Context) !i64 {
	return b.q.delete(ctx)
}

// paginate reads one page of the models that match, and counts them all.
pub fn (b Builder[T]) paginate(ctx context.Context, page pagination.Page) !pagination.Paginator[T] {
	return b.q.paginate_with[T](ctx, page, fn [b] [T](c context.Context, set db.RowSet) ![]T {
		return b.read(c, set)
	})
}

// simple_paginate reads one page without counting the rest.
pub fn (b Builder[T]) simple_paginate(ctx context.Context, page pagination.Page) !pagination.SimplePaginator[T] {
	return b.q.simple_paginate_with[T](ctx, page, fn [b] [T](c context.Context, set db.RowSet) ![]T {
		return b.read(c, set)
	})
}

// cursor_paginate reads the page after, or before, a cursor.
pub fn (b Builder[T]) cursor_paginate(ctx context.Context, page pagination.Page) !pagination.CursorPaginator[T] {
	return b.q.cursor_paginate_with[T](ctx, page, fn [b] [T](c context.Context, set db.RowSet) ![]T {
		return b.read(c, set)
	})
}
