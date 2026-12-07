module tracing

import laravel.numeric as num

// AttrValue is an attribute's value, of one of the types OpenTelemetry
// attributes have.
pub type AttrValue = []bool | []f64 | []i64 | []string | bool | f64 | i64 | string

// Attr is one attribute of a span or an event, such as
// db.system.name=postgresql or http.response.status_code=200.
pub struct Attr {
pub:
	key   string
	value AttrValue
}

// str_attr is a text attribute.
pub fn str_attr(key string, value string) Attr {
	return Attr{key, AttrValue(value)}
}

// int_attr is a whole number attribute.
pub fn int_attr(key string, value i64) Attr {
	return Attr{key, AttrValue(value)}
}

// bool_attr is a true or false attribute.
pub fn bool_attr(key string, value bool) Attr {
	return Attr{key, AttrValue(value)}
}

// float_attr is a floating point attribute.
pub fn float_attr(key string, value f64) Attr {
	return Attr{key, AttrValue(value)}
}

// strings_attr is a list of texts, such as a post's tags.
pub fn strings_attr(key string, value []string) Attr {
	return Attr{key, AttrValue(value.clone())}
}

// ints_attr is a list of whole numbers.
pub fn ints_attr(key string, value []i64) Attr {
	return Attr{key, AttrValue(value.clone())}
}

// as_string returns a text attribute's value, or '' for another type, as
// OpenTelemetry's Value.AsString.
pub fn (v AttrValue) as_string() string {
	return if v is string { v } else { '' }
}

// as_int returns a whole number attribute's value, or 0.
pub fn (v AttrValue) as_int() i64 {
	return if v is i64 { v } else { 0 }
}

// as_bool returns a true or false attribute's value, or false.
pub fn (v AttrValue) as_bool() bool {
	return if v is bool { v } else { false }
}

// text writes any value as OpenTelemetry's Value.Emit does: 7, true,
// 1.5, or a list as JSON.
pub fn (v AttrValue) text() string {
	return match v {
		string {
			v
		}
		bool {
			v.str()
		}
		i64 {
			v.str()
		}
		f64 {
			num.format_float(v, `g`, 64)
		}
		[]string {
			'[' + v.map(quote(it)).join(',') + ']'
		}
		[]i64 {
			'[' + v.map(it.str()).join(',') + ']'
		}
		[]f64 {
			'[' + v.map(num.format_float(it, `g`, 64)).join(',') + ']'
		}
		[]bool {
			'[' + v.map(it.str()).join(',') + ']'
		}
	}
}

fn quote(s string) string {
	mut out := []u8{cap: s.len + 2}
	out << `"`
	for c in s.bytes() {
		match c {
			`"` {
				out << `\\`
				out << `"`
			}
			`\\` {
				out << `\\`
				out << `\\`
			}
			`\n` {
				out << `\\`
				out << `n`
			}
			else {
				out << c
			}
		}
	}
	out << `"`
	return out.bytestr()
}

// attr_of returns the attribute named key, or none.
pub fn attr_of(attrs []Attr, key string) ?Attr {
	for a in attrs {
		if a.key == key {
			return a
		}
	}
	return none
}

// put sets an attribute in a list of them: one of the same key is
// replaced where it is, as OpenTelemetry keeps one value for each key.
fn put(mut attrs []Attr, attr Attr) {
	for i, a in attrs {
		if a.key == attr.key {
			attrs[i] = attr
			return
		}
	}
	attrs << attr
}
