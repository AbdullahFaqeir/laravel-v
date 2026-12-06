module db

import context
import strconv
import time
import x.json2
import laravel.crypt
import laravel.date as civil
import laravel.meta
import laravel.numeric

// TextValue is a type a column stores as text, such as a UUID or an IP
// address: the Go port's types with text methods. Bind one with
// db.value_of, and give the type a from_db_text method to read it.
pub interface TextValue {
	db_text() string
}

// TextScanner is a type that reads itself from a column's text:
//
//	fn (mut id Uuid) from_db_text(text string) ! {
//		id = uuid.parse(text)!
//	}
pub interface TextScanner {
mut:
	from_db_text(text string) !
}

// Row is one row of a result: its columns' names and values, in order.
pub struct Row {
pub:
	columns []string
	values  []Value
	// ctx is the context of the query that read the row, which gives
	// the encrypter that crypt.Encrypted columns decrypt with.
	ctx ?context.Context
}

// get returns a column's value, or none when the row has no such column.
// When a join brings two columns of the same name, the last one wins, as
// it does in Laravel: select the columns you want, or give one an alias.
pub fn (r Row) get(column string) ?Value {
	for i := r.columns.len - 1; i >= 0; i-- {
		if r.columns[i] == column {
			return r.values[i]
		}
	}
	return none
}

// Column names the column a field reads, when it isn't the field's name:
// `email string @[laravel.db.Column(name: 'email_address')]`. An attribute
// is written with its module's whole path.
@[attribute]
pub struct Column {
pub:
	name string
}

// Default marks a column that has a default in the database:
// `status string @[laravel.db.Default]`. A model created with the field
// left at its zero value leaves the column out, so the database fills
// it, and then reads the stored value back into the field.
@[attribute]
pub struct Default {}

// DefaultColumn is Default for a column that isn't named after its
// field: `status string @[laravel.db.DefaultColumn(name: 'state')]`.
@[attribute]
pub struct DefaultColumn {
pub:
	name string
}

// Uuid marks a model's string id that an insert fills with a version 7
// UUID when it is empty: `id string @[laravel.db.Uuid]`. The ids sort by
// the time they were made.
@[attribute]
pub struct Uuid {}

// Ulid marks a model's string id that an insert fills with a ULID when it
// is empty: `id string @[laravel.db.Ulid]`.
@[attribute]
pub struct Ulid {}

// Skip marks a field that isn't a column: `unread int @[laravel.db.Skip]`.
@[attribute]
pub struct Skip {}

// Embed marks a struct field whose own fields are columns, named after
// the field: `total Money @[laravel.db.Embed]` reads total_amount and
// total_currency. A prefix takes the place of the field's name:
// `refunded Money @[laravel.db.Embed(prefix: 'refund')]` reads
// refund_amount and refund_currency.
@[attribute]
pub struct Embed {
pub:
	prefix string
}

// JsonColumn marks a field that a JSON column fills, whatever the field's
// type: a list, a map or a struct of your own. A column that may be NULL
// takes an optional field.
//
//	struct Account {
//		id          i64
//		steps       []string     @[laravel.db.JsonColumn]
//		preferences ?Preferences @[laravel.db.JsonColumn]
//	}
//
// To write one, wrap the value: `'steps': db.json(steps)`. A name reads
// another column: `@[laravel.db.JsonColumn(name: 'prefs')]`.
@[attribute]
pub struct JsonColumn {
pub:
	name string
}

// decode_json reads a JSON column's text into a field: a list, a map or
// a struct, or an optional one.
fn decode_json[F](mut dest F, v Value, column string, field string) ! {
	mut text := ''
	if v is string {
		text = v
	} else if v is []u8 {
		text = v.bytestr()
	} else if v !is Null {
		return error('db: a JSON column holds text, but ${column} holds a ${v.type_name()}')
	}
	$if F is $option {
		if v is Null {
			dest = none
			return
		}
		dest = decode_json_as(dest, text, column, field)!
	} $else {
		if v is Null {
			return error("db: the column ${column} is NULL, which ${field} can't hold: declare the field as an optional, such as ?[]string")
		}
		$if F is $array {
			dest = json2.decode[F](text) or { return not_json(column, field, err) }
		} $else $if F is $map {
			dest = json2.decode[F](text) or { return not_json(column, field, err) }
		} $else $if F is time.Time {
			return error('db: ${field} is a time, which @[laravel.db.JsonColumn] can\'t fill: it is for a list, a map or a struct')
		} $else $if F is $struct {
			dest = json2.decode[F](text) or { return not_json(column, field, err) }
		} $else {
			return error('db: ${field} is a ${typeof(dest).name}, which @[laravel.db.JsonColumn] can\'t fill: it is for a list, a map or a struct')
		}
	}
}

