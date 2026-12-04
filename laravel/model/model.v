// Module model maps the rows of a table to the values of a struct: a
// model. A model is a plain struct with an id field and a field for each
// column, and it needs no base struct:
//
//	struct Post {
//	pub mut:
//		id         i64
//		title      string
//		body       ?string
//		votes      i64
//		created_at time.Time
//		updated_at time.Time
//	}
//
//	posts := model.query[Post]().where_gt('votes', 100).latest('id').get(r)!
//	mut post := Post{title: 'My first post'}
//	model.create(r, mut post)!
//
// Its table is the struct's name in snake case, made plural: BlogPost is
// blog_posts. A table_name method names another:
//
//	fn (p Post) table_name() string { return 'articles' }
module model

import context
import time
import laravel.date
import laravel.db
import laravel.schema

// key_column is the column of a model's key.
const key_column = 'id'

// table_of returns the table of a model.
pub fn table_of[T]() string {
	holder := []T{len: 1}
	$for method in T.methods {
		$if method.name == 'table_name' {
			return holder[0].$method()
		}
	}
	return schema.table_name(name_of[T]())
}

// name_of returns a model's name, without its module.
fn name_of[T]() string {
	return T.name.all_after_last('.')
}

// columns_of returns the names of a model's columns, in its fields' order.
pub fn columns_of[T]() []string {
	return db.columns_of[T]().map(it.name)
}

// check_column refuses a column that a model doesn't have, so a misspelt
// name fails where it is written.
fn check_column[T](column string) ! {
	name := column.all_before('->').trim_space()
	columns := columns_of[T]()
	if name !in columns {
		return error('model: ${name_of[T]()} has no column "${name}": its columns are ${columns.join(', ')}')
	}
}

// stamp_time is the time a write stamps: now, in UTC, cut to the
// database's time precision, so the model holds the time the row stores.
fn stamp_time(ctx context.Context) !time.Time {
	return db.truncate(date.now(ctx).local_to_utc(), db.time_precision(ctx)!)
}

// stamp sets a model's updated_at, and its created_at when it is being
// created. With only_zero, a time the field already has is kept, so an
// import can keep the original times.
fn stamp[T](mut m T, at time.Time, created bool, only_zero bool) {
	$for field in T.fields {
		$if field.is_embed {
			stamp(mut m.$(field.name), at, created, only_zero)
		} $else $if field.typ is time.Time {
			if field.name == 'updated_at' || (created && field.name == 'created_at') {
				if !only_zero || db.is_zero(db.Value(m.$(field.name))) {
					m.$(field.name) = at
				}
			}
		} $else $if field.typ is ?time.Time {
			if field.name == 'updated_at' || (created && field.name == 'created_at') {
				current := m.$(field.name)
				if !only_zero || current == none {
					m.$(field.name) = at
				}
			}
		}
	}
}

// key_of returns the value of a model's key.
pub fn key_of[T](m T) db.Value {
	values := db.values_of(m)
	return values[key_column] or { db.null }
}

// keys returns the keys of models, for a query of the rows that refer to
// them: where_in('user_id', model.keys(users)).
pub fn keys[T](models []T) []db.Value {
	mut out := []db.Value{cap: models.len}
	for m in models {
		out << key_of(m)
	}
	return out
}

fn require_id[T](m T, operation string) ! {
	if db.is_zero(key_of(m)) {
		return error("model: ${operation} writes a ${name_of[T]()} that exists, but this one's id is zero: insert it with model.create")
	}
}

// find returns the model with a key. No such row is a NotFoundError,
// which web.fail answers with a 404.
pub fn find[T](ctx context.Context, key db.Value) !T {
	return query[T]().find(ctx, key)
}

// find_many returns the models with the keys given, and skips a key that
// has no row.
pub fn find_many[T](ctx context.Context, keys []db.Value) ![]T {
	return query[T]().find_many(ctx, keys)
}

// create inserts a model's row, and fills the model with what the
// database stored: its new key, its timestamps, and the defaults of the
// columns it left out.
pub fn create[T](ctx context.Context, mut m T) ! {
	stamp(mut m, stamp_time(ctx)!, true, true)
	all := db.values_of(m)
	mut values := db.Values{}
	for column in db.columns_of[T]() {
		value := all[column.name] or { db.null }
		if db.is_zero(value) && (column.fallback || column.name == key_column) {
			// The database assigns the key, and fills a column that
			// has a default.
			continue
		}
		values[column.name] = value
	}
	insert(ctx, mut m, values)!
}

// create_many inserts several models in one transaction: every one of
// them, or none. The list is left as it was when one fails.
pub fn create_many[T](ctx context.Context, mut models []T) ! {
	if models.len == 0 {
		return
	}
	mut created := models.clone()
	mut holder := &created
	db.transaction(ctx, fn [mut holder] [T](tx context.Context) ! {
		for i in 0 .. holder.len {
			mut one := (*holder)[i]
			create(tx, mut one)!
			(*holder)[i] = one
		}
	})!
	for i, one in created {
		models[i] = one
	}
}

