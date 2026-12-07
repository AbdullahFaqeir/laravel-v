// Module log is a port of Go's log/slog, which the Go port of Laravel logs
// with: a Logger hands records to a Handler, and the text and JSON
// handlers write them as slog writes them, groups, levels and quoting
// included. The context carries values that every record logged with it
// includes, as the Go port's log package does.
module log

import math
import time
import x.json2
import laravel.numeric
import laravel.tracing

// Level is how important a record is. Levels are numbers, so there are
// levels between the named ones: DEBUG+2 is debug plus two.
pub type Level = int

pub const level_debug = Level(-4)
pub const level_info = Level(0)
pub const level_warn = Level(4)
pub const level_error = Level(8)

// str returns the level's name as slog writes it: DEBUG, INFO, WARN, ERROR,
// with the distance from it when there is one, such as WARN+1.
pub fn (l Level) str() string {
	name, base := if l < level_info {
		'DEBUG', level_debug
	} else if l < level_warn {
		'INFO', level_info
	} else if l < level_error {
		'WARN', level_warn
	} else {
		'ERROR', level_error
	}
	d := int(l) - int(base)
	if d == 0 {
		return name
	}
	return if d > 0 { '${name}+${d}' } else { '${name}${d}' }
}

// parse_level reads a level's name in any case: debug, info, warn or
// warning, error.
pub fn parse_level(name string) !Level {
	return match name.to_lower() {
		'debug' { level_debug }
		'info' { level_info }
		'warn', 'warning' { level_warn }
		'error' { level_error }
		else { error('log: "${name}" isn\'t a level: debug, info, warn or error') }
	}
}

// Value is a value a record holds, as slog's Value: a kind and its value.
pub type Value = Bytes
	| Duration
	| Error
	| Group
	| Json
	| LevelValue
	| Null
	| bool
	| f64
	| i64
	| string
	| time.Time
	| u64

// Null is Go's nil: <nil> in text and null in JSON.
pub struct Null {}

// Duration is a length of time: Go's text (1.5s) in text, and nanoseconds in
// JSON.
pub struct Duration {
pub:
	d time.Duration
}

// Group is a value made of attributes, which handlers write under the
// group's key.
pub struct Group {
pub:
	attrs []Attr
}

// Error is an error's message: text in both forms.
pub struct Error {
pub:
	msg string
	// summary is what a span event exports for a framework line's error:
	// tracing.summary's description, which never quotes what a framework
	// error's message may hold.
	summary string
}

fn error_value(e IError) Error {
	_, description := tracing.summary(e)
	return Error{
		msg:     e.msg()
		summary: description
	}
}

// Json is any other value: what fmt's %+v writes, for text, and its JSON.
pub struct Json {
pub:
	text string
	json string
}

// Bytes is a list of bytes: quoted in text, and base64 in JSON, as Go's
// []byte.
pub struct Bytes {
pub:
	data []u8
}

// LevelValue is a level as a value, which a ReplaceAttr function gets for
// the level key: its name in text and in JSON.
pub struct LevelValue {
pub:
	level Level
}

// LogValuer is a value that logs as another value, such as a secret that
// logs as "[redacted]".
pub interface LogValuer {
	log_value() Value
}

// Attr is one key and value of a record.
pub struct Attr {
pub:
	key   string
	value Value = Null{}
}

// attr makes an attribute of a key and a value of any type: strings,
// numbers, booleans, times, errors and Values are kept as they are, a
// LogValuer gives its log value, and any other value is written with V's
// string form and its JSON. A time.Duration is a number to V: write one with
// `duration`.
pub fn attr[T](key string, value T) Attr {
	return Attr{
		key:   key
		value: any_value(value)
	}
}

// any_value makes a Value of any value, as slog.AnyValue does.
pub fn any_value[T](v T) Value {
	$if T is Value {
		return v
	} $else $if T is string {
		return Value(v)
	} $else $if T is bool {
		return Value(v)
	} $else $if T is u8 || T is u16 || T is u32 || T is u64 || T is usize {
		return Value(u64(v))
	} $else $if T is $int {
		return Value(i64(v))
	} $else $if T is $float {
		return Value(f64(v))
	} $else $if T is time.Time {
		return Value(v)
	} $else $if T is []u8 {
		return Value(Bytes{v.clone()})
	} $else $if T is LogValuer {
		return v.log_value()
	} $else $if T is IError {
		return Value(error_value(v))
	} $else $if T is Null || T is Duration || T is Group || T is Error || T is Json || T is Bytes
		|| T is LevelValue {
		return Value(v)
	} $else {
		return Value(Json{
			text: '${v}'
			json: json2.encode(v)
		})
	}
}