// decode_json_as decodes text as the type an optional field holds.
fn decode_json_as[B](_ ?B, text string, column string, field string) !B {
	$if B is $array {
		return json2.decode[B](text) or { return not_json(column, field, err) }
	} $else $if B is $map {
		return json2.decode[B](text) or { return not_json(column, field, err) }
	} $else $if B is time.Time {
		return error('db: ${field} is a time, which @[laravel.db.JsonColumn] can\'t fill: it is for a list, a map or a struct')
	} $else $if B is $struct {
		return json2.decode[B](text) or { return not_json(column, field, err) }
	} $else {
		return error('db: ${field} is a ${B.name}, which @[laravel.db.JsonColumn] can\'t fill: it is for a list, a map or a struct')
	}
}

fn not_json(column string, field string, err IError) IError {
	return error("db: the column ${column} isn't the JSON of ${field}: ${err.msg()}")
}

fn mismatch(column string, v Value, want string) IError {
	if v is Null {
		return error('db: the column ${column} is NULL, which a ${want} field can\'t hold; make the field optional (?${want})')
	}
	return error('db: the column ${column} holds a ${v.type_name()}, which a ${want} field can\'t hold')
}

fn to_i64(column string, v Value, want string) !i64 {
	match v {
		i64 {
			return v
		}
		int {
			return i64(v)
		}
		bool {
			return if v { i64(1) } else { i64(0) }
		}
		f64 {
			if v == f64(i64(v)) {
				return i64(v)
			}
		}
		string {
			t := v.trim_space()
			digits := if t.starts_with('-') { t[1..] } else { t }
			if digits != '' && digits.bytes().all(it.is_digit()) {
				return t.i64()
			}
		}
		u64 {
			return i64(v)
		}
		else {}
	}
	return mismatch(column, v, want)
}

fn to_f64(column string, v Value) !f64 {
	match v {
		f64 { return v }
		i64 { return f64(v) }
		int { return f64(v) }
		string { return v.f64() }
		else {}
	}
	return mismatch(column, v, 'f64')
}

fn to_bool(column string, v Value) !bool {
	match v {
		bool { return v }
		i64 { return v != 0 }
		int { return v != 0 }
		string { return v in ['1', 't', 'true', 'TRUE', 'True'] }
		else {}
	}
	return mismatch(column, v, 'bool')
}

fn to_string(column string, v Value) !string {
	match v {
		string { return v }
		[]u8 { return v.bytestr() }
		i64 { return v.str() }
		int { return v.str() }
		u64 { return v.str() }
		f64 { return v.str() }
		bool { return if v { '1' } else { '0' } }
		time.Time { return format_time(v) }
		else {}
	}
	return mismatch(column, v, 'string')
}

fn to_bytes(column string, v Value) ![]u8 {
	match v {
		[]u8 { return v }
		string { return v.bytes() }
		else {}
	}
	return mismatch(column, v, '[]u8')
}

// to_decimal reads a NUMERIC or DECIMAL column, or a number SQLite
// returned, as the Go port's Decimal.Scan does: a float keeps the shortest
// decimal that reads back as the same float.
fn to_decimal(column string, v Value) !numeric.Decimal {
	match v {
		numeric.Decimal {
			return v
		}
		string {
			d := numeric.parse(v) or {
				return error("db: the column ${column} holds ${v}, which isn't a decimal")
			}
			return d
		}
		[]u8 {
			d := numeric.parse(v.bytestr()) or {
				return error("db: the column ${column} holds ${v.bytestr()}, which isn't a decimal")
			}
			return d
		}
		i64 {
			return numeric.from_int(v)
		}
		int {
			return numeric.from_int(i64(v))
		}
		f64 {
			d := numeric.parse(shortest_float(v)) or {
				return error("db: the column ${column} holds ${v}, which isn't a decimal")
			}
			return d
		}
		else {}
	}
	return mismatch(column, v, 'numeric.Decimal')
}

