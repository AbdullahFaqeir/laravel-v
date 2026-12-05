module model

import context
import laravel.db

// AggregateLoad is an aggregate of a relationship's rows to load: its
// function, the related model's column, and the clauses for the rows.
struct AggregateLoad {
	relation string
	function string
	column   string
	query    Constraint = unsafe { nil }
}

// with_count counts the related models of each relationship named into
// the model's field for it, such as comments_count for comments, without
// loading the models:
//
//	posts := model.query[Post]().with_count(['comments']).get(r)!
//
// The field is declared with the relationship:
// `comments_count ?int @[laravel.model.WithCount]`.
pub fn (b Builder[T]) with_count(relations []string) Builder[T] {
	mut out := b
	for relation in relations {
		out = out.with_aggregate(relation, 'count', '', unsafe { nil })
	}
	return out
}

// with_sum adds up a column of each model's related models into the field
// marked @[laravel.model.WithSum(of: 'posts.votes')].
pub fn (b Builder[T]) with_sum(relation string, column string) Builder[T] {
	return b.with_aggregate(relation, 'sum', column, unsafe { nil })
}

// with_avg averages a column of each model's related models.
pub fn (b Builder[T]) with_avg(relation string, column string) Builder[T] {
	return b.with_aggregate(relation, 'avg', column, unsafe { nil })
}

// with_min reads the smallest value of a column of each model's related
// models.
pub fn (b Builder[T]) with_min(relation string, column string) Builder[T] {
	return b.with_aggregate(relation, 'min', column, unsafe { nil })
}

// with_max reads the largest value of a column of each model's related
// models.
pub fn (b Builder[T]) with_max(relation string, column string) Builder[T] {
	return b.with_aggregate(relation, 'max', column, unsafe { nil })
}

// with_exists says whether each model has a related model, in the field
// marked @[laravel.model.WithExists(of: 'posts')].
pub fn (b Builder[T]) with_exists(relations []string) Builder[T] {
	mut out := b
	for relation in relations {
		out = out.with_aggregate(relation, 'exists', '', unsafe { nil })
	}
	return out
}

// with_count_query counts the related models that meet the clauses a
// function adds: see model.with_query.
pub fn with_count_query[T, R](b Builder[T], relation string, apply fn (Builder[R]) Builder[R]) Builder[T] {
	schema := schema_of[T]() or { return b.failed(err.msg()) }
	schema.aggregated(relation, 'count', '') or { return b.failed(err.msg()) }
	check_related[R](schema, relation, 'with_count_query') or { return b.failed(err.msg()) }
	return b.with_aggregate(relation, 'count', '', constrain(apply))
}

fn (b Builder[T]) with_aggregate(relation string, function string, column string, query Constraint) Builder[T] {
	schema := schema_of[T]() or { return b.failed(err.msg()) }
	r, _ := schema.aggregated(relation, function, column) or { return b.failed(err.msg()) }
	if column != '' {
		target := r.related() or { return b.failed(err.msg()) }
		target.column(column) or { return b.failed(err.msg()) }
	}
	mut out := b.using(b.q)
	mut aggregates := b.loading.aggregates.clone()
	aggregates << AggregateLoad{
		relation: relation
		function: function
		column:   column
		query:    query
	}
	out.loading = Loading{
		loads:      b.loading.loads
		aggregates: aggregates
	}
	return out
}

// load_count counts the related models of a model you already have.
pub fn load_count[T](ctx context.Context, mut m T, relations []string) ! {
	load_aggregates(ctx, mut m, query[T]().with_count(relations))!
}

// load_exists says whether a model you already have has related models.
pub fn load_exists[T](ctx context.Context, mut m T, relations []string) ! {
	load_aggregates(ctx, mut m, query[T]().with_exists(relations))!
}

pub fn load_sum[T](ctx context.Context, mut m T, relation string, column string) ! {
	load_aggregates(ctx, mut m, query[T]().with_sum(relation, column))!
}

pub fn load_avg[T](ctx context.Context, mut m T, relation string, column string) ! {
	load_aggregates(ctx, mut m, query[T]().with_avg(relation, column))!
}

pub fn load_min[T](ctx context.Context, mut m T, relation string, column string) ! {
	load_aggregates(ctx, mut m, query[T]().with_min(relation, column))!
}

pub fn load_max[T](ctx context.Context, mut m T, relation string, column string) ! {
	load_aggregates(ctx, mut m, query[T]().with_max(relation, column))!
}

// load_aggregates loads what a builder was asked for into one model.
fn load_aggregates[T](ctx context.Context, mut m T, b Builder[T]) ! {
	// A mistake in what was asked is the query's to report.
	b.q.to_sql(db.dialect_of(ctx)!)!
	mut models := [m]
	load_models(ctx, mut models, b.loading)!
	m = models[0]
}