// insert writes a row of values and reads it back into the model.
fn insert[T](ctx context.Context, mut m T, values db.Values) ! {
	table := table_of[T]()
	dialect := db.dialect_of(ctx)!
	returns := dialect in [.postgres, .sqlite]
	if values.len == 0 {
		// Every column is the key or has a default.
		if returns {
			rows := db.rows(ctx, 'insert into ${db.quote(dialect, table)} default values returning *')!
			db.merge(mut m, rows[0])!
			return
		}
		result := db.exec(ctx, 'insert into ${db.quote(dialect, table)} () values ()')!
		read_back(ctx, mut m, db.Value(result.last_insert_id))!
		return
	}
	if returns {
		db.merge(mut m, db.table(table).insert_returning_row(ctx, values)!)!
		return
	}
	if key := values[key_column] {
		db.table(table).insert(ctx, values)!
		read_back(ctx, mut m, key)!
		return
	}
	id := db.table(table).insert_get_id(ctx, values)!
	read_back(ctx, mut m, db.Value(id))!
}

// read_back fills a model from its row, read from the writer: a read
// replica may not have it yet.
fn read_back[T](ctx context.Context, mut m T, key db.Value) ! {
	rows := db.table(table_of[T]()).where(key_column, '=', key).limit(1).rows(db.writer(ctx))!
	if rows.len == 0 {
		return db.NotFoundError{
			table: table_of[T]()
		}
	}
	db.merge(mut m, rows[0])!
}

// save writes every column of a model to its row, and sets updated_at.
// update writes only the columns you name.
pub fn save[T](ctx context.Context, mut m T) ! {
	require_id(m, 'save')!
	stamp(mut m, stamp_time(ctx)!, false, false)
	mut values := db.values_of(m)
	values.delete(key_column)
	values.delete('created_at')
	write(ctx, mut m, values, []string{})!
}

// update writes the columns named to a model's row, sets updated_at, and
// reads those columns back into the model. The model's other fields stay
// as they are, and a column that already holds its value isn't written:
//
//	model.update(r, mut post, {'title': 'A better title'})!
pub fn update[T](ctx context.Context, mut m T, values db.Values) ! {
	require_id(m, 'update')!
	current := db.values_of(m)
	mut dirty := db.Values{}
	for column, value in values {
		check_column[T](column)!
		held := current[column] or { db.null }
		if value is db.Raw || column.contains('->') || !db.same_value(held, value) {
			dirty[column] = value
		}
	}
	if dirty.len == 0 {
		return
	}
	mut returned := []string{}
	for column, _ in dirty {
		name := column.all_before('->').trim_space()
		if name !in returned {
			returned << name
		}
	}
	if 'updated_at' in columns_of[T]() && 'updated_at' !in dirty {
		dirty['updated_at'] = db.Value(stamp_time(ctx)!)
		returned << 'updated_at'
	}
	returned.sort()
	write(ctx, mut m, dirty, returned)!
}

// write updates a model's row and reads the row's columns back, or only
// those named.
fn write[T](ctx context.Context, mut m T, values db.Values, returned []string) ! {
	if values.len == 0 {
		return
	}
	table := table_of[T]()
	mut row := db.table(table).where(key_column, '=', key_of(m))
	if returned.len > 0 {
		row = row.select(...returned)
	}
	if db.dialect_of(ctx)! in [.postgres, .sqlite] {
		rows := row.update_returning_rows(ctx, values)!
		if rows.len == 0 {
			return db.NotFoundError{
				table: table
			}
		}
		db.merge(mut m, rows[0])!
		return
	}
	row.update(ctx, values)!
	rows := row.limit(1).rows(db.writer(ctx))!
	if rows.len == 0 {
		return db.NotFoundError{
			table: table
		}
	}
	db.merge(mut m, rows[0])!
}

// increment adds to a column in the database, so two requests at once
// both count, and reads the new value into the model.
pub fn increment[T](ctx context.Context, mut m T, column string, by i64) ! {
	check_column[T](column)!
	quoted := db.quote(db.dialect_of(ctx)!, column)
	update(ctx, mut m, {
		column: db.raw('${quoted} + ?', by)
	})!
}

// decrement subtracts from a column in the database.
pub fn decrement[T](ctx context.Context, mut m T, column string, by i64) ! {
	increment(ctx, mut m, column, -by)!
}

// delete removes a model's row. A row that is gone already is a
// NotFoundError.
pub fn delete[T](ctx context.Context, m T) ! {
	table := table_of[T]()
	deleted := db.table(table).where(key_column, '=', key_of(m)).delete(ctx)!
	if deleted == 0 {
		return db.NotFoundError{
			table: table
		}
	}
}

// destroy deletes the models with the keys given, one at a time in a
// transaction, and returns how many it deleted.
pub fn destroy[T](ctx context.Context, keys ...db.Value) !i64 {
	if keys.len == 0 {
		return 0
	}
	return db.transaction_value[i64](ctx, fn [keys] [T](tx context.Context) !i64 {
		found := query[T]().where_in(key_column, keys).get(tx)!
		for one in found {
			delete(tx, one)!
		}
		return i64(found.len)
	})
}

// refresh reads a model's row again into the model.
pub fn refresh[T](ctx context.Context, mut m T) ! {
	m = fresh(ctx, m)!
}

// fresh returns a model's row as it is now, and leaves the model alone.
pub fn fresh[T](ctx context.Context, m T) !T {
	return query[T]().where(key_column, '=', key_of(m)).first(ctx)
}

// same reports whether two models are the same row: both have a key, and
// the keys are equal.
pub fn same[T](a T, b T) bool {
	left := key_of(a)
	right := key_of(b)
	return !db.is_zero(left) && db.same_value(left, right)
}