// shortest_float writes a float as Go's strconv.FormatFloat(f, 'f', -1, 64)
// does: the fewest digits that read back as the same float, without an
// exponent.
fn shortest_float(f f64) string {
	text := strconv.f64_to_str_l(f)
	return if text.ends_with('.0') { text[..text.len - 2] } else { text }
}

// to_date reads a DATE column, or a timestamp's day, as a civil date.
fn to_date(column string, v Value) !civil.Date {
	match v {
		civil.Date {
			return v
		}
		time.Time {
			return civil.of(v)
		}
		string {
			if v.len >= 10 {
				if d := civil.parse(v[..10]) {
					return d
				}
			}
			return error("db: the column ${column} holds ${v}, which isn't a date")
		}
		[]u8 {
			return to_date(column, Value(v.bytestr()))
		}
		else {}
	}
	return mismatch(column, v, 'date.Date')
}

fn to_time(column string, v Value) !time.Time {
	match v {
		time.Time { return v }
		string { return parse_time(v)! }
		i64 { return time.unix(v) }
		else {}
	}
	return mismatch(column, v, 'time.Time')
}

// scan sets dest, a field or a variable of any supported type, from a
// value. An optional type holds none for NULL; any other type refuses NULL.
pub fn scan[F](mut dest F, v Value, column string) ! {
	scan_in(mut dest, v, column, none)!
}

// scan_in sets dest as scan does, with the context of the query that read
// the value, whose encrypter decrypts a crypt.Encrypted.
pub fn scan_in[F](mut dest F, v Value, column string, ctx ?context.Context) ! {
	// A db.Value takes the value as it is. The check compares type
	// indexes, before any `$if`: see is_value.
	if is_value[F]() {
		assign_value(mut dest, v)
		return
	}
	$if F is i64 {
		dest = to_i64(column, v, 'i64')!
	} $else $if F is int {
		dest = int(to_i64(column, v, 'int')!)
	} $else $if F is u64 {
		dest = u64(to_i64(column, v, 'u64')!)
	} $else $if F is u32 {
		dest = u32(to_i64(column, v, 'u32')!)
	} $else $if F is i16 {
		dest = i16(to_i64(column, v, 'i16')!)
	} $else $if F is u8 {
		dest = u8(to_i64(column, v, 'u8')!)
	} $else $if F is f64 {
		dest = to_f64(column, v)!
	} $else $if F is f32 {
		dest = f32(to_f64(column, v)!)
	} $else $if F is bool {
		dest = to_bool(column, v)!
	} $else $if F is string {
		dest = to_string(column, v)!
	} $else $if F is []u8 {
		dest = to_bytes(column, v)!
	} $else $if F is time.Time {
		dest = to_time(column, v)!
	} $else $if F is numeric.Decimal {
		dest = to_decimal(column, v)!
	} $else $if F is civil.Date {
		dest = to_date(column, v)!
	} $else $if F is ?numeric.Decimal {
		if v is Null {
			dest = ?numeric.Decimal(none)
		} else {
			dest = ?numeric.Decimal(to_decimal(column, v)!)
		}
	} $else $if F is ?civil.Date {
		if v is Null {
			dest = ?civil.Date(none)
		} else {
			dest = ?civil.Date(to_date(column, v)!)
		}
	} $else $if F is ?i64 {
		if v is Null {
			dest = ?i64(none)
		} else {
			dest = ?i64(to_i64(column, v, 'i64')!)
		}
	} $else $if F is ?int {
		if v is Null {
			dest = ?int(none)
		} else {
			dest = ?int(int(to_i64(column, v, 'int')!))
		}
	} $else $if F is ?u64 {
		if v is Null {
			dest = ?u64(none)
		} else {
			dest = ?u64(u64(to_i64(column, v, 'u64')!))
		}
	} $else $if F is ?f64 {
		if v is Null {
			dest = ?f64(none)
		} else {
			dest = ?f64(to_f64(column, v)!)
		}
	} $else $if F is ?bool {
		if v is Null {
			dest = ?bool(none)
		} else {
			dest = ?bool(to_bool(column, v)!)
		}
	} $else $if F is ?string {
		if v is Null {
			dest = ?string(none)
		} else {
			dest = ?string(to_string(column, v)!)
		}
	} $else $if F is ?[]u8 {
		if v is Null {
			dest = ?[]u8(none)
		} else {
			dest = ?[]u8(to_bytes(column, v)!)
		}
	} $else $if F is ?time.Time {
		if v is Null {
			dest = ?time.Time(none)
		} else {
			dest = ?time.Time(to_time(column, v)!)
		}
	} $else $if F is []f32 {
		// A vector column; NULL reads as no components.
		if v is Null {
			dest = []f32{}
		} else {
			dest = to_vector(column, v)!
		}
	} $else $if F is Value {
		dest = v
	} $else $if F is crypt.Opener {
		if v is Null {
			return error('db: the column "${column}" is NULL, which a ${F.name} can\'t hold; read it into a ?${F.name}')
		}
		encrypter := encrypter_of(ctx)!
		dest.decrypt(encrypter, to_string(column, v)!) or {
			return error('db: the column "${column}" can\'t be decrypted: ${err.msg()}')
		}
	} $else $if F is TextScanner {
		text := to_string(column, v)!
		dest.from_db_text(text) or {
			return error('db: the column ${column} holds `${text}`, which a ${typeof(dest).name} can\'t read: ${err.msg()}')
		}
	} $else $if F is $option {
		if v is Null {
			dest = none
		} else {
			dest = scan_option_in(dest, v, column, ctx)!
		}
	} $else {
		return error('db: the column ${column} can\'t be read into a ${typeof(dest).name} field; mark the field @[laravel.db.Skip] if it isn\'t a column')
	}
}

