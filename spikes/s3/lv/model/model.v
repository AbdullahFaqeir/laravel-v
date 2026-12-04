module model

import time
import lv.db

@[attribute]
pub struct Table {
pub:
	name string
}

@[attribute]
pub struct HasMany {}

@[attribute]
pub struct ForeignKey {
pub:
	name string
}

// Column maps a field to a column with another name.
@[attribute]
pub struct Column {
pub:
	name string
}

// snake converts a V type name such as `main.BlogPost` to `blog_post`.
fn snake(type_name string) string {
	name := type_name.all_after_last('.')
	mut out := []u8{}
	for i, ch in name {
		if ch.is_capital() {
			if i > 0 {
				out << `_`
			}
			out << ch + 32
		} else {
			out << ch
		}
	}
	return out.bytestr()
}

fn plural(word string) string {
	if word.ends_with('y') && !word.ends_with('ay') && !word.ends_with('ey') {
		return word[..word.len - 1] + 'ies'
	}
	if word.ends_with('s') || word.ends_with('x') || word.ends_with('ch') || word.ends_with('sh') {
		return word + 'es'
	}
	return word + 's'
}

pub fn table_of[T]() string {
	mut name := ''
	$for a in T.attributes {
		$if a is Table {
			name = a.name
		}
	}
	return if name != '' { name } else { plural(snake(T.name)) }
}

pub fn model_name[T]() string {
	return T.name.all_after_last('.')
}

// columns_of lists the database columns for T's fields (relations excluded).
pub fn columns_of[T]() []string {
	mut cols := []string{}
	$for field in T.fields {
		mut col := field.name
		mut rel := false
		$for a in field.attributes {
			$if a is Column {
				col = a.name
			} $else $if a is HasMany {
				rel = true
			}
		}
		if !rel {
			cols << col
		}
	}
	return cols
}

// fill sets T's fields from a row, converting each value to the field's type.
pub fn fill[T](row db.Row) !T {
	mut m := T{}
	$for field in T.fields {
		mut col := field.name
		$for a in field.attributes {
			$if a is Column {
				col = a.name
			}
		}
		v := row.get(col)
		$if field.typ is i64 {
			m.$(field.name) = v.to_i64()
		} $else $if field.typ is int {
			m.$(field.name) = int(v.to_i64())
		} $else $if field.typ is f64 {
			m.$(field.name) = v.to_f64()
		} $else $if field.typ is bool {
			m.$(field.name) = v.to_bool()
		} $else $if field.typ is string {
			m.$(field.name) = v.to_str()
		} $else $if field.typ is time.Time {
			if !v.is_null() {
				m.$(field.name) = v.to_time()!
			}
		} $else $if field.typ is ?string {
			if !v.is_null() {
				m.$(field.name) = ?string(v.to_str())
			}
		} $else $if field.typ is ?i64 {
			if !v.is_null() {
				m.$(field.name) = ?i64(v.to_i64())
			}
		} $else $if field.typ is ?time.Time {
			if !v.is_null() {
				m.$(field.name) = ?time.Time(v.to_time()!)
			}
		}
	}
	return m
}

// values_of returns T's columns and values for an insert or update.
fn values_of[T](m T, skip_zero_id bool) ([]string, []db.Value) {
	mut cols := []string{}
	mut vals := []db.Value{}
	$for field in T.fields {
		mut col := field.name
		mut rel := false
		$for a in field.attributes {
			$if a is Column {
				col = a.name
			} $else $if a is HasMany {
				rel = true
			}
		}
		if !rel {
			$if field.typ is i64 {
				val := m.$(field.name)
				if !(skip_zero_id && field.name == 'id' && val == 0) {
					cols << col
					vals << db.Value(val)
				}
			} $else $if field.typ is int {
				cols << col
				vals << db.Value(i64(m.$(field.name)))
			} $else $if field.typ is f64 {
				cols << col
				vals << db.Value(m.$(field.name))
			} $else $if field.typ is bool {
				cols << col
				vals << db.Value(m.$(field.name))
			} $else $if field.typ is string {
				cols << col
				vals << db.Value(m.$(field.name))
			} $else $if field.typ is time.Time {
				cols << col
				vals << db.Value(m.$(field.name))
			} $else $if field.typ is ?string {
				cols << col
				vals << if s := m.$(field.name) { db.Value(s) } else { db.Value(db.Null{}) }
			} $else $if field.typ is ?i64 {
				cols << col
				vals << if s := m.$(field.name) { db.Value(s) } else { db.Value(db.Null{}) }
			} $else $if field.typ is ?time.Time {
				cols << col
				vals << if s := m.$(field.name) { db.Value(s) } else { db.Value(db.Null{}) }
			}
		}
	}
	return cols, vals
}

// Query[T] wraps the runtime builder and returns typed models.
pub struct Query[T] {
pub mut:
	q      db.Query
	eager  []string
}

