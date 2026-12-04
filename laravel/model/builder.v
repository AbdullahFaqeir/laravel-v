module model

import context
import laravel.db
import laravel.pagination

// Builder is a query for models of one type. It has the query builder's
// clauses, and its reads return models:
//
//	posts := model.query[Post]().where_not_null('published_at').latest('published_at').limit(10).get(r)!
@[heap]
pub struct Builder[T] {
mut:
	q db.Query
}

// query starts a query for models of type T.
pub fn query[T]() Builder[T] {
	return Builder[T]{
		q: db.table(table_of[T]())
	}
}

// with wraps a query of the model's table as a query for its models.
fn (b Builder[T]) with(q db.Query) Builder[T] {
	return Builder[T]{
		q: q
	}
}

// to_query returns the query builder's query, for a clause or a read
// that the model's builder doesn't have, such as pluck:
//
//	titles := model.query[Post]().order_by('title').to_query().pluck[string](r, 'title')!
pub fn (b Builder[T]) to_query() db.Query {
	return b.q
}

// scope applies a function of your own that adds clauses, so a condition
// has one name wherever it is used: model.query[Post]().scope(published).
pub fn (b Builder[T]) scope(apply fn (Builder[T]) Builder[T]) Builder[T] {
	return b.with(b.q.scope(fn [apply] [T](q db.Query) db.Query {
		return apply(Builder[T]{
			q: q
		}).q
	}))
}

pub fn (b Builder[T]) where(column string, op string, value db.Value) Builder[T] {
	return b.with(b.q.where(column, op, value))
}

pub fn (b Builder[T]) or_where(column string, op string, value db.Value) Builder[T] {
	return b.with(b.q.or_where(column, op, value))
}

pub fn (b Builder[T]) where_eq(column string, value db.Value) Builder[T] {
	return b.with(b.q.where_eq(column, value))
}

pub fn (b Builder[T]) where_ne(column string, value db.Value) Builder[T] {
	return b.with(b.q.where_ne(column, value))
}

pub fn (b Builder[T]) where_gt(column string, value db.Value) Builder[T] {
	return b.with(b.q.where_gt(column, value))
}

pub fn (b Builder[T]) where_ge(column string, value db.Value) Builder[T] {
	return b.with(b.q.where_ge(column, value))
}

pub fn (b Builder[T]) where_lt(column string, value db.Value) Builder[T] {
	return b.with(b.q.where_lt(column, value))
}

pub fn (b Builder[T]) where_le(column string, value db.Value) Builder[T] {
	return b.with(b.q.where_le(column, value))
}

pub fn (b Builder[T]) where_null(column string) Builder[T] {
	return b.with(b.q.where_null(column))
}

pub fn (b Builder[T]) where_not_null(column string) Builder[T] {
	return b.with(b.q.where_not_null(column))
}

pub fn (b Builder[T]) where_in(column string, values []db.Value) Builder[T] {
	return b.with(b.q.where_in[db.Value](column, values))
}

pub fn (b Builder[T]) where_between(column string, low db.Value, high db.Value) Builder[T] {
	return b.with(b.q.where_between(column, low, high))
}

pub fn (b Builder[T]) where_like(column string, pattern string, case_sensitive bool) Builder[T] {
	return b.with(b.q.where_like(column, pattern, case_sensitive))
}

pub fn (b Builder[T]) where_raw(expr string, args ...db.Value) Builder[T] {
	return b.with(b.q.where_raw(expr, ...args))
}

// where_group puts the conditions a function adds in parentheses.
pub fn (b Builder[T]) where_group(group fn (Builder[T]) Builder[T]) Builder[T] {
	return b.with(b.q.where_group(fn [group] [T](q db.Query) db.Query {
		return group(Builder[T]{
			q: q
		}).q
	}))
}

pub fn (b Builder[T]) order_by(column string) Builder[T] {
	return b.with(b.q.order_by(column))
}

pub fn (b Builder[T]) order_by_desc(column string) Builder[T] {
	return b.with(b.q.order_by_desc(column))
}

pub fn (b Builder[T]) latest(column string) Builder[T] {
	return b.with(b.q.latest(column))
}

pub fn (b Builder[T]) oldest(column string) Builder[T] {
	return b.with(b.q.oldest(column))
}

pub fn (b Builder[T]) reorder() Builder[T] {
	return b.with(b.q.reorder())
}

pub fn (b Builder[T]) limit(n int) Builder[T] {
	return b.with(b.q.limit(n))
}

pub fn (b Builder[T]) offset(n int) Builder[T] {
	return b.with(b.q.offset(n))
}

pub fn (b Builder[T]) lock_for_update() Builder[T] {
	return b.with(b.q.lock_for_update())
}

pub fn (b Builder[T]) shared_lock() Builder[T] {
	return b.with(b.q.shared_lock())
}

// get returns the models that match, and an empty list when none does.
pub fn (b Builder[T]) get(ctx context.Context) ![]T {
	return b.q.get[T](ctx)
}

// first returns the first model that matches. None is a NotFoundError.
pub fn (b Builder[T]) first(ctx context.Context) !T {
	return b.q.first[T](ctx)
}

// sole returns the only model that matches: none is a NotFoundError, and
// several a MultipleRowsError.
pub fn (b Builder[T]) sole(ctx context.Context) !T {
	return b.q.sole[T](ctx)
}

// find returns the model with a key, among those that match.
pub fn (b Builder[T]) find(ctx context.Context, key db.Value) !T {
	return b.q.find[T](ctx, key)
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

// update changes every row that matches, and sets updated_at. It returns
// how many rows it changed.
pub fn (b Builder[T]) update(ctx context.Context, values db.Values) !i64 {
	mut touched := values.clone()
	for column, _ in values {
		check_column[T](column)!
	}
	if 'updated_at' in columns_of[T]() && 'updated_at' !in touched {
		touched['updated_at'] = db.Value(stamp_time(ctx)!)
	}
	return b.q.update(ctx, touched)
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
	return b.q.paginate[T](ctx, page)
}

pub fn (b Builder[T]) simple_paginate(ctx context.Context, page pagination.Page) !pagination.SimplePaginator[T] {
	return b.q.simple_paginate[T](ctx, page)
}

pub fn (b Builder[T]) cursor_paginate(ctx context.Context, page pagination.Page) !pagination.CursorPaginator[T] {
	return b.q.cursor_paginate[T](ctx, page)
}