// scan_option_in reads a column into the type an optional field holds,
// for an optional type with text methods or a crypt.Encrypted.
fn scan_option_in[B](_ ?B, v Value, column string, ctx ?context.Context) !B {
	mut holder := []B{len: 1}
	scan_in(mut holder[0], v, column, ctx)!
	return holder[0]
}

// Source says where rows came from, which decides how strictly they are
// read: a query that reads every column of a table treats a field without
// a column as a mistake.
pub struct Source {
pub:
	table        string
	every_column bool
}

// fill builds a T from a row, matching each field to the column with its
// name (or its db.Column name). Extra columns are ignored. When the rows
// hold every column, a field without a column is an error, which catches
// a misspelled name.
//
// A struct embedded in T gives its fields as if T declared them, so
// tables that share columns can share a struct:
//
//	struct Timestamps {
//		created_at ?time.Time
//		updated_at ?time.Time
//	}
//
//	struct Post {
//		Timestamps
//		id    i64
//		title string
//	}
//
// A struct field marked @[laravel.db.Embed] reads columns named after the
// field: `total Money @[laravel.db.Embed]` reads total_amount and
// total_currency.
pub fn fill[T](row Row, source Source) !T {
	mut missing := []string{}
	m := fill_fields[T](row, '', T.name.all_after_last('.'), source.every_column, false, mut
		missing)!
	if missing.len > 0 {
		return error("db: ${source.table} has no column ${missing.join(', ')}: name the column with @[laravel.db.Column(name: 'column_name')], or mark a field that isn't a column @[laravel.db.Skip]")
	}
	return m
}

// check_fields is fill's check without a row to read: when the query read
// every column, each of T's fields must have one among the columns.
pub fn check_fields[T](columns []string, source Source) ! {
	if !source.every_column {
		return
	}
	$if T is TextScanner || T is crypt.Opener {
	} $else $if T is $struct {
		$if T !is time.Time && T !is numeric.Decimal && T !is civil.Date {
			row := Row{
				columns: columns
				values:  []Value{len: columns.len, init: Value(Null{})}
			}
			mut missing := []string{}
			fill_fields[T](row, '', T.name.all_after_last('.'), true, true, mut missing)!
			if missing.len > 0 {
				return error("db: ${source.table} has no column ${missing.join(', ')}: name the column with @[laravel.db.Column(name: 'column_name')], or mark a field that isn't a column @[laravel.db.Skip]")
			}
		}
	}
}

