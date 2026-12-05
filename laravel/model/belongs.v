module model

import laravel.db

// where_belongs_to keeps the models that belong to a parent model you
// have, by a BelongsTo relationship:
//
//	posts := model.where_belongs_to(model.query[Post](), 'user', user).get(r)!
//
// A parent without the key the relationship reads matches nothing.
pub fn where_belongs_to[T, P](b Builder[T], relation string, parent P) Builder[T] {
	condition := belongs_to_condition[T, P](relation, parent, 'where_belongs_to') or {
		return b.failed(err.msg())
	}
	return b.using(b.q.where_group(condition))
}

// or_where_belongs_to is where_belongs_to, joined to the conditions
// before it with or.
pub fn or_where_belongs_to[T, P](b Builder[T], relation string, parent P) Builder[T] {
	condition := belongs_to_condition[T, P](relation, parent, 'or_where_belongs_to') or {
		return b.failed(err.msg())
	}
	return b.using(b.q.or_where_group(condition))
}

fn belongs_to_condition[T, P](relation string, parent P, method string) !fn (db.Query) db.Query {
	s := schema_of[T]()!
	r := s.relation(relation)!
	given := schema_of[P]()!
	if r.kind == .morph_to {
		if r.variants.all(it.model != given.shown()) {
			return error('model: ${s.name}\'s ${relation} holds a ${r.morph_type}, but ${method} was given a ${given.shown()}, which isn\'t one of its models')
		}
		key := db.normalize(key_of(parent))
		if key is db.Null {
			return fn (q db.Query) db.Query {
				return q.where_raw('1 = 0')
			}
		}
		type_column := s.table + '.' + relation + '_type'
		id_column := s.table + '.' + relation + '_id'
		morph := given.morph
		return fn [type_column, id_column, morph, key] (q db.Query) db.Query {
			return q.where(type_column, '=', morph).where(id_column, '=', key)
		}
	}
	if r.kind != .belongs_to {
		return error('model: ${method} keeps models by a BelongsTo or MorphTo relationship, but ${s.name}\'s ${relation} is ${r.kind.mark()}: query the related models with model.related')
	}
	target := r.related()!
	if target.name != given.name || target.table != given.table {
		return error('model: ${s.name}\'s ${relation} refers to a ${target.name}, not a ${given.name}')
	}
	k := r.keys(s, target)!
	owner_column := k.remote[target.table.len + 1..]
	if owner_column !in target.columns {
		return error('model: the ${r.name} relationship reads ${target.name}\'s ${owner_column} column, but ${target.name} has no field for it')
	}
	values := db.values_of(parent)
	owner := db.normalize(values[owner_column] or { db.null })
	if owner is db.Null {
		return fn (q db.Query) db.Query {
			return q.where_raw('1 = 0')
		}
	}
	local := s.table + '.' + k.local
	return fn [local, owner] (q db.Query) db.Query {
		return q.where(local, '=', owner)
	}
}
