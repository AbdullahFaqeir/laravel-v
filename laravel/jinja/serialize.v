module jinja

import time

// ToValue is a type that converts itself into a template value.
pub interface ToValue {
	to_value() Value
}

// JsonText is a type that writes itself as JSON, as json2 calls it. Such a
// value reaches templates as its JSON reads.
pub interface JsonText {
	to_json() string
}

// to_value converts a V value into a template value, as MiniJinja's
// Value::from_serialize does with what serde writes: a struct becomes a map
// of its fields, in order (named by `@[json: name]` when given, and leaving
// out fields marked `@[skip]` or `@[json: '-']`, and taking in the fields of
// embedded structs); an option that is none, or a nil pointer, becomes
// none; an enum becomes its name; a time becomes an RFC 3339 string in
// UTC. A type that implements ToValue or JsonText converts itself.
pub fn to_value[T](v T) Value {
	$if T is Value {
		return v
	} $else $if T is time.Time {
		return from_str(rfc3339_utc(v))
	} $else $if T is ToValue {
		return v.to_value()
	} $else $if T is JsonText {
		return from_json(v.to_json()) or { from_error(as_template_error(err)) }
	} $else $if T is string {
		return from_str(v)
	} $else $if T is bool {
		return from_bool(v)
	} $else $if T is u64 {
		return from_u64(v)
	} $else $if T is usize {
		return from_u64(u64(v))
	} $else $if T is $int {
		return from_i64(i64(v))
	} $else $if T is $float {
		return from_f64(f64(v))
	} $else $if T is $enum {
		return from_str(enum_name(v))
	} $else $if T is $array {
		mut items := []Value{cap: v.len}
		for item in v {
			items << to_value(item)
		}
		return from_seq(items)
	} $else $if T is $map {
		mut m := new_value_map()
		for key, item in v {
			m.insert(to_value(key), to_value(item))
		}
		return from_map(m)
	} $else $if T is $sumtype {
		$for variant in T.variants {
			if v is variant {
				return to_value(v)
			}
		}
		return none_value
	} $else $if T is $pointer {
		if isnil(v) {
			return none_value
		}
		return to_value(*v)
	} $else $if T is $struct {
		mut m := new_value_map()
		insert_fields(mut m, v)
		return from_map(m)
	}
	return none_value
}

// insert_fields puts a struct's fields into a map, the fields of an
// embedded struct in its place.
fn insert_fields[T](mut m ValueMap, v T) {
	$for field in T.fields {
		mut name := field.name
		mut skip := false
		for attr in field.attrs {
			if attr == 'skip' {
				skip = true
			} else if attr.starts_with('json:') {
				renamed := attr.all_after(':').trim_space().trim('\'"')
				if renamed == '-' {
					skip = true
				} else if renamed != '' {
					name = renamed
				}
			}
		}
		if !skip {
			$if field.is_embed {
				insert_fields(mut m, v.$(field.name))
			} $else $if field.is_option {
				m.insert(from_str(name), option_value(v.$(field.name)))
			} $else {
				m.insert(from_str(name), to_value(v.$(field.name)))
			}
		}
	}
}

// option_value is an option's value, or none. Unwrapping through a generic
// function keeps the inner type, such as a pointer or a time.
fn option_value[T](o ?T) Value {
	if v := o {
		return to_value(v)
	}
	return none_value
}

fn enum_name[T](v T) string {
	return v.str()
}

// rfc3339_utc writes a time as Go's and serde's RFC 3339 does in UTC,
// with the fraction of a second only when there is one.
fn rfc3339_utc(t time.Time) string {
	u := time.unix_nanosecond(t.unix(), t.nanosecond)
	mut frac := ''
	if u.nanosecond > 0 {
		frac = '.' + '${u.nanosecond:09}'.trim_right('0')
	}
	return '${u.year:04}-${u.month:02}-${u.day:02}T${u.hour:02}:${u.minute:02}:${u.second:02}${frac}Z'
}

// merge_maps layers maps: a key of a later map wins, and keys whose value
// is undefined fall through to the maps before, as MiniJinja's.
pub fn merge_maps(values []Value) Value {
	if values.len == 1 {
		return values[0]
	}
	return from_object(&MergeDict{
		values: values
	})
}