pub fn query[T]() Query[T] {
	return Query[T]{
		q: db.table(table_of[T]())
	}
}

pub fn (mq Query[T]) where_eq(column string, value db.Value) Query[T] {
	return Query[T]{
		q:    mq.q.where_eq(column, value)
		eager: mq.eager
	}
}

pub fn (mq Query[T]) where(column string, op string, value db.Value) Query[T] {
	return Query[T]{
		q:    mq.q.where(column, op, value)
		eager: mq.eager
	}
}

pub fn (mq Query[T]) where_not_null(column string) Query[T] {
	return Query[T]{
		q:    mq.q.where_not_null(column)
		eager: mq.eager
	}
}

pub fn (mq Query[T]) latest(column string) Query[T] {
	return Query[T]{
		q:    mq.q.latest(column)
		eager: mq.eager
	}
}

pub fn (mq Query[T]) take(n int) Query[T] {
	return Query[T]{
		q:    mq.q.take(n)
		eager: mq.eager
	}
}

// with asks for a relationship to be eager loaded; chain it to add more.
// It takes one name rather than `...string`: in V 0.5.2 (3c1ca71), a
// variadic call on a generic struct's method fails to compile when another
// call is chained after it (`.with('a', 'b').get()`).
pub fn (mq Query[T]) with(relation string) Query[T] {
	mut w := mq.eager.clone()
	w << relation
	return Query[T]{
		q:    mq.q
		eager: w
	}
}

pub fn (mq Query[T]) get(mut conn db.Driver) ![]T {
	rows := mq.q.get(mut conn)!
	mut out := []T{cap: rows.len}
	for r in rows {
		out << fill[T](r)!
	}
	if mq.eager.len > 0 && out.len > 0 {
		load[T](mut conn, mut out, mq.eager)!
	}
	return out
}

pub fn (mq Query[T]) first(mut conn db.Driver) !T {
	items := mq.take(1).get(mut conn)!
	if items.len == 0 {
		return db.NotFoundError{
			model: model_name[T]()
		}
	}
	return items[0]
}

pub fn find[T](mut conn db.Driver, id i64) !T {
	return query[T]().where_eq('id', id).first(mut conn) or {
		if err is db.NotFoundError {
			return db.NotFoundError{
				model: model_name[T]()
				key:   id.str()
			}
		}
		return err
	}
}

// create inserts m, fills timestamps when the model has them, and sets its id.
pub fn create[T](mut conn db.Driver, mut m T) ! {
	now := time.utc()
	$for field in T.fields {
		$if field.typ is time.Time {
			if field.name in ['created_at', 'updated_at'] && m.$(field.name).year == 0 {
				m.$(field.name) = now
			}
		}
	}
	cols, vals := values_of[T](m, true)
	res := db.insert(mut conn, table_of[T](), cols, vals)!
	$for field in T.fields {
		$if field.typ is i64 {
			if field.name == 'id' {
				m.$(field.name) = res.last_id
			}
		}
	}
}

// related fetches rows of E whose foreign key is in ids, grouped by that key.
// The element type is inferred from the relationship field's array type.
fn related[E](_ []E, mut conn db.Driver, foreign_key string, ids []db.Value) !map[i64][]E {
	rows := db.table(table_of[E]()).where_in(foreign_key, ids).get(mut conn)!
	mut grouped := map[i64][]E{}
	for r in rows {
		grouped[r.get(foreign_key).to_i64()] << fill[E](r)!
	}
	return grouped
}

fn children_for[E](grouped map[i64][]E, key i64) []E {
	return grouped[key] or { []E{} }
}

fn load[T](mut conn db.Driver, mut items []T, relations []string) ! {
	// Read keys before the $for below: `item.id` inside the reflection loop
	// is rejected by V 0.5.2 (3c1ca71) ("no field named id").
	mut ids := []db.Value{}
	mut keys_by_index := []i64{}
	for item in items {
		ids << db.Value(item.id)
		keys_by_index << item.id
	}
	mut found := []string{}
	$for field in T.fields {
		if field.name in relations {
			mut fk := snake(T.name) + '_id'
			mut is_many := false
			$for a in field.attributes {
				$if a is HasMany {
					is_many = true
				} $else $if a is ForeignKey {
					fk = a.name
				}
			}
			if is_many {
				$if field.is_array {
					// Locals inferred inside $for get the wrong C type in
					// V 0.5.2 (3c1ca71), so results go straight into generic helpers.
					grouped := related(items[0].$(field.name), mut conn, fk, ids)!
					for idx, mut item in items {
						item.$(field.name) = children_for(grouped, keys_by_index[idx])
					}
				}
				found << field.name
			}
		}
	}
	for r in relations {
		if r !in found {
			panic('model: ${model_name[T]()} has no relationship "${r}"')
		}
	}
}
