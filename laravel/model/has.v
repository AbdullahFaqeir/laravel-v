module model

import context
import laravel.db

// has adds a condition to q, a query of s's table, that keeps the rows
// that have a related row on the relationship path, or with exists false,
// the rows that have none. constraint adds where_has's clauses to the
// last relationship's rows.
fn (s &Schema) has(q db.Query, path []string, exists bool, constraint Constraint, of string) !db.Query {
	r := s.relation(path[0])!
	if r.kind == .morph_to {
		return s.has_morph(q, r, exists, constraint, of)
	}
	target := r.related()!
	k := r.keys(s, target)!

	mut sub := r.rows(s, target, none)!
	if path.len > 1 {
		sub = target.has(sub, path[1..], true, constraint, of)!
	} else if constraint != unsafe { nil } {
		sub = constraint(sub).q
	}
	if exists {
		return q.where_in_sub(s.table + '.' + k.local, sub.reselect(k.remote).where_not_null(k.remote))
	}
	return where_not_exists(q, s.table + '.' + k.local, sub.reselect(k.remote + ' as laravel_key'))
}

// where_not_exists keeps the rows whose local key isn't among sub's
// laravel_key values. Wrapping sub in a derived table keeps a
// relationship of a model to itself from hiding the outer table, keeps
// the rows whose local key is NULL, and lets PostgreSQL plan an anti-join.
fn where_not_exists(q db.Query, local string, sub db.Query) db.Query {
	return q.where_not_exists(db.table_sub(sub, 'laravel_exists').select_raw('1').where_column('laravel_exists.laravel_key',
		'=', local))
}

// counts are the comparisons of a count, each with its opposite.
const counts = {
	'=':  '<>'
	'<>': '='
	'!=': '='
	'<':  '>='
	'<=': '>'
	'>':  '<='
	'>=': '<'
}

fn check_count(operator string) ! {
	if operator !in counts {
		return error('model: a count compares with =, <>, <, <=, >, or >=, not "${operator}"')
	}
}

fn compare_count(n int, operator string, count int) bool {
	return match operator {
		'=' { n == count }
		'<>', '!=' { n != count }
		'<' { n < count }
		'<=' { n <= count }
		'>' { n > count }
		else { n >= count }
	}
}

// has_count adds a condition that keeps the rows whose count of related
// rows on the path compares to a number.
fn (s &Schema) has_count(q db.Query, path []string, given string, count int, constraint Constraint) !db.Query {
	check_count(given)!
	mut operator := given
	r := s.relation(path[0])!
	if r.kind == .morph_to {
		return error('model: ${s.name}\'s ${r.name} is a MorphTo relationship, which refers to one model, so it has no count: filter with has instead')
	}
	target := r.related()!
	if path.len > 1 {
		rest := path[1..].clone()
		return s.has(q, path[..1], true, fn [target, rest, operator, count, constraint] (sub db.Query) Constrained {
			return Constrained{
				q: target.has_count(sub, rest, operator, count, constraint) or { sub.fail(err.msg()) }
			}
		}, '')
	}

	k := r.keys(s, target)!
	mut sub := r.rows(s, target, none)!
	if constraint != unsafe { nil } {
		sub = constraint(sub).q
	}
	// A condition that only a count of zero meets keeps the same rows as
	// doesnt_have, so it needs no groups and no counting.
	if (operator == '=' && count == 0) || (operator == '<=' && count == 0)
		|| (operator == '<' && count == 1) {
		return where_not_exists(q, s.table + '.' + k.local, sub.reselect(k.remote +
			' as laravel_key').reorder())
	}

	// A model without related rows has none in the subquery's groups, so
	// when no rows compare, the condition keeps the models outside the
	// groups that don't.
	zero := compare_count(0, operator, count)
	if zero {
		operator = counts[operator]
	}
	if !zero {
		sub = sub.reselect(k.remote).where_not_null(k.remote).group_by(k.remote).having_raw('count(*) ${operator} ?',
			count).reorder()
		return q.where_in_sub(s.table + '.' + k.local, sub)
	}
	sub = sub.reselect(k.remote + ' as laravel_key').where_not_null(k.remote).group_by(k.remote).having_raw('count(*) ${operator} ?',
		count).reorder()
	return where_not_exists(q, s.table + '.' + k.local, sub)
}