// aggregated returns the relationship called name and its field for an
// aggregate, or says which field to add.
fn (s &Schema) aggregated(name string, function string, column string) !(&Relation, AggregateField) {
	r := s.relation(name)!
	if r.kind == .morph_to {
		return error('model: ${s.name}\'s ${name} is a MorphTo relationship, which refers to one model, so it has no ${function}: filter with has instead')
	}
	for a in r.aggregates {
		if a.function == function && a.column == column {
			return r, a
		}
	}
	if function == 'count' {
		return error('model: ${s.name}\'s ${name} has no count field: add `${name}_count ?int @[laravel.model.WithCount]`')
	}
	of := if column == '' { name } else { name + '.' + column }
	mark := aggregate_marks.keys().filter(aggregate_marks[it] == function)[0]
	return error('model: ${s.name} has no field for the ${function} of its ${name}: add a field marked @[laravel.model.${mark}(of: \'${of}\')]')
}

// load_aggregate reads an aggregate of every model's related rows in one
// query, and sets each model's field for it.
fn load_aggregate[T](ctx context.Context, mut models []T, a AggregateLoad) ! {
	s := schema_of[T]()!
	r, f := s.aggregated(a.relation, a.function, a.column)!
	target := r.related()!
	k := r.keys(s, target)!
	if k.local !in s.columns {
		return error('model: the ${r.name} relationship reads ${s.name}\'s ${k.local} column, but ${s.name} has no field for it')
	}
	mut locals := []string{cap: models.len}
	mut held := []bool{cap: models.len}
	mut keys := []db.Value{}
	mut seen := map[string]bool{}
	for m in models {
		values := db.values_of(m)
		value := values[k.local] or { db.null }
		key, has_key := key_string(value)
		locals << key
		held << has_key
		if has_key && key !in seen {
			seen[key] = true
			keys << db.normalize(value)
		}
	}

	counts := a.function in ['count', 'exists']
	mut found := map[string]db.Value{}
	if keys.len > 0 {
		mut expr := 'count(*)'
		if !counts {
			expr = a.function + '(' + db.quote(db.dialect_of(ctx)!, target.column(a.column)!) + ')'
		}
		mut q := r.rows(s, target, keys)!.where_in(k.remote, keys)
		if a.query != unsafe { nil } {
			q = a.query(q).q
		}
		q = q.select(k.remote + ' as laravel_parent').select_raw(expr + ' as laravel_value').group_by(k.remote).reorder()
		for row in q.rows(ctx)! {
			value := row.get('laravel_value') or { db.null }
			if value !is db.Null {
				parent, _ := key_string(row.get('laravel_parent') or { db.null })
				found[parent] = value
			}
		}
	}

	$for field in T.fields {
		if field.name == f.field {
			for i in 0 .. models.len {
				mut value := db.null
				mut ok := false
				if held[i] {
					if one := found[locals[i]] {
						value = one
						ok = true
					}
				}
				if a.function == 'count' && !ok {
					value = db.Value(i64(0))
					ok = true
				} else if a.function == 'exists' && held[i] {
					value = db.Value(ok && value.i64_or(0) > 0)
					ok = true
				}
				set_aggregate(mut models[i].$(field.name), value, ok, field.name)!
			}
		}
	}
}

// set_aggregate sets an aggregate's field to its value, or to its zero
// value, none for an optional field, when there is no value.
fn set_aggregate[F](mut dest F, value db.Value, ok bool, name string) ! {
	holder := []F{len: 1}
	dest = holder[0]
	if ok {
		db.scan(mut dest, value, name)!
	}
}

// related starts a query of the models that a model's relationship
// holds, for reading some of them, counting them, or paging through them:
//
//	recent := model.related[Comment, Post](post, 'comments').latest('id').limit(5).get(r)!
//
// Name the related model's type first, then the model's.
pub fn related[R, T](m T, relation string) Builder[R] {
	failed := Builder[R]{
		q: db.table(table_of[R]())
	}
	s := schema_of[T]() or { return failed.failed(err.msg()) }
	r := s.relation(relation) or { return failed.failed(err.msg()) }
	if r.kind == .morph_to {
		return failed.failed('model: ${s.name}\'s ${relation} is a MorphTo relationship, which related can\'t query: load it with model.load, or read it with model.find_morph')
	}
	check_related[R](s, relation, 'related') or { return failed.failed(err.msg()) }
	target := r.related() or { return failed.failed(err.msg()) }
	k := r.keys(s, target) or { return failed.failed(err.msg()) }
	if k.local !in s.columns {
		return failed.failed('model: the ${r.name} relationship reads ${s.name}\'s ${k.local} column, but ${s.name} has no field for it')
	}
	values := db.values_of(m)
	value := db.normalize(values[k.local] or { db.null })
	// A join-row model reads its join row, whatever the field holds.
	given := schema_of[R]() or { return failed.failed(err.msg()) }
	columns := r.selected(s, given)
	if value is db.Null {
		// A model without the key has no related models.
		rows := r.rows(s, target, []db.Value{}) or { return failed.failed(err.msg()) }
		return Builder[R]{
			q: rows.select(...columns).where_raw('1 = 0')
		}
	}
	rows := r.rows(s, target, [value]) or { return failed.failed(err.msg()) }
	return Builder[R]{
		q: rows.select(...columns).where(k.remote, '=', value)
	}
}