// string_attr, int_attr and the like make attributes of one kind.
pub fn string_attr(key string, value string) Attr {
	return Attr{key, value}
}

pub fn int_attr(key string, value i64) Attr {
	return Attr{key, value}
}

pub fn uint_attr(key string, value u64) Attr {
	return Attr{key, value}
}

pub fn float_attr(key string, value f64) Attr {
	return Attr{key, value}
}

pub fn bool_attr(key string, value bool) Attr {
	return Attr{key, value}
}

pub fn time_attr(key string, value time.Time) Attr {
	return Attr{key, value}
}

// duration makes an attribute of a length of time.
pub fn duration(key string, value time.Duration) Attr {
	return Attr{key, Duration{value}}
}

// err makes an attribute of an error's message.
pub fn err(key string, e IError) Attr {
	return Attr{key, error_value(e)}
}

// group makes an attribute whose value is a group of attributes. A group
// with an empty key writes its attributes inline. As slog's GroupValue,
// it leaves out groups with no attributes.
pub fn group(key string, attrs ...Attr) Attr {
	return Attr{key, Group{attrs.filter(!(it.value is Group && it.value.attrs.len == 0))}}
}

// is_empty reports whether the attribute is slog's zero Attr, which
// handlers leave out.
fn (a Attr) is_empty() bool {
	return a.key == '' && a.value is Null
}

// equal reports whether two values are the same, as slog's Value.Equal.
pub fn (v Value) equal(w Value) bool {
	match v {
		Group {
			if w is Group {
				if v.attrs.len != w.attrs.len {
					return false
				}
				for i, a in v.attrs {
					if a.key != w.attrs[i].key || !a.value.equal(w.attrs[i].value) {
						return false
					}
				}
				return true
			}
			return false
		}
		f64 {
			if w is f64 {
				return v == w || (math.is_nan(v) && math.is_nan(w))
			}
			return false
		}
		else {
			return v.text() == w.text() && v.type_name() == w.type_name()
		}
	}
}

// text returns the value as slog's Value.String does.
pub fn (v Value) text() string {
	return match v {
		string { v }
		i64 { v.str() }
		u64 { v.str() }
		f64 { numeric.format_float(v, `g`, 64) }
		bool { v.str() }
		Duration { duration_text(v.d) }
		time.Time { v.str() }
		Group { '[' + v.attrs.map('${it.key}=${it.value.text()}').join(' ') + ']' }
		Error { v.msg }
		Json { v.text }
		Bytes { v.data.str() }
		LevelValue { v.level.str() }
		Null { '<nil>' }
	}
}

// duration_text writes a length of time as Go's Duration.String does, such
// as 1h2m3.5s, 1.5ms or 0s.
pub fn duration_text(d time.Duration) string {
	mut u := u64(i64(d))
	neg := i64(d) < 0
	if neg {
		u = -u
	}
	mut out := []u8{}
	if u < u64(time.second) {
		if u == 0 {
			return '0s'
		}
		mut prec := 0
		mut unit := 'ns'
		if u < u64(time.microsecond) {
			prec = 0
			unit = 'ns'
		} else if u < u64(time.millisecond) {
			prec = 3
			unit = 'µs'
		} else {
			prec = 6
			unit = 'ms'
		}
		frac, rest := fmt_frac(u, prec)
		out << rest.str().bytes()
		out << frac.bytes()
		out << unit.bytes()
	} else {
		frac, secs := fmt_frac(u, 9)
		mut text := '${secs % 60}${frac}s'
		mut mins := secs / 60
		if mins > 0 {
			text = '${mins % 60}m' + text
			hours := mins / 60
			if hours > 0 {
				text = '${hours}h' + text
			}
		}
		out << text.bytes()
	}
	s := out.bytestr()
	return if neg { '-' + s } else { s }
}

// fmt_frac returns the fraction of v below 10^prec, as '.' and its digits
// without trailing zeros, or nothing when it is zero, and v / 10^prec.
fn fmt_frac(v u64, prec int) (string, u64) {
	mut n := v
	mut digits := []u8{}
	mut printing := false
	for _ in 0 .. prec {
		digit := n % 10
		printing = printing || digit != 0
		if printing {
			digits.insert(0, u8(digit) + `0`)
		}
		n /= 10
	}
	if printing {
		return '.' + digits.bytestr(), n
	}
	return '', n
}