// constrain makes a typed function of a model query into the function of
// a plain query that the relationship code calls.
fn constrain[R](apply fn (Builder[R]) Builder[R]) Constraint {
	return fn [apply] [R](q db.Query) Constrained {
		mut loading := Loading{}
		mut target := &loading
		scoped := q.scope(fn [apply, mut target] [R](inner db.Query) db.Query {
			built := apply(Builder[R]{
				q: inner
			})
			unsafe {
				*target = built.loading
			}
			return built.q
		})
		return Constrained{
			q:       scoped
			loading: loading
		}
	}
}

// check_related refuses a function of a query of R models for a
// relationship that reads other models.
fn check_related[R](s &Schema, name string, method string) ! {
	_, last := s.path(name)!
	given := schema_of[R]()!
	if last.kind == .morph_to {
		if last.variants.all(it.model != given.shown()) {
			return error('model: the ${last.name} relationship holds a ${last.morph_type}, but ${method} was given a function of a model.Builder[${given.shown()}], and ${given.shown()} isn\'t one of its models')
		}
		return
	}
	target := last.related()!
	if given.name != target.name || given.table != target.table {
		return error('model: ${s.name}\'s ${name} are ${target.shown()} models, but ${method} was given a function of a model.Builder[${given.shown()}]')
	}
	if given.holder != '' && !last.kind.joined() {
		return error('model: ${given.holder} holds a join row, but ${s.name}\'s ${name} is a ${last.kind.mark()} relationship, which has none')
	}
}

// path_of returns a relationship path's segments, or the mistake in it.
fn path_of[T](relation string) !(&Schema, []string) {
	schema := schema_of[T]()!
	segments, _ := schema.path(relation)!
	return schema, segments
}

// has keeps the models that have at least one related model:
//
//	authors := model.query[User]().has('posts').get(r)!
//
// A dot asks for a chain of related models: posts.comments keeps the
// users who have a post that has a comment.
pub fn (b Builder[T]) has(relation string) Builder[T] {
	return b.filtered(relation, true, unsafe { nil }, '')
}

// or_has is has, joined to the conditions before it with or.
pub fn (b Builder[T]) or_has(relation string) Builder[T] {
	return b.or_where_group(fn [relation] [T](q Builder[T]) Builder[T] {
		return q.has(relation)
	})
}

// doesnt_have keeps the models that have no related model.
pub fn (b Builder[T]) doesnt_have(relation string) Builder[T] {
	return b.filtered(relation, false, unsafe { nil }, '')
}

pub fn (b Builder[T]) or_doesnt_have(relation string) Builder[T] {
	return b.or_where_group(fn [relation] [T](q Builder[T]) Builder[T] {
		return q.doesnt_have(relation)
	})
}

// filtered adds a condition on a relationship's rows.
// of names the model that a MorphTo relationship's condition reads, or is
// empty for all of them.
fn (b Builder[T]) filtered(relation string, exists bool, constraint Constraint, of string) Builder[T] {
	schema, segments := path_of[T](relation) or { return b.failed(err.msg()) }
	q := schema.has(b.q, segments, exists, constraint, of) or { return b.failed(err.msg()) }
	return b.using(q)
}

// where_has keeps the models that have a related model that meets the
// clauses a function adds:
//
//	users := model.where_has(model.query[User](), 'posts', fn (q model.Builder[Post]) model.Builder[Post] {
//		return q.where('votes', '>', 100)
//	}).get(r)!
//
// It is a function and not a method of the query, because a V method
// can't take the related model's type.
pub fn where_has[T, R](b Builder[T], relation string, apply fn (Builder[R]) Builder[R]) Builder[T] {
	schema := schema_of[T]() or { return b.failed(err.msg()) }
	check_related[R](schema, relation, 'where_has') or { return b.failed(err.msg()) }
	return b.filtered(relation, true, constrain(apply), name_of[R]())
}

