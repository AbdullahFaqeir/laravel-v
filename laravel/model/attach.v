module model

import context
import time
import laravel.db

// Changes are the keys that sync, sync_with and toggle attached,
// detached, and kept with new join-row values.
pub struct Changes[K] {
pub mut:
	attached []K
	detached []K
	updated  []K
}

// Join is the join table of one model's relationship: the rows that link
// the model to its related models.
struct Join {
	table          string
	parent_column  string
	related_column string
	key            db.Value
	// morph_column and morph are a polymorphic join table's type column
	// and the value it holds for this relationship.
	morph_column string
	morph        string
	// created_at and updated_at are the join row's timestamp columns,
	// when its model declares them.
	created_at string
	updated_at string
	// scoped is the query of the related rows that a scoped relationship
	// holds, whose writes change only those rows' join rows.
	scoped      ?db.Query
	related_key string
}

// join_of returns the join table of a model's relationship, for a write.
fn join_of[T](m T, relation string, operation string) !Join {
	s := schema_of[T]()!
	r := s.relation(relation)!
	if !r.kind.joined() {
		return error('model: ${operation} writes a join table, but ${s.name}\'s ${relation} is a ${r.kind.mark()} relationship, not BelongsToMany, MorphToMany, or MorphedByMany')
	}
	require_id(m, operation)!
	target := r.related()!
	key := db.normalize(key_of(m))
	mut scoped := ?db.Query(none)
	if r.scope != '' {
		scoped = r.rows(s, target, none)!.where(r.keys(s, target)!.remote, '=', key)
	}
	morph_column, morph := r.join_morph(s, target)
	return Join{
		morph_column:   morph_column
		morph:          morph
		created_at:     if 'created_at' in target.join_columns { 'created_at' } else { '' }
		updated_at:     if 'updated_at' in target.join_columns { 'updated_at' } else { '' }
		table:          r.join_table(s, target)
		parent_column:  r.parent_column_for(s)
		related_column: r.related_column_for(target)
		key:            key
		scoped:         scoped
		related_key:    target.table + '.' + target.key
	}
}

// rows is a query of the model's rows of the join table.
fn (j Join) rows() db.Query {
	mut q := db.table(j.table).where(j.parent_column, '=', j.key)
	if j.morph_column != '' {
		q = q.where(j.morph_column, '=', j.morph)
	}
	return q
}

// held is a query of the join rows that the relationship holds: all of
// the model's, or those of the related rows its scope keeps.
fn (j Join) held(ctx context.Context) !db.Query {
	scoped := j.scoped or { return j.rows() }
	kept := scoped.pluck[db.Value](ctx, j.related_key)!
	return j.rows().where_in(j.related_column, kept)
}

fn same_columns(a db.Values, b db.Values) bool {
	if a.len != b.len {
		return false
	}
	for column, _ in a {
		if column !in b {
			return false
		}
	}
	return true
}

// insert links the model to the related models with the keys given, each
// with its own values for the join row's other columns.
fn (j Join) insert(ctx context.Context, keys []db.Value, values []db.Values) ! {
	mut rows := []db.Values{}
	at := db.Value(stamp_time(ctx)!)
	for i, key in keys {
		mut row := db.Values{}
		if i < values.len {
			for column, value in values[i] {
				row[column] = value
			}
		}
		row[j.parent_column] = j.key
		row[j.related_column] = key
		if j.morph_column != '' {
			row[j.morph_column] = db.Value(j.morph)
		}
		for column in [j.created_at, j.updated_at] {
			if column != '' && column !in row {
				row[column] = at
			}
		}
		// Rows with different columns can't share a statement.
		if rows.len > 0 && !same_columns(rows[0], row) {
			db.table(j.table).insert_many(ctx, rows)!
			rows = []db.Values{}
		}
		rows << row
	}
	if rows.len > 0 {
		db.table(j.table).insert_many(ctx, rows)!
	}
}

// update sets columns of the join row that links the model to one
// related model.
fn (j Join) update(ctx context.Context, key db.Value, given db.Values) ! {
	mut values := given.clone()
	if j.updated_at != '' && j.updated_at !in values {
		values[j.updated_at] = db.Value(stamp_time(ctx)!)
	}
	rows := j.held(ctx)!
	rows.where(j.related_column, '=', key).update(ctx, values)!
}

// as_values makes keys of any one type into values for a query.
fn as_values[K](keys []K) []db.Value {
	mut out := []db.Value{cap: keys.len}
	for key in keys {
		out << db.Value(key)
	}
	return out
}

// related_key is the key of a related model, or a key as it is.
fn related_key[K](key K, operation string) !db.Value {
	$if K is time.Time {
		return db.Value(key)
	} $else $if K is $struct {
		require_id(key, operation)!
		return key_of(key)
	} $else {
		return db.Value(key)
	}
}

// related_keys are the keys of related models, or keys as they are.
fn related_keys[K](keys []K, operation string) ![]db.Value {
	mut out := []db.Value{cap: keys.len}
	for key in keys {
		out << related_key(key, operation)!
	}
	return out
}

fn text_of[K](key K) string {
	text, _ := key_string(db.Value(key))
	return text
}

// distinct returns keys without the ones that repeat an earlier key.
fn distinct[K](keys []K) []K {
	mut seen := map[string]bool{}
	mut out := []K{}
	for key in keys {
		text := text_of(key)
		if text !in seen {
			seen[text] = true
			out << key
		}
	}
	return out
}