// fill_fields reads a row's values into a T's fields. With only_check it
// reads nothing, and just lists the fields that have no column.
fn fill_fields[T](row Row, prefix string, owner string, strict bool, only_check bool, mut missing []string) !T {
	mut m := T{}
	$for field in T.fields {
		column := column_name(field.attrs, field.name)
		skip := meta.has(field.attrs, 'Skip') || is_relation(field.attrs)
		embed := meta.has(field.attrs, 'Embed')
		if !skip && meta.has(field.attrs, 'JsonColumn') {
			name := prefix + (meta.value(field.attrs, 'JsonColumn', 'name') or { field.name })
			if v := row.get(name) {
				if !only_check {
					decode_json(mut m.$(field.name), v, name, '${owner}.${field.name}')!
				}
			} else if strict {
				missing << '${name} for ${owner}.${field.name}'
			}
		} else if !skip && is_value_of(m.$(field.name)) {
			// A db.Value field, found by its type's index: see is_value.
			name := prefix + column
			if v := row.get(name) {
				if !only_check {
					assign_value(mut m.$(field.name), v)
				}
			} else if strict {
				missing << '${name} for ${owner}.${field.name}'
			}
		} else if !skip {
			$if field.is_embed {
				m.$(field.name) = fill_as(m.$(field.name), row, prefix, owner, strict, only_check, mut
					missing)!
			} $else $if field.typ is $option {
				name := prefix + column
				if v := row.get(name) {
					if !only_check {
						scan_in(mut m.$(field.name), v, name, row.ctx)!
					}
				} else if strict {
					missing << '${name} for ${owner}.${field.name}'
				}
			} $else $if field.typ is time.Time || field.typ is numeric.Decimal
				|| field.typ is civil.Date {
				name := prefix + column
				if v := row.get(name) {
					if !only_check {
						scan_in(mut m.$(field.name), v, name, row.ctx)!
					}
				} else if strict {
					missing << '${name} for ${owner}.${field.name}'
				}
			} $else $if field.typ is TextScanner || field.typ is crypt.Opener {
				name := prefix + column
				if v := row.get(name) {
					if !only_check {
						scan_in(mut m.$(field.name), v, name, row.ctx)!
					}
				} else if strict {
					missing << '${name} for ${owner}.${field.name}'
				}
			} $else $if field.typ is $struct {
				if embed {
					inner := meta.value(field.attrs, 'Embed', 'prefix') or { column }
					m.$(field.name) = fill_as(m.$(field.name), row, prefix + inner + '_',
						owner, strict, only_check, mut missing)!
				} else {
					return error("db: the field ${owner}.${field.name} is a struct, which one column can't fill: mark it @[laravel.db.Embed] to read its fields from columns named ${prefix}${column}_..., or @[laravel.db.Skip] if it isn't stored")
				}
			} $else {
				name := prefix + column
				if v := row.get(name) {
					if !only_check {
						scan_in(mut m.$(field.name), v, name, row.ctx)!
					}
				} else if strict {
					missing << '${name} for ${owner}.${field.name}'
				}
			}
		}
	}
	return m
}

// fill_as fills a struct of the type of its first argument.
fn fill_as[T](_ T, row Row, prefix string, owner string, strict bool, only_check bool, mut missing []string) !T {
	return fill_fields[T](row, prefix, owner, strict, only_check, mut missing)
}

// read builds a T from a row: a struct by column names, or a plain value
// (a string, a number, an optional...) from the row's first column.
pub fn read[T](row Row, source Source) !T {
	// V can't name an optional type in brackets, so a column that may be
	// NULL is read as a db.Value: check is_null(), or use its or_ methods.
	// The check compares type indexes, before any `$if`: once another
	// module with a type called Value is compiled in, such as
	// laravel.jinja, V 0.5's comptime checks take db.Value for that type.
	if is_value[T]() {
		if row.values.len == 0 {
			return error('db: the result has no columns')
		}
		return unsafe { *(&T(voidptr(&row.values[0]))) }
	}
	$if T is TextScanner || T is crypt.Opener {
	} $else $if T is $struct {
		$if T !is time.Time && T !is numeric.Decimal && T !is civil.Date {
			return fill[T](row, source)!
		}
	}
	if row.values.len == 0 {
		return error('db: the result has no columns')
	}
	// An array element gives a zero value of any type to scan into.
	mut holder := []T{len: 1}
	scan_in(mut holder[0], row.values[0], row.columns[0], row.ctx)!
	return holder[0]
}