pub fn or_where_has[T, R](b Builder[T], relation string, apply fn (Builder[R]) Builder[R]) Builder[T] {
	return b.or_where_group(fn [relation, apply] [T, R](q Builder[T]) Builder[T] {
		return where_has(q, relation, apply)
	})
}

// where_doesnt_have keeps the models that have no related model that
// meets the clauses a function adds.
pub fn where_doesnt_have[T, R](b Builder[T], relation string, apply fn (Builder[R]) Builder[R]) Builder[T] {
	schema := schema_of[T]() or { return b.failed(err.msg()) }
	check_related[R](schema, relation, 'where_doesnt_have') or { return b.failed(err.msg()) }
	return b.filtered(relation, false, constrain(apply), name_of[R]())
}

pub fn or_where_doesnt_have[T, R](b Builder[T], relation string, apply fn (Builder[R]) Builder[R]) Builder[T] {
	return b.or_where_group(fn [relation, apply] [T, R](q Builder[T]) Builder[T] {
		return where_doesnt_have(q, relation, apply)
	})
}

// where_relation keeps the models that have a related model whose column
// compares to a value: where_relation('posts', 'votes', '>', 100).
pub fn (b Builder[T]) where_relation(relation string, column string, operator string, value db.Value) Builder[T] {
	return b.related_where(relation, column, operator, value, true)
}

pub fn (b Builder[T]) where_relation_eq(relation string, column string, value db.Value) Builder[T] {
	return b.related_where(relation, column, '=', value, true)
}

pub fn (b Builder[T]) or_where_relation(relation string, column string, operator string, value db.Value) Builder[T] {
	return b.or_where_group(fn [relation, column, operator, value] [T](q Builder[T]) Builder[T] {
		return q.where_relation(relation, column, operator, value)
	})
}

pub fn (b Builder[T]) or_where_relation_eq(relation string, column string, value db.Value) Builder[T] {
	return b.or_where_relation(relation, column, '=', value)
}

// where_doesnt_have_relation keeps the models that have no related model
// whose column compares to a value.
pub fn (b Builder[T]) where_doesnt_have_relation(relation string, column string, operator string, value db.Value) Builder[T] {
	return b.related_where(relation, column, operator, value, false)
}

pub fn (b Builder[T]) where_doesnt_have_relation_eq(relation string, column string, value db.Value) Builder[T] {
	return b.related_where(relation, column, '=', value, false)
}

pub fn (b Builder[T]) or_where_doesnt_have_relation(relation string, column string, operator string, value db.Value) Builder[T] {
	return b.or_where_group(fn [relation, column, operator, value] [T](q Builder[T]) Builder[T] {
		return q.where_doesnt_have_relation(relation, column, operator, value)
	})
}

pub fn (b Builder[T]) or_where_doesnt_have_relation_eq(relation string, column string, value db.Value) Builder[T] {
	return b.or_where_doesnt_have_relation(relation, column, '=', value)
}

fn (b Builder[T]) related_where(relation string, column string, operator string, value db.Value, exists bool) Builder[T] {
	schema := schema_of[T]() or { return b.failed(err.msg()) }
	_, last := schema.path(relation) or { return b.failed(err.msg()) }
	if last.kind == .morph_to {
		return b.failed('model: ${schema.name}\'s ${last.name} is a MorphTo relationship, which can point to different tables: filter it with model.where_has')
	}
	target := last.related() or { return b.failed(err.msg()) }
	name := target.column(column) or { return b.failed(err.msg()) }
	return b.filtered(relation, exists, fn [name, operator, value] (q db.Query) Constrained {
		return Constrained{
			q: q.where(name, operator, value)
		}
	}, '')
}

// column checks a column of the model against its fields, and returns it
// with the table.
fn (s &Schema) column(column string) !string {
	base := column.all_before('->').trim_space()
	if base !in s.columns {
		return error('model: ${s.name} has no column "${base}": its columns are ${s.columns.join(', ')}')
	}
	return s.table + '.' + column.trim_space()
}

// has_count keeps the models whose number of related models compares to
// a count: has_count('posts', '>=', 3).
pub fn (b Builder[T]) has_count(relation string, operator string, count int) Builder[T] {
	return b.counted(relation, operator, count, unsafe { nil })
}