fn key_set[K](keys []K) map[string]bool {
	mut set := map[string]bool{}
	for key in keys {
		set[text_of(key)] = true
	}
	return set
}

// attach links a model to related models through its join table, by
// their keys or the models themselves:
//
//	model.attach(r, post, 'tags', [tag.id, other.id])!
//	model.attach(r, post, 'tags', [tag, other])!
//
// A key that is linked already breaks the join table's unique index, if
// it has one: sync and toggle link only the keys that aren't.
pub fn attach[T, K](ctx context.Context, m T, relation string, keys []K) ! {
	j := join_of(m, relation, 'attach')!
	j.insert(ctx, related_keys(keys, 'attach')!, []db.Values{})!
}

// attach_with links a model to related models, each with values for the
// join row's other columns:
//
//	model.attach_with(r, post, 'tags', {tag.id: db.Values({'pinned': true})})!
pub fn attach_with[T, K](ctx context.Context, m T, relation string, links map[K]db.Values) ! {
	j := join_of(m, relation, 'attach_with')!
	mut keys := links.keys()
	keys.sort()
	mut values := []db.Values{cap: keys.len}
	for key in keys {
		values << db.resolve_values(links[key] or { db.Values{} })
	}
	j.insert(ctx, as_values(keys), values)!
}

// attach_one links a model to one related model, given by its key or
// itself, with values for the join row's other columns, as attach_with
// does for several keys of one type.
pub fn attach_one[T, K](ctx context.Context, m T, relation string, key K, values db.Values) ! {
	j := join_of(m, relation, 'attach_one')!
	j.insert(ctx, [related_key(key, 'attach_one')!], [db.resolve_values(values)])!
}

// update_join_row sets columns of the join row that links a model to one
// related model, given by its key or itself.
pub fn update_join_row[T, K](ctx context.Context, m T, relation string, key K, given db.Values) ! {
	j := join_of(m, relation, 'update_join_row')!
	values := db.resolve_values(given)
	if values.len == 0 {
		return
	}
	j.update(ctx, related_key(key, 'update_join_row')!, values)!
}

// detach removes the links between a model and the related models given
// by their keys or themselves, and returns how many it removed.
pub fn detach[T, K](ctx context.Context, m T, relation string, keys []K) !i64 {
	j := join_of(m, relation, 'detach')!
	if keys.len == 0 {
		return 0
	}
	rows := j.held(ctx)!
	return rows.where_in(j.related_column, related_keys(keys, 'detach')!).delete(ctx)
}

// sync makes the keys given the only related models a model is linked
// to: it detaches the others, attaches the ones that aren't linked, and
// returns what it changed.
pub fn sync[T, K](ctx context.Context, m T, relation string, keys []K) !Changes[K] {
	return relink(ctx, m, relation, 'sync', keys, map[string]db.Values{}, false, false)
}

// sync_with is sync with values for each join row's other columns. A key
// that stays linked gets its values too.
pub fn sync_with[T, K](ctx context.Context, m T, relation string, links map[K]db.Values) !Changes[K] {
	mut keys := links.keys()
	keys.sort()
	mut values := map[string]db.Values{}
	for key in keys {
		values[text_of(key)] = db.resolve_values(links[key] or { db.Values{} })
	}
	return relink(ctx, m, relation, 'sync_with', keys, values, true, false)
}

// toggle detaches the keys given that are linked, and attaches the
// others.
pub fn toggle[T, K](ctx context.Context, m T, relation string, keys []K) !Changes[K] {
	return relink(ctx, m, relation, 'toggle', keys, map[string]db.Values{}, false, true)
}

// relink reads the keys a model is linked to and changes them, in one
// transaction.
fn relink[T, K](ctx context.Context, m T, relation string, operation string, keys []K, values map[string]db.Values, with_values bool, toggling bool) !Changes[K] {
	j := join_of(m, relation, operation)!
	mut changes := Changes[K]{}
	mut target := &changes
	db.transaction(ctx, fn [j, keys, values, with_values, toggling, mut target] [K](tx context.Context) ! {
		rows := j.held(tx)!
		linked := rows.order_by(j.related_column).pluck[K](tx, j.related_column)!
		mut made := Changes[K]{}
		is_linked := key_set(linked)
		if toggling {
			for key in distinct(keys) {
				if text_of(key) in is_linked {
					made.detached << key
				} else {
					made.attached << key
				}
			}
		} else {
			wanted := key_set(keys)
			for key in linked {
				if text_of(key) !in wanted {
					made.detached << key
				}
			}
			for key in distinct(keys) {
				if text_of(key) !in is_linked {
					made.attached << key
				} else if with_values && (values[text_of(key)] or { db.Values{} }).len > 0 {
					made.updated << key
				}
			}
		}
		if made.detached.len > 0 {
			rows.where_in(j.related_column, as_values(made.detached)).delete(tx)!
		}
		mut extra := []db.Values{}
		if with_values {
			for key in made.attached {
				extra << values[text_of(key)] or { db.Values{} }
			}
		}
		j.insert(tx, as_values(made.attached), extra)!
		for key in made.updated {
			j.update(tx, db.Value(key), values[text_of(key)] or { db.Values{} })!
		}
		unsafe {
			*target = made
		}
	})!
	return changes
}
