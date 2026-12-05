// Module jsontext writes V values as JSON the way Go's encoding/json does
// with Deterministic: a struct's fields in their order, a map's keys
// sorted. Laravel uses it where Go's port sends JSON that clients and
// tests compare byte for byte, such as Inertia's page object and a page's
// JSON-LD.
module jsontext

import time
import laravel.jinja

// Marshaler is a type that gives the value it writes as JSON.
pub interface Marshaler {
	json_value() jinja.Value
}

// value converts a V value into the value JSON writes: a struct becomes a
// map of its fields, in order, named by `@[json: name]` when given, leaving
// out fields marked `@[skip]` or `@[json: '-']`, and fields marked
// `@[omitempty]` that hold their zero value, and taking in the fields of
// embedded structs; a map's keys are sorted, as Go's Deterministic sorts
// them; an option that is none, or a nil pointer, becomes null; an enum
// becomes its name; a time becomes an RFC 3339 string in UTC. A
// jinja.Value stays as it is, and a type that implements Marshaler,
// jinja.ToValue or jinja.JsonText converts itself.
pub fn value[T](v T) jinja.Value {
	$if T is jinja.Value {
		return v
	} $else $if T is time.Time {
		return jinja.from_str(rfc3339(v))
	} $else $if T is Marshaler {
		return v.json_value()
	} $else $if T is jinja.ToValue {
		return v.to_value()
	} $else $if T is jinja.JsonText {
		return jinja.from_json(v.to_json()) or { jinja.none_value }
	} $else $if T is string {
		return jinja.from_str(v)
	} $else $if T is bool {
		return jinja.from_bool(v)
	} $else $if T is u64 {
		return jinja.from_u64(v)
	} $else $if T is usize {
		return jinja.from_u64(u64(v))
	} $else $if T is $int {
		return jinja.from_i64(i64(v))
	} $else $if T is $float {
		return jinja.from_f64(f64(v))
	} $else $if T is $enum {
		return jinja.from_str(v.str())
	} $else $if T is $array {
		mut items := []jinja.Value{cap: v.len}
		for item in v {
			items << value(item)
		}
		return jinja.from_seq(items)
	} $else $if T is $map {
		mut keys := []string{cap: v.len}
		mut by_key := map[string]jinja.Value{}
		for key, item in v {
			text := key_text(key)
			keys << text
			by_key[text] = value(item)
		}
		sort_keys(mut keys)
		mut m := jinja.new_value_map()
		for key in keys {
			m.insert(jinja.from_str(key), by_key[key] or { jinja.none_value })
		}
		return jinja.from_map(m)
	} $else $if T is $sumtype {
		$for variant in T.variants {
			if v is variant {
				return value(v)
			}
		}
		return jinja.none_value
	} $else $if T is $pointer {
		if isnil(v) {
			return jinja.none_value
		}
		return value(*v)
	} $else $if T is $struct {
		mut m := jinja.new_value_map()
		insert_fields(mut m, v)
		return jinja.from_map(m)
	}
	return jinja.none_value
}

// fields returns a struct's fields as value converts them, without the
// struct's own Marshaler, for a json_value method that adds to them.
pub fn fields[T](v T) jinja.Value {
	mut m := jinja.new_value_map()
	insert_fields(mut m, v)
	return jinja.from_map(m)
}

// sorted returns a map value with its keys sorted, as Go's Deterministic
// writes a map; any other value stays as it is.
pub fn sorted(v jinja.Value) jinja.Value {
	if v.kind() != .map {
		return v
	}
	mut keys := []string{}
	mut it := v.try_iter() or { return v }
	for {
		key := it.next() or { break }
		keys << key.as_str() or { key.str() }
	}
	sort_keys(mut keys)
	mut m := jinja.new_value_map()
	for key in keys {
		m.insert(jinja.from_str(key), v.get_attr(key) or { jinja.none_value })
	}
	return jinja.from_map(m)
}

fn key_text[K](key K) string {
	$if K is string {
		return key
	} $else {
		return '${key}'
	}
}

fn insert_fields[T](mut m jinja.ValueMap, v T) {
	$for field in T.fields {
		mut name := field.name
		mut skip := false
		mut omit := false
		for attr in field.attrs {
			if attr == 'skip' {
				skip = true
			} else if attr == 'omitempty' {
				omit = true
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
				item := option_value(v.$(field.name))
				if !(omit && item.is_none()) {
					m.insert(jinja.from_str(name), item)
				}
			} $else {
				if !(omit && is_zero(v.$(field.name))) {
					m.insert(jinja.from_str(name), value(v.$(field.name)))
				}
			}
		}
	}
}

fn option_value[T](o ?T) jinja.Value {
	if v := o {
		return value(v)
	}
	return jinja.none_value
}

// is_zero reports whether a field holds its zero value, which omitempty
// leaves out.
fn is_zero[T](v T) bool {
	$if T is string {
		return v == ''
	} $else $if T is bool {
		return !v
	} $else $if T is $int {
		return v == 0
	} $else $if T is $float {
		return v == 0
	} $else $if T is $array {
		return v.len == 0
	} $else $if T is $map {
		return v.len == 0
	} $else $if T is $pointer {
		return isnil(v)
	} $else $if T is time.Time {
		return v.unix() == 0 && v.nanosecond == 0
	}
	return false
}

// sort_keys sorts keys as Go's Deterministic does, by their UTF-16 code
// units.
pub fn sort_keys(mut keys []string) {
	keys.sort_with_compare(fn (a &string, b &string) int {
		return compare_utf16(*a, *b)
	})
}

// compare_utf16 orders two strings by their UTF-16 code units, which
// differs from their bytes only past U+E000.
pub fn compare_utf16(a string, b string) int {
	ar := a.runes()
	br := b.runes()
	for i := 0; i < ar.len && i < br.len; i++ {
		if ar[i] == br[i] {
			continue
		}
		x, y := utf16_lead(ar[i]), utf16_lead(br[i])
		return if x < y { -1 } else { 1 }
	}
	return if ar.len < br.len {
		-1
	} else if ar.len > br.len {
		1
	} else {
		0
	}
}

// utf16_lead is a rune's first UTF-16 code unit, with the rest after it,
// so runes compare as their code units do.
fn utf16_lead(r rune) u64 {
	if r < 0x10000 {
		return u64(r) << 16
	}
	high := u64(0xd800 + ((r - 0x10000) >> 10))
	low := u64(0xdc00 + ((r - 0x10000) & 0x3ff))
	return (high << 16) | low
}

// encode writes a value as compact JSON, as Go's encoding/json does with
// Deterministic.
pub fn encode[T](v T) !string {
	return jinja.marshal(value(v))
}

// encode_html writes a value as compact JSON with <, > and & escaped, so
// it can sit in a <script> element.
pub fn encode_html[T](v T) !string {
	return jinja.marshal(value(v), escape_html: true)
}

fn rfc3339(t time.Time) string {
	u := time.unix_nanosecond(t.unix(), t.nanosecond)
	mut frac := ''
	if u.nanosecond > 0 {
		frac = '.' + '${u.nanosecond:09}'.trim_right('0')
	}
	return '${u.year:04}-${u.month:02}-${u.day:02}T${u.hour:02}:${u.minute:02}:${u.second:02}${frac}Z'
}