fn (b Builder[T]) counted(relation string, operator string, count int, constraint Constraint) Builder[T] {
	schema, segments := path_of[T](relation) or { return b.failed(err.msg()) }
	q := schema.has_count(b.q, segments, operator, count, constraint) or {
		return b.failed(err.msg())
	}
	return b.using(q)
}

// where_has_count keeps the models whose number of related models that
// meet a function's clauses compares to a count.
pub fn where_has_count[T, R](b Builder[T], relation string, operator string, count int, apply fn (Builder[R]) Builder[R]) Builder[T] {
	schema := schema_of[T]() or { return b.failed(err.msg()) }
	check_related[R](schema, relation, 'where_has_count') or { return b.failed(err.msg()) }
	return b.counted(relation, operator, count, constrain(apply))
}

// order_by_count orders the models by how many related models each has,
// fewest first.
pub fn (b Builder[T]) order_by_count(relation string) Builder[T] {
	return b.ordered_by_count(relation, 'asc')
}

pub fn (b Builder[T]) order_by_count_desc(relation string) Builder[T] {
	return b.ordered_by_count(relation, 'desc')
}

fn (b Builder[T]) ordered_by_count(relation string, direction string) Builder[T] {
	s := schema_of[T]() or { return b.failed(err.msg()) }
	r := s.relation(relation) or { return b.failed(err.msg()) }
	if r.kind == .morph_to {
		return b.failed('model: ${s.name}\'s ${relation} is a MorphTo relationship, which refers to one model, so it has no count to order by')
	}
	target := r.related() or { return b.failed(err.msg()) }
	k := r.keys(s, target) or { return b.failed(err.msg()) }
	alias := 'laravel_count_' + relation
	rows := r.rows(s, target, none) or { return b.failed(err.msg()) }
	parents := rows.select(k.remote + ' as laravel_parent')
	counted := parents.select_raw('count(*) as laravel_count').where_not_null(k.remote).group_by(k.remote).reorder()
	q := b.q.left_join_sub(counted, alias, alias + '.laravel_parent', '=', s.table + '.' + k.local)
	return b.using(q.order_by_raw('coalesce(${alias}.laravel_count, 0) ${direction}'))
}

// with_query loads a relationship as with does, with the clauses a
// function adds to the query of the related models: each user's three
// newest posts are
//
//	users := model.with_query(model.query[User](), 'posts', fn (q model.Builder[Post]) model.Builder[Post] {
//		return q.with(['comments']).latest('id').limit(3)
//	}).get(r)!
//
// A limit and an offset count for each parent model, and not across them
// all, and a with inside the function loads the related models' own
// relationships. With a dotted path, the function constrains the last
// relationship.
pub fn with_query[T, R](b Builder[T], relation string, apply fn (Builder[R]) Builder[R]) Builder[T] {
	schema := schema_of[T]() or { return b.failed(err.msg()) }
	check_related[R](schema, relation, 'with_query') or { return b.failed(err.msg()) }
	_, last := schema.path(relation) or { return b.failed(err.msg()) }
	mut loads := b.loading.loads.clone()
	loads << Load{
		path:  relation
		query: constrain(apply)
		of:    if last.kind == .morph_to { name_of[R]() } else { '' }
	}
	mut out := b.using(b.q)
	out.loading = Loading{
		loads:      loads
		aggregates: b.loading.aggregates
	}
	return out
}

// load_query loads a relationship into a model you already have, with
// the clauses a function adds: see with_query.
pub fn load_query[T, R](ctx context.Context, mut m T, relation string, apply fn (Builder[R]) Builder[R]) ! {
	mut models := [m]
	load_many_query(ctx, mut models, relation, apply)!
	m = models[0]
}

// load_many_query loads a relationship into every model of a list, with
// the clauses a function adds, in one query.
pub fn load_many_query[T, R](ctx context.Context, mut models []T, relation string, apply fn (Builder[R]) Builder[R]) ! {
	schema := schema_of[T]()!
	check_related[R](schema, relation, 'load_many_query')!
	load_models(ctx, mut models, Loading{
		loads: [Load{
			path:  relation
			query: constrain(apply)
		}]
	})!
}