// merge sets the fields of a struct whose columns a row holds, and
// leaves the others as they are: for a write that reads back the columns
// it changed.
pub fn merge[T](mut m T, row Row) ! {
	merge_fields(mut m, row, '', T.name.all_after_last('.'))!
}

fn merge_fields[T](mut m T, row Row, prefix string, owner string) ! {
	$for field in T.fields {
		column := column_name(field.attrs, field.name)
		if meta.has(field.attrs, 'Skip') || is_relation(field.attrs) {
		} else if meta.has(field.attrs, 'JsonColumn') {
			name := prefix + (meta.value(field.attrs, 'JsonColumn', 'name') or { field.name })
			if v := row.get(name) {
				decode_json(mut m.$(field.name), v, name, '${owner}.${field.name}')!
			}
		} else if is_value_of(m.$(field.name)) {
			// A db.Value field, found by its type's index: see is_value.
			if v := row.get(prefix + column) {
				assign_value(mut m.$(field.name), v)
			}
		} else {
			$if field.is_embed {
				merge_fields(mut m.$(field.name), row, prefix, owner)!
			} $else $if field.typ is $option {
				if v := row.get(prefix + column) {
					scan_in(mut m.$(field.name), v, prefix + column, row.ctx)!
				}
			} $else $if field.typ is time.Time || field.typ is numeric.Decimal
				|| field.typ is civil.Date {
				if v := row.get(prefix + column) {
					scan_in(mut m.$(field.name), v, prefix + column, row.ctx)!
				}
			} $else $if field.typ is TextScanner || field.typ is crypt.Opener {
				if v := row.get(prefix + column) {
					scan_in(mut m.$(field.name), v, prefix + column, row.ctx)!
				}
			} $else $if field.typ is $struct {
				if meta.has(field.attrs, 'Embed') {
					inner := meta.value(field.attrs, 'Embed', 'prefix') or { column }
					merge_fields(mut m.$(field.name), row, prefix + inner + '_', owner)!
				}
			} $else {
				if v := row.get(prefix + column) {
					scan_in(mut m.$(field.name), v, prefix + column, row.ctx)!
				}
			}
		}
	}
}

// ColumnInfo describes one column that a struct's fields map to.
pub struct ColumnInfo {
pub:
	// name is the column's name.
	name string
	// field is the name of the field it fills, with the fields it is
	// inside for an embedded struct: total.amount.
	field string
	// fallback is a column that has a default in the database.
	fallback bool
	// generate is what makes the value of a field left empty: 'uuid' for
	// a field marked Uuid, 'ulid' for one marked Ulid, and otherwise ''.
	generate string
	// text reports whether the field is a string.
	text bool
}

// columns_of lists the columns that the fields of T map to, in the
// fields' order, by the rules that rows fill structs by.
pub fn columns_of[T]() []ColumnInfo {
	mut out := []ColumnInfo{}
	// An array element gives a zero value of any type: T{} here would
	// name a struct of this module that has the same name as T.
	holder := []T{len: 1}
	collect_columns(holder[0], '', '', mut out)
	return out
}

fn collect_columns[T](m T, prefix string, path string, mut out []ColumnInfo) {
	$for field in T.fields {
		fallback := meta.has(field.attrs, 'Default') || meta.has(field.attrs, 'DefaultColumn')
		column := column_name(field.attrs, field.name)
		if meta.has(field.attrs, 'Skip') || is_relation(field.attrs) {
		} else if meta.has(field.attrs, 'JsonColumn') {
			out << ColumnInfo{
				name:     prefix + (meta.value(field.attrs, 'JsonColumn', 'name') or { field.name })
				field:    path + field.name
				fallback: fallback
			}
		} else {
			$if field.is_embed {
				collect_columns(m.$(field.name), prefix, path, mut out)
			} $else $if field.typ is $option {
				out << ColumnInfo{
					name:     prefix + column
					field:    path + field.name
					fallback: fallback
				}
			} $else $if field.typ is time.Time || field.typ is numeric.Decimal
				|| field.typ is civil.Date {
				out << ColumnInfo{
					name:     prefix + column
					field:    path + field.name
					fallback: fallback
				}
			} $else $if field.typ is TextValue || field.typ is crypt.Sealer {
				out << ColumnInfo{
					name:     prefix + column
					field:    path + field.name
					fallback: fallback
				}
			} $else $if field.typ is $struct {
				if meta.has(field.attrs, 'Embed') {
					inner := meta.value(field.attrs, 'Embed', 'prefix') or { column }
					collect_columns(m.$(field.name), prefix + inner + '_', path + field.name + '.', mut
						out)
				}
			} $else $if field.typ is string {
				out << ColumnInfo{
					name:     prefix + column
					field:    path + field.name
					fallback: fallback
					generate: generator(field.attrs)
					text:     true
				}
			} $else {
				out << ColumnInfo{
					name:     prefix + column
					field:    path + field.name
					fallback: fallback
					generate: generator(field.attrs)
				}
			}
		}
	}
}

