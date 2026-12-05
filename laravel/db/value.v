// Module db runs queries: raw SQL, the query builder, and transactions.
// Every function takes a context (in a handler, the request) and finds the
// application's database through it, joining any transaction it is in.
module db

import context
import json2
import time
import laravel.crypt
import laravel.date as civil
import laravel.numeric

// Null is SQL NULL.
pub struct Null {}

// List binds one value per item in place of its `?`: see in_list.
pub struct List {
pub:
	items []Value
}

// Raw is a piece of SQL used where a value goes: see raw.
pub struct Raw {
pub:
	expr string
	args []Value
}

// Clock is bound as the current time, or today's date, read from the
// application's clock when the query runs: see where_past and where_today.
pub struct Clock {
pub:
	today bool
}

// Excluded names an upsert's incoming column: see excluded.
pub struct Excluded {
pub:
	column string
}

// Sealed is a value that a query binds encrypted, with the encrypter of
// the query's application or connection: a crypt.Encrypted, bound with
// db.value_of. See with_encrypter.
pub struct Sealed {
	seal fn (encrypter &crypt.Encrypter) string = unsafe { nil } @[skip]
}

const encrypter_key = 'laravel.db.encrypter'

// error_no_encrypter is what a crypt.Encrypted column fails with on a
// connection that has no encrypter.
pub const error_no_encrypter = 'db: a crypt.Encrypted column needs an encrypter, but this connection has none; the application\'s connections have its encrypter when APP_KEY holds a valid key, and code that opens a connection itself gives one with db.with_encrypter'

// with_encrypter returns a copy of ctx whose queries encrypt and decrypt
// crypt.Encrypted columns with encrypter, as the Go port's WithEncrypter:
// for a connection that code opens itself. The application's queries use
// its own encrypter, made from APP_KEY.
pub fn with_encrypter(ctx context.Context, encrypter &crypt.Encrypter) context.Context {
	return context.with_value(ctx, encrypter_key, context.Any(encrypter))
}

// encrypter_of returns the encrypter for a query's context.
fn encrypter_of(given ?context.Context) !&crypt.Encrypter {
	ctx := given or { return error(error_no_encrypter) }
	if v := ctx.value(encrypter_key) {
		if v is &crypt.Encrypter {
			return v
		}
	}
	return crypt.from(ctx) or { return error(error_no_encrypter) }
}

// Omitted is a value a write leaves out: what validation.Sometimes gives
// for a field the request didn't send. See omitted.
pub struct Omitted {}

// omitted leaves its column out of an insert or an update, as the Go
// port's writes leave out an absent validation.Sometimes.
pub const omitted = Value(Omitted{})

// resolve_values returns values without the columns a write leaves out:
// those that hold db.omitted, such as an absent validation.Sometimes.
pub fn resolve_values(values Values) Values {
	mut any_omitted := false
	for _, value in values {
		if value is Omitted {
			any_omitted = true
			break
		}
	}
	if !any_omitted {
		return values
	}
	mut resolved := Values{}
	for column, value in values {
		if value !is Omitted {
			resolved[column] = value
		}
	}
	return resolved
}

fn resolve_rows(rows []map[string]Value) []map[string]Value {
	mut out := []map[string]Value{cap: rows.len}
	for row in rows {
		out << map[string]Value(resolve_values(Values(row)))
	}
	return out
}

// value_of turns a value of any type a field may hold into the value a
// query binds: an option's value, or NULL for none.
pub fn value_of[T](v T) Value {
	$if T is $option {
		return optional_field_value(v)
	} $else {
		return field_value(v)
	}
}

// Vector is an embedding: a list of numbers that a vector column stores.
pub struct Vector {
pub:
	components []f32
}

// vector wraps an embedding to store it in a vector column, or to search
// by it: {'embedding': db.vector(embedding)}.
pub fn vector(components []f32) Value {
	return Value(Vector{
		components: components.clone()
	})
}

// text writes the vector as PostgreSQL and MariaDB read one: [0.12,-0.53].
pub fn (v Vector) text() string {
	return '[' + v.components.map(it.str()).join(',') + ']'
}

// Json is a JSON document, as text: see json.
pub struct Json {
pub:
	text string
}

// json wraps a value as a JSON document, to store in a JSON column or to
// compare one with: {'options': db.json({'theme': 'dark'})}, or
// q.where_json_contains('options->languages', db.json(['en', 'de'])).
pub fn json[T](value T) Value {
	return Value(Json{
		text: json2.encode(value)
	})
}

// json_text wraps text that is already JSON as a document.
pub fn json_text(text string) Value {
	return Value(Json{
		text: text
	})
}

// Value is anything a query can bind or read. NULL, '' and 0 stay distinct.
// A Query is a subquery, used where a value goes.
pub type Value = Clock
	| Excluded
	| Json
	| List
	| Null
	| Omitted
	| Query
	| Sealed
	| Raw
	| Vector
	| []u8
	| civil.Date
	| numeric.Decimal
	| bool
	| f64
	| i64
	| int
	| string
	| time.Time
	| u64

// Values maps column names to values, for inserts and updates:
// db.table('users').insert(r, {'name': 'Taylor', 'votes': 0}).
pub type Values = map[string]Value

