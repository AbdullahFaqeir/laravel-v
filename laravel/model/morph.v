module model

import context
import time
import laravel.db

// morph_ref is the key a MorphTo relationship's row refers to: the morph
// name and the key, which together name one model.
fn morph_ref(morph string, key string) string {
	return morph + '\x00' + key
}

// load_morph loads a MorphTo relationship: one query for each type of
// model its rows refer to.
fn load_morph[T](ctx context.Context, mut models []T, s &Schema, r &Relation, g Group) ! {
	type_column := r.name + '_type'
	id_column := r.name + '_id'
	for column in [type_column, id_column] {
		if column !in s.columns {
			return error('model: the ${r.name} relationship reads ${s.name}\'s ${column} column, but ${s.name} has no field for it')
		}
	}
	mut refs := []string{len: models.len}
	mut keys := map[string][]db.Value{}
	mut seen := map[string]bool{}
	for i, m in models {
		values := db.values_of(m)
		name, has_name := key_string(values[type_column] or { db.null })
		id, has_id := key_string(values[id_column] or { db.null })
		if !has_name || !has_id {
			continue
		}
		if r.variants.all(it.morph != name) {
			return error('model: a ${s.name}\'s ${type_column} is "${name}", but no model of ${r.morph_type} has that morph name')
		}
		refs[i] = morph_ref(name, id)
		if refs[i] !in seen {
			seen[refs[i]] = true
			keys[name] << db.normalize(values[id_column] or { db.null })
		}
	}
	$for field in T.fields {
		$if field.typ is $option {
			if field.name == r.name {
				found := morph_models(ctx, models[0].$(field.name), keys, g)!
				for i in 0 .. models.len {
					set_found(mut models[i].$(field.name), found, refs[i])
				}
			}
		}
	}
}

// morph_models reads the models that the keys name, each of its type, and
// returns them in the sum type, by their morph_ref.
fn morph_models[B](ctx context.Context, _ ?B, keys map[string][]db.Value, g Group) !map[string]B {
	mut out := map[string]B{}
	$if B is $sumtype {
		$for v in B.variants {
			sample := $zero(v.typ)
			found := morph_variant(ctx, sample, keys, g)!
			for ref, one in found {
				out[ref] = B(one)
			}
		}
	}
	return out
}

fn morph_variant[R](ctx context.Context, _ R, keys map[string][]db.Value, g Group) !map[string]R {
	mut out := map[string]R{}
	$if R is $struct {
		$if R !is time.Time {
			morph := morph_name[R]()
			wanted := keys[morph] or { return out }
			target := schema_of[R]()!
			mut q := db.table(target.table).select(target.table + '.*').where_in(target.table + '.' +
				target.key, wanted)
			mut nested := Loading{}
			if constraint := g.typed[target.name] {
				constrained := constraint(q)
				q = constrained.q
				nested = constrained.loading
			}
			mut found := read_set[R](q.row_set(ctx)!, db.Source{
				table:        target.table
				every_column: true
			})!
			load_models(ctx, mut found, nested)!
			for one in found {
				key, _ := key_string(key_of(one))
				out[morph_ref(morph, key)] = one
			}
		}
	}
	return out
}

// set_found sets a MorphTo field to the model its row refers to, or to
// none when there is none.
fn set_found[B](mut dest ?B, found map[string]B, ref string) {
	if ref != '' {
		if one := found[ref] {
			dest = one
			return
		}
	}
	dest = none
}

// set_morph sets a MorphTo field to a model, and reports whether the
// field's sum type holds that model's type.
fn set_morph[B, P](mut dest ?B, parent P) bool {
	$if B is $sumtype {
		$for v in B.variants {
			$if v.typ is P {
				dest = B(parent)
				return true
			}
		}
	}
	return false
}

// has_morph keeps the rows whose MorphTo relationship refers to a model
// that exists, or with exists false, to none. constraint adds clauses to
// the query of each type of model, and of keeps one type.
fn (s &Schema) has_morph(q db.Query, r &Relation, exists bool, constraint Constraint, of string) !db.Query {
	type_column := s.table + '.' + r.name + '_type'
	id_column := s.table + '.' + r.name + '_id'
	for column in [r.name + '_type', r.name + '_id'] {
		if column !in s.columns {
			return error('model: the ${r.name} relationship reads ${s.name}\'s ${column} column, but ${s.name} has no field for it')
		}
	}
	mut morphs := []string{}
	mut subs := []db.Query{}
	mut key_names := []string{}
	for v in r.variants {
		if of != '' && v.model != of {
			continue
		}
		target := v.source()!
		mut sub := db.table(target.table)
		if constraint != unsafe { nil } {
			sub = constraint(sub).q
		}
		morphs << v.morph
		subs << sub
		key_names << target.table + '.' + target.key
	}
	if exists {
		return q.where_group(fn [morphs, subs, key_names, type_column, id_column] (g db.Query) db.Query {
			mut out := g
			for i, morph in morphs {
				sub := subs[i].reselect(key_names[i])
				refers := fn [type_column, id_column, morph, sub] (inner db.Query) db.Query {
					return inner.where(type_column, '=', morph).where_in_sub(id_column, sub)
				}
				out = if i == 0 { out.where_group(refers) } else { out.or_where_group(refers) }
			}
			if morphs.len == 0 {
				out = out.where_raw('1 = 0')
			}
			return out
		})
	}
	mut out := q
	for i, morph in morphs {
		sub := db.table_sub(subs[i].reselect(key_names[i] + ' as laravel_key'), 'laravel_exists').select_raw('1').where(type_column,
			'=', morph).where_column('laravel_exists.laravel_key', '=', id_column)
		out = out.where_not_exists(sub)
	}
	return out
}

// find_morph finds the model that a MorphTo relationship's type and key
// name, as a value of its sum type:
//
//	parent := model.find_morph[Commentable](r, 'post', r.path_value('id'))!
//
// A morph name that none of the sum type's models has, or a key that
// finds no row, is a NotFoundError.
pub fn find_morph[S](ctx context.Context, name string, key db.Value) !S {
	$if S is $sumtype {
		$for v in S.variants {
			sample := $zero(v.typ)
			if morph_of(sample) == name {
				found := find_variant(ctx, sample, key)!
				return S(found)
			}
		}
		text, _ := key_string(key)
		return db.NotFoundError{
			key: text
		}
	} $else {
		return error('model: find_morph\'s type argument is a MorphTo relationship\'s sum type, such as Commentable, but ${typeof[S]().name} isn\'t a sum type')
	}
}

fn morph_of[R](_ R) string {
	return morph_name[R]()
}

fn find_variant[R](ctx context.Context, _ R, key db.Value) !R {
	$if R is $struct {
		return query[R]().find(ctx, key)
	}
	return error('model: find_morph reads models, not ${typeof[R]().name}')
}