// generator returns what a field's mark says makes its value.
fn generator(attrs []string) string {
	if meta.has(attrs, 'Uuid') {
		return 'uuid'
	}
	if meta.has(attrs, 'Ulid') {
		return 'ulid'
	}
	return ''
}

// column_name returns the column a field reads: the one its Column or
// DefaultColumn attribute names, or the field's name.
fn column_name(attrs []string, field string) string {
	return meta.value(attrs, 'Column', 'name') or {
		meta.value(attrs, 'DefaultColumn', 'name') or { field }
	}
}

// is_relation reports whether a field holds related models, which the
// model package fills, and no column does.
fn is_relation(attrs []string) bool {
	for name in ['BelongsTo', 'HasOne', 'HasMany', 'BelongsToMany', 'HasOneThrough', 'HasManyThrough',
		'MorphTo', 'MorphOne', 'MorphMany', 'MorphToMany', 'MorphedByMany', 'WithCount', 'WithSum',
		'WithAvg', 'WithMin', 'WithMax', 'WithExists', 'Join'] {
		if meta.has(attrs, name) {
			return true
		}
	}
	return false
}

// values_of returns the value of each column that the fields of a struct
// map to: the reverse of filling a struct from a row.
pub fn values_of[T](m T) Values {
	mut out := Values{}
	collect_values(m, '', mut out)
	return out
}

fn collect_values[T](m T, prefix string, mut out Values) {
	$for field in T.fields {
		column := column_name(field.attrs, field.name)
		if meta.has(field.attrs, 'Skip') || is_relation(field.attrs) {
		} else if meta.has(field.attrs, 'JsonColumn') {
			name := prefix + (meta.value(field.attrs, 'JsonColumn', 'name') or { field.name })
			out[name] = json_field_value(m.$(field.name))
		} else if is_value_of(m.$(field.name)) {
			// A db.Value field, found by its type's index: see is_value.
			out[prefix + column] = field_value(m.$(field.name))
		} else {
			$if field.is_embed {
				collect_values(m.$(field.name), prefix, mut out)
			} $else $if field.typ is $option {
				out[prefix + column] = optional_field_value(m.$(field.name))
			} $else $if field.typ is time.Time || field.typ is numeric.Decimal
				|| field.typ is civil.Date {
				out[prefix + column] = Value(m.$(field.name))
			} $else $if field.typ is TextValue || field.typ is crypt.Sealer {
				out[prefix + column] = field_value(m.$(field.name))
			} $else $if field.typ is $struct {
				if meta.has(field.attrs, 'Embed') {
					inner := meta.value(field.attrs, 'Embed', 'prefix') or { column }
					collect_values(m.$(field.name), prefix + inner + '_', mut out)
				}
			} $else {
				out[prefix + column] = field_value(m.$(field.name))
			}
		}
	}
}

// plain_value turns a field's value into the value a query binds.
fn field_value[F](v F) Value {
	if is_value[F]() {
		return unsafe { *(&Value(voidptr(&v))) }
	}
	$if F is string {
		return Value(v)
	} $else $if F is bool {
		return Value(v)
	} $else $if F is i64 {
		return Value(v)
	} $else $if F is int {
		return Value(v)
	} $else $if F is u64 {
		return Value(v)
	} $else $if F is i8 {
		return Value(int(v))
	} $else $if F is i16 {
		return Value(int(v))
	} $else $if F is u8 {
		return Value(int(v))
	} $else $if F is u16 {
		return Value(int(v))
	} $else $if F is u32 {
		return Value(i64(v))
	} $else $if F is f64 {
		return Value(v)
	} $else $if F is f32 {
		return Value(f64(v))
	} $else $if F is []u8 {
		return Value(v)
	} $else $if F is time.Time {
		return Value(v)
	} $else $if F is numeric.Decimal {
		return Value(v)
	} $else $if F is civil.Date {
		return Value(v)
	} $else $if F is Value {
		return v
	} $else $if F is []f32 {
		return vector(v)
	} $else $if F is crypt.Sealer {
		return Value(Sealed{
			seal: fn [v] [F](encrypter &crypt.Encrypter) string {
				return v.encrypt(encrypter)
			}
		})
	} $else $if F is TextValue {
		return Value(v.db_text())
	} $else {
		return Value(Null{})
	}
}