// row returns its argument. It gives a map literal of mixed types its
// type where V can't work it out, such as when appending to a list of rows:
// `rows << db.row({'email': email, 'subscribed': true})`.
pub fn row(values Values) Values {
	return values
}

// tuples binds rows of values in place of one `?`, for an insert of
// several rows written by hand. The columns say which value of each row
// goes where:
//
//	db.exec(r, 'insert into users (name, email) values ?',
//		db.tuples(users, 'name', 'email')!)!
pub fn tuples(rows []Values, columns ...string) !Value {
	if rows.len == 0 {
		return error('db: db.tuples has no rows to bind')
	}
	if columns.len == 0 {
		return error('db: db.tuples needs the columns to read from each row')
	}
	mut groups := []string{cap: rows.len}
	mut args := []Value{cap: rows.len * columns.len}
	for row in rows {
		for column in columns {
			args << row[column] or {
				return error('db: a row of db.tuples has no `${column}`: it has ${row.keys().join(', ')}')
			}
		}
		groups << '(' + []string{len: columns.len, init: '?'}.join(', ') + ')'
	}
	return Value(Raw{
		expr: groups.join(', ')
		args: args
	})
}

// null binds NULL: db.exec(r, 'update users set nickname = ?', db.null).
pub const null = Value(Null{})

// nullable binds an optional value: NULL for none.
pub fn nullable[T](value ?T) Value {
	if v := value {
		return Value(v)
	}
	return Value(Null{})
}

// in_list binds each item of a list in place of one `?`:
// db.select[User](r, 'select * from users where role in (?)', db.in_list(roles)).
pub fn in_list[T](items []T) Value {
	mut values := []Value{cap: items.len}
	for item in items {
		values << Value(item)
	}
	return Value(List{
		items: values
	})
}

// raw writes SQL where a value goes, with values of its own: in a
// condition, an insert or an update, as in {'votes': db.raw('votes + ?', 1)}
// or where_gt('votes', db.raw('downvotes * ?', 2)). Never put user input
// in expr.
pub fn raw(expr string, args ...Value) Value {
	return Value(Raw{
		expr: expr
		args: args.clone()
	})
}

// excluded names the value that an upsert tried to insert, for
// upsert_set: {'views': db.raw('page_views.views + ?', db.excluded('views'))}.
pub fn excluded(column string) Value {
	return Value(Excluded{
		column: column
	})
}

// normalize narrows a value to what drivers bind: NULL, bool, i64, f64,
// string, bytes or a time.
pub fn normalize(v Value) Value {
	return match v {
		int { Value(i64(v)) }
		u64 { if v <= u64(max_i64) { Value(i64(v)) } else { Value(v.str()) } }
		Vector { Value(v.text()) }
		Json { Value(v.text) }
		// A decimal binds as its text, so no digit is lost, and a date as
		// YYYY-MM-DD, as the Go port's types bind.
		numeric.Decimal { Value(v.str()) }
		civil.Date { Value(v.str()) }
		else { v }
	}
}

pub fn (v Value) is_null() bool {
	return v is Null
}

// string_or returns the value as text, or fallback for NULL.
pub fn (v Value) string_or(fallback string) string {
	if v is Null {
		return fallback
	}
	return to_string('value', v) or { fallback }
}

// i64_or returns the value as a whole number, or fallback for NULL.
pub fn (v Value) i64_or(fallback i64) i64 {
	if v is Null {
		return fallback
	}
	return to_i64('value', v, 'i64') or { fallback }
}

// f64_or returns the value as a number, or fallback for NULL.
pub fn (v Value) f64_or(fallback f64) f64 {
	if v is Null {
		return fallback
	}
	return to_f64('value', v) or { fallback }
}

// time_format is how times are written to databases that store them as text.
pub const time_format = 'YYYY-MM-DD HH:mm:ss'

// format_time writes a time as `2026-12-04 17:30:00.123456` in UTC,
// without a zone and without the zeros that end a fraction, as SQLite's
// CURRENT_TIMESTAMP and hand-written SQL write one: SQLite compares times
// as text.
pub fn format_time(t time.Time) string {
	utc := t.local_to_utc()
	base := utc.format_ss()
	micro := utc.nanosecond / 1000
	if micro == 0 {
		return base
	}
	return '${base}.${micro:06}'.trim_right('0')
}

// parse_time reads the formats databases return: `2026-12-04 17:30:00`,
// with an optional fraction, a `T` separator, or a date alone.
pub fn parse_time(s string) !time.Time {
	mut text := s.trim_space().replace('T', ' ')
	if text.ends_with('Z') {
		text = text[..text.len - 1]
	}
	if plus := text.index('+') {
		text = text[..plus]
	}
	if text.len == 10 {
		text += ' 00:00:00'
	}
	mut micro := 0
	if dot := text.index('.') {
		mut frac := text[dot + 1..]
		text = text[..dot]
		if frac.len > 6 {
			frac = frac[..6]
		}
		for frac.len < 6 {
			frac += '0'
		}
		micro = frac.int()
	}
	parsed := time.parse(text) or { return error('db: "${s}" isn\'t a date and time') }
	return if micro > 0 { parsed.add(micro * time.microsecond) } else { parsed }
}
