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
import strconv
import time
import laravel.date
import laravel.db
import laravel.event
import laravel.schema
import laravel.str

// key_column is the column of a model's key.
const key_column = 'id'

// table_of returns the table of a model.
pub fn table_of[T]() string {
	$if T is TableNamer {
		holder := []T{len: 1}
		return holder[0].table_name()
	}
	return schema.table_name(name_of[T]())
}

// TableNamer is a model that names its table.
pub interface TableNamer {
	table_name() string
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

// key_generator returns what makes a model's key when an insert has
// none: 'uuid' for an id marked @[laravel.db.Uuid], 'ulid' for one marked
// @[laravel.db.Ulid], and '' for a key the database assigns.
fn key_generator[T]() !string {
	for column in db.columns_of[T]() {
		if column.name == key_column && column.generate != '' {
			if !column.text {
				mark := if column.generate == 'ulid' { 'Ulid' } else { 'Uuid' }
				return error('model: ${name_of[T]()}.${column.field} is marked @[laravel.db.${mark}], which makes text, so its type must be string')
			}
			return column.generate
		}
	}
	return ''
}

// generate_key returns a new key for a model whose id asks for one, and
// whether it does.
fn generate_key[T]() !(db.Value, bool) {
	kind := key_generator[T]()!
	if kind == '' {
		return db.null, false
	}
	return new_key(kind), true
}

// new_key makes a key of a kind: a ULID, or a version 7 UUID.
fn new_key(kind string) db.Value {
	if kind == 'ulid' {
		return db.Value(str.ulid())
	}
	return db.Value(str.uuid7())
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
	refuse_join_row[T]('create')!
	if !has_hook[T]('creating') {
		create_row(ctx, mut m)!
		dispatch_event(ctx, Created[T]{
			model: m
		})!
		return
	}
	// The hook and the insert share a transaction. The model keeps what
	// the hook set even when the insert fails.
	mut one := m
	mut target := &one
	db.transaction(ctx, fn [mut target] [T](tx context.Context) ! {
		mut held := *target
		run_creating(tx, mut held)!
		create_row(tx, mut held) or {
			unsafe {
				*target = held
			}
			return err
		}
		unsafe {
			*target = held
		}
		dispatch_event(tx, Created[T]{
			model: held
		})!
	}) or {
		m = one
		return err
	}
	m = one
}

// create_row sets a model's timestamps and inserts it.
fn create_row[T](ctx context.Context, mut m T) ! {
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
	refuse_join_row[T]('create_many')!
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
fn insert[T](ctx context.Context, mut m T, given db.Values) ! {
	mut values := db.seal_plain[T](given, name_of[T]())!.clone()
	if key_column !in values {
		key, generated := generate_key[T]()!
		if generated {
			values[key_column] = key
		}
	}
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
	refuse_join_row[T]('save')!
	require_id(m, 'save')!
	stamp(mut m, stamp_time(ctx)!, false, false)
	mut values := db.values_of(m)
	values.delete(key_column)
	values.delete('created_at')
	if !event.has_listeners[Updated[T]](ctx) {
		updating(ctx, mut m, values, false, none)!
		return
	}
	// The Updated event lists the changes, so the row as it was is read,
	// locked, in a transaction with the write.
	mut one := m
	mut target := &one
	db.transaction(ctx, fn [mut target, values] [T](tx context.Context) ! {
		mut held := *target
		before := query[T]().where(key_column, '=', key_of(held)).lock_for_update().first(tx)!
		updating(tx, mut held, values, false, before)!
		unsafe {
			*target = held
		}
	})!
	m = one
}

// update writes the columns named to a model's row, sets updated_at, and
// reads those columns back into the model. The model's other fields stay
// as they are, and a column that already holds its value isn't written:
//
//	model.update(r, mut post, {'title': 'A better title'})!
pub fn update[T](ctx context.Context, mut m T, given db.Values) ! {
	refuse_join_row[T]('update')!
	require_id(m, 'update')!
	values := db.resolve_values(given)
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
	if 'updated_at' in columns_of[T]() && 'updated_at' !in dirty {
		dirty['updated_at'] = db.Value(stamp_time(ctx)!)
	}
	before := m
	updating(ctx, mut m, dirty, true, before)!
}

// updating writes values to a model's row, after its updating hook when
// it has one, in a transaction with the write. With named it reads back
// only the columns it writes, and otherwise every column. Given the model
// as its row was, it then dispatches an Updated event.
fn updating[T](ctx context.Context, mut m T, values db.Values, named bool, before ?T) ! {
	if !has_hook[T]('updating') {
		write_updated(ctx, mut m, values, named, before)!
		return
	}
	mut one := m
	mut target := &one
	db.transaction(ctx, fn [mut target, values, named, before] [T](tx context.Context) ! {
		mut held := *target
		mut changed := values.clone()
		run_updating(tx, mut held, mut changed)!
		for column, _ in changed {
			check_column[T](column)!
		}
		write_updated(tx, mut held, changed, named, before)!
		unsafe {
			*target = held
		}
	})!
	m = one
}

// write_updated writes values to a model's row and, given the model as
// its row was, dispatches an Updated event.
fn write_updated[T](ctx context.Context, mut m T, values db.Values, named bool, before ?T) ! {
	if values.len == 0 {
		return
	}
	write_values(ctx, mut m, values, named)!
	was := before or { return }
	dispatch_event(ctx, Updated[T]{
		model:   m
		changes: changes(was, m, values)
	})!
}

// write_values updates a model's row with values, and reads back the
// columns they name, or every column.
fn write_values[T](ctx context.Context, mut m T, values db.Values, named bool) ! {
	mut returned := []string{}
	if named {
		for column, _ in values {
			name := column.all_before('->').trim_space()
			if name !in returned {
				returned << name
			}
		}
		returned.sort()
	}
	write(ctx, mut m, values, returned)!
}

// write updates a model's row and reads the row's columns back, or only
// those named.
fn write[T](ctx context.Context, mut m T, given db.Values, returned []string) ! {
	if given.len == 0 {
		return
	}
	values := db.seal_plain[T](given, name_of[T]())!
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
	refuse_join_row[T]('delete')!
	if !has_hook[T]('deleting') {
		remove(ctx, m)!
		dispatch_event(ctx, Deleted[T]{
			model: m
		})!
		return
	}
	db.transaction(ctx, fn [m] [T](tx context.Context) ! {
		mut held := m
		run_deleting(tx, mut held)!
		remove(tx, held)!
		dispatch_event(tx, Deleted[T]{
			model: held
		})!
	})!
}

// remove deletes a model's row.
fn remove[T](ctx context.Context, m T) ! {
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
	refuse_join_row[T]('destroy')!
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
	refuse_join_row[T]('refresh')!
	m = query[T]().with(held_relations(m)).where(key_column, '=', key_of(m)).first(ctx)!
}

// held_relations names the relationships whose fields hold a value.
fn held_relations[T](m T) []string {
	mut held := []string{}
	$for field in T.fields {
		$if field.typ is $option {
			if mark_of(field.attrs) != '' && is_held(m.$(field.name)) {
				held << field.name
			}
		}
	}
	return held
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

// replicate returns a copy of a model to insert as a new row, without its
// id and its timestamps:
//
//	mut billing := model.replicate(shipping)
//	billing.kind = 'billing'
//	model.create(r, mut billing)!
pub fn replicate[T](m T) T {
	mut copied := m
	holder := []T{len: 1}
	clear(mut copied, holder[0])
	return copied
}

// clear sets a model's id and timestamps to those of a zero model, and
// empties its relationships and their counts, which belong to the row
// it was copied from.
fn clear[T](mut m T, zero T) {
	$for field in T.fields {
		$if field.is_embed {
			clear(mut m.$(field.name), zero.$(field.name))
		} $else {
			if field.name in [key_column, 'created_at', 'updated_at'] || db.is_relation(field.attrs) {
				m.$(field.name) = zero.$(field.name)
			}
		}
	}
}

// first_or_create returns the first model whose columns hold the
// attributes, or creates one from the attributes and the values when
// there is none. It also reports whether it created one:
//
//	user, created := model.first_or_create[User](r, {'email': email}, {'name': name})!
//
// Put a unique index on the attributes' columns, so two requests at once
// can't both create the row: the one that loses returns the other's row.
pub fn first_or_create[T](ctx context.Context, attributes db.Values, given db.Values) !(T, bool) {
	values := db.resolve_values(given)
	mut found := query[T]()
	mut names := attributes.keys()
	names.sort()
	for column in names {
		check_column[T](column)!
		found = found.where(column, '=', attributes[column] or { db.null })
	}
	for column, _ in values {
		check_column[T](column)!
	}
	// A read replica may not have the row yet.
	on_writer := db.writer(ctx)
	if existing := found.first(on_writer) {
		return existing, false
	} else {
		if !db.is_not_found(err) {
			return err
		}
	}

	mut row := attributes.clone()
	for column, value in values {
		row[column] = value
	}
	at := db.Value(stamp_time(ctx)!)
	columns := columns_of[T]()
	for column in ['created_at', 'updated_at'] {
		if column in columns && column !in row {
			row[column] = at
		}
	}
	mut holder := []T{len: 1}
	mut created := holder[0]
	if has_hook[T]('creating') || db.in_transaction(ctx) {
		// On PostgreSQL a statement that fails ends the transaction it is
		// in, so inside one the insert runs in a savepoint. A creating
		// hook runs in a transaction with the insert.
		mut target := &created
		db.transaction(ctx, fn [mut target, row] [T](tx context.Context) ! {
			mut one := *target
			insert(tx, mut one, creating_row(tx, mut one, row)!)!
			unsafe {
				*target = one
			}
			dispatch_event(tx, Created[T]{
				model: one
			})!
		}) or { return raced(found, on_writer, err) }
		return created, true
	}
	insert(ctx, mut created, row) or { return raced(found, on_writer, err) }
	dispatch_event(ctx, Created[T]{
		model: created
	})!
	return created, true
}

// raced returns the row that another request created first, which made
// this one's insert break a unique index.
fn raced[T](found Builder[T], ctx context.Context, failure IError) !(T, bool) {
	if db.is_unique_violation(failure) {
		// MySQL's plain reads in a transaction see the rows as of its
		// first read, so only a locking read sees a row that another
		// request has committed since.
		if existing := found.shared_lock().first(ctx) {
			return existing, false
		}
	}
	return failure
}

// update_or_create updates the first model whose columns hold the
// attributes with the values, or creates one from both when there is
// none. It also reports whether it created one.
pub fn update_or_create[T](ctx context.Context, attributes db.Values, given db.Values) !(T, bool) {
	values := db.resolve_values(given)
	mut m, created := first_or_create[T](ctx, attributes, values)!
	if created || values.len == 0 {
		return m, created
	}
	update(ctx, mut m, values)!
	return m, false
}

// rows_of returns the rows that insert models, with their timestamps set
// unless they are already, and the columns every row has. The id and the
// columns that have a database default are left out when they are zero
// in every model.
fn rows_of[T](ctx context.Context, models []T) !([]string, []db.Values) {
	at := stamp_time(ctx)!
	mut all := []db.Values{cap: models.len}
	for m in models {
		mut one := m
		stamp(mut one, at, true, true)
		mut values := db.values_of(one)
		if db.is_zero(values[key_column] or { db.null }) {
			key, generated := generate_key[T]()!
			if generated {
				values[key_column] = key
			}
		}
		all << values
	}
	mut columns := []string{}
	for column in db.columns_of[T]() {
		optional := column.fallback || column.name == key_column
		if !optional || all.any(!db.is_zero(it[column.name] or { db.null })) {
			columns << column.name
		}
	}
	mut rows := []db.Values{cap: all.len}
	for values in all {
		mut row := db.Values{}
		for column in columns {
			row[column] = values[column] or { db.null }
		}
		rows << row
	}
	return columns, rows
}

// upsert inserts models, and updates the rows that already hold a
// model's unique columns, which must have a unique index. It returns the
// number of rows the database reports as affected.
//
//	model.upsert(r, flights, ['departure', 'destination'], 'price')!
//
// Name the columns to overwrite; without any, every column is, except the
// id, created_at and the unique columns.
pub fn upsert[T](ctx context.Context, models []T, unique []string, update ...string) !i64 {
	refuse_join_row[T]('upsert')!
	for column in unique {
		check_column[T](column)!
	}
	for column in update {
		check_column[T](column)!
	}
	if models.len == 0 {
		return 0
	}
	columns, rows := rows_of(ctx, models)!
	mut overwritten := []string{}
	for column in update {
		overwritten << column
	}
	if update.len == 0 {
		overwritten = columns.filter(it != key_column && it != 'created_at' && it !in unique)
	}
	if 'updated_at' in columns_of[T]() && 'updated_at' !in overwritten {
		overwritten << 'updated_at'
	}
	return db.table(table_of[T]()).upsert(ctx, rows, unique, overwritten)
}

// max_bindings is the most values insert_many binds in one statement.
// SQLite allows 32,766, and PostgreSQL and MySQL 65,535.
const max_bindings = 30_000

// insert_many inserts models with statements of many rows each, in one
// transaction: the way to insert thousands of rows. It leaves the models
// as they are, so their ids stay zero.
pub fn insert_many[T](ctx context.Context, models []T) ! {
	refuse_join_row[T]('insert_many')!
	if models.len == 0 {
		return
	}
	columns, rows := rows_of(ctx, models)!
	width := if columns.len > 0 { columns.len } else { 1 }
	size := if max_bindings / width > 0 { max_bindings / width } else { 1 }
	table := table_of[T]()
	db.transaction(ctx, fn [rows, size, table] (tx context.Context) ! {
		for start := 0; start < rows.len; start += size {
			end := if start + size < rows.len { start + size } else { rows.len }
			db.table(table).insert_many(tx, rows[start..end])!
		}
	})!
}

// parse_key reads a key that arrived as text, from a URL, as the type of
// the model's id field. It returns none for text that field can't hold.
fn parse_key[T](text string) ?db.Value {
	return parse_column[T](key_column, text)
}

fn whole_key(text string, bits int) ?db.Value {
	if text == '' || text.starts_with('+') {
		return none
	}
	n := strconv.parse_int(text, 10, bits) or { return none }
	return db.Value(n)
}

// refuse_join_row refuses a write of a type that holds a model with its
// join row: the write is the model's own.
fn refuse_join_row[T](operation string) ! {
	holder := []T{len: 1}
	join_field, _ := join_row_of(holder[0])
	if join_field == '' {
		return
	}
	s := schema_of[T]()!
	return error('model: ${operation} takes a model, but ${s.holder} holds a ${s.name} with its join row: pass the ${s.name} it embeds, such as x.${s.name}')
}

// check_key reports whether M is a model the queue can store by its key:
// a struct with an id column, as the Go port's model.KeyField.
pub fn check_key[M]() ! {
	$if M is $struct {
		if key_column !in columns_of[M]() {
			return error("model: a model's key is its id field, but ${typeof[M]().name} has no id field")
		}
		return
	} $else {
		return error('model: a model is a struct with an id field, but ${typeof[M]().name} isn\'t a struct')
	}
}

// relation_marks are the attributes of the fields a relationship or an
// aggregate of one fills.
const relation_marks = ['BelongsTo', 'HasOne', 'HasMany', 'BelongsToMany', 'HasOneThrough',
	'HasManyThrough', 'MorphTo', 'MorphOne', 'MorphMany', 'MorphToMany', 'MorphedByMany',
	'WithCount', 'WithSum', 'WithAvg', 'WithMin', 'WithMax', 'WithExists']

// without_relations returns a copy of m with its relationships, and the
// aggregates of them, left empty, as the Go port's
// model.WithoutRelations: what a queued job's model holds when it's read
// back.
pub fn without_relations[M](m M) M {
	mut out := m
	$if M is $struct {
		$for field in M.fields {
			mut related := false
			for mark in relation_marks {
				if meta.has(field.attrs, mark) {
					related = true
				}
			}
			if related {
				$if field.is_option {
					out.$(field.name) = none
				} $else {
					out.$(field.name) = zero_like(out.$(field.name))
				}
			}
		}
	}
	return out
}

fn zero_like[F](_ F) F {
	return []F{len: 1}[0]
}