// option_value turns an optional field into its value, or NULL.
fn optional_field_value[B](v ?B) Value {
	if inner := v {
		return field_value(inner)
	}
	return Value(Null{})
}

// json_value encodes a JSON column's field.
fn json_field_value[F](v F) Value {
	$if F is $option {
		return json_optional_value(v)
	} $else $if F is $array {
		return Value(Json{
			text: json2.encode(v)
		})
	} $else $if F is $map {
		return Value(Json{
			text: json2.encode(v)
		})
	} $else $if F is time.Time {
		return Value(Null{})
	} $else $if F is $struct {
		return Value(Json{
			text: json2.encode(v)
		})
	} $else {
		return Value(Null{})
	}
}

fn json_optional_value[B](v ?B) Value {
	if inner := v {
		return json_field_value(inner)
	}
	return Value(Null{})
}

// is_zero reports whether a value is its type's zero: NULL, 0, '', false,
// no bytes, or the zero time.
pub fn is_zero(v Value) bool {
	return match v {
		Null { true }
		string { v == '' }
		bool { !v }
		i64 { v == 0 }
		int { v == 0 }
		u64 { v == 0 }
		f64 { v == 0 }
		[]u8 { v.len == 0 }
		time.Time { v.year == 0 && v.month == 0 && v.day == 0 && v.hour == 0 && v.minute == 0 && v.second == 0 && v.nanosecond == 0 }
		else { false }
	}
}

// same_value reports whether two values are the same to a database: a
// number as int or i64, a time as its moment.
pub fn same_value(a Value, b Value) bool {
	if a is Null || b is Null {
		return a is Null && b is Null
	}
	if a is time.Time && b is time.Time {
		return a.unix() == b.unix() && a.nanosecond == b.nanosecond
	}
	if a is string && b is string {
		return a == b
	}
	if a is bool && b is bool {
		return a == b
	}
	if a is []u8 && b is []u8 {
		return a == b
	}
	if a is Json && b is Json {
		return a.text == b.text
	}
	whole_a := a is i64 || a is int || a is u64
	whole_b := b is i64 || b is int || b is u64
	if whole_a && whole_b {
		left := to_i64('a', a, 'i64') or { return false }
		right := to_i64('b', b, 'i64') or { return false }
		return left == right
	}
	if (whole_a || a is f64) && (whole_b || b is f64) {
		left := to_f64('a', a) or { return false }
		right := to_f64('b', b) or { return false }
		return left == right
	}
	return false
}

// embed returns the values of the columns that an embedded struct spans,
// to write one in an update or to compare with one:
//
//	model.update(r, mut order, db.embed('refund', Money{500, 'USD'}))!
//
// The prefix is the one the field's Embed attribute names, or the field's
// name.
pub fn embed[T](prefix string, value T) Values {
	mut out := Values{}
	collect_values(value, prefix + '_', mut out)
	return out
}

// is_value reports whether F is db.Value. It compares type indexes at run
// time, since once another module with a type called Value is compiled
// in, such as laravel.jinja, V 0.5's `$if F is Value` and `$if F is
// $struct` take db.Value for that type. Check it before any `$if` on a
// type that may be db.Value.
@[inline]
fn is_value[F]() bool {
	return typeof[F]().idx == typeof[Value]().idx
}

// assign_value sets dest, a db.Value, to v.
fn assign_value[F](mut dest F, v Value) {
	unsafe {
		*(&Value(voidptr(&dest))) = v
	}
}

// is_value_of reports whether a field's type is db.Value, as is_value
// does.
@[inline]
fn is_value_of[F](_ F) bool {
	return is_value[F]()
}
