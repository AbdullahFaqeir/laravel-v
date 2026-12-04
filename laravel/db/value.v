// Module db runs queries: raw SQL, the query builder, and transactions.
// Every function takes a context (in a handler, the request) and finds the
// application's database through it, joining any transaction it is in.
module db

import time

// Null is SQL NULL.
pub struct Null {}

// List binds one value per item in place of its `?`: see in_list.
pub struct List {
pub:
	items []Value
}

// Raw is a piece of SQL used as a value in an update: see raw.
pub struct Raw {
pub:
	expr string
	args []Value
}

// Value is anything a query can bind or read. NULL, '' and 0 stay distinct.
pub type Value = List | Null | Raw | []u8 | bool | f64 | i64 | int | string | time.Time | u64

// Values maps column names to values, for inserts and updates:
// db.table('users').insert(r, {'name': 'Taylor', 'votes': 0}).
pub type Values = map[string]Value

// row returns its argument. It gives a map literal of mixed types its
// type where V can't work it out, such as when appending to a list of rows:
// `rows << db.row({'email': email, 'subscribed': true})`.
pub fn row(values Values) Values {
	return values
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

// raw writes SQL in place of a bound value in an update, with values of
// its own: {'votes': db.raw('votes + ?', 1)}. Never put user input in expr.
pub fn raw(expr string, args ...Value) Value {
	return Value(Raw{
		expr: expr
		args: args.clone()
	})
}

// normalize narrows a value to what drivers bind: NULL, bool, i64, f64,
// string, bytes or a time.
pub fn normalize(v Value) Value {
	return match v {
		int { Value(i64(v)) }
		u64 { if v <= u64(max_i64) { Value(i64(v)) } else { Value(v.str()) } }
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
// leaving out a zero fraction.
pub fn format_time(t time.Time) string {
	utc := t.local_to_utc()
	base := utc.format_ss()
	micro := utc.nanosecond / 1000
	if micro == 0 {
		return base
	}
	return '${base}.${micro:06}'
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
