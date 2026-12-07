module jinja

import time

// deserialize reads a value into a V type, as MiniJinja's serde
// Deserializer for Value does with its deserialization feature: numbers,
// strings and bools as themselves, none and undefined as an empty option,
// sequences into arrays, maps into maps and structs (by field name, a
// field's @[json] name when it has one, an option left empty when missing),
// a string into an enum by its name, a map with one key into a sum type's
// variant of that name, and an RFC 3339 string into a time. Failures read
// as serde's: "invalid type: string \"a\", expected i32".
pub fn deserialize[T](v Value) !T {
	if v.repr == .invalid {
		e := v.err or { &TemplateError{} }
		return de_error(e.msg())
	}
	$if T is Value {
		return v
	} $else $if T is time.Time {
		s := v.as_str() or { return de_invalid_type(v, 'an RFC 3339 time') }
		return time.parse_rfc3339(s) or { return de_error('invalid value: ${de_unexpected(v)}, expected an RFC 3339 time') }
	} $else $if T is string {
		if v.repr == .string {
			return v.s
		}
		return de_invalid_type(v, 'a string')
	} $else $if T is bool {
		if v.repr == .bool {
			return v.flag
		}
		return de_invalid_type(v, 'a boolean')
	} $else $if T is $int {
		return de_int[T](v)
	} $else $if T is $float {
		return match v.repr {
			.u64 { T(v.u) }
			.i64 { T(v.i) }
			.f64 { T(v.f) }
			else { de_invalid_type(v, typeof[T]().name) }
		}
	} $else $if T is $enum {
		return de_enum[T](v)
	} $else $if T is $array {
		return de_array(v, T{})
	} $else $if T is $map {
		return de_map(v, T{})
	} $else $if T is $sumtype {
		return de_sum[T](v)
	} $else $if T is $struct {
		return de_struct[T](v)
	}
	return de_error('cannot deserialize into ${typeof[T]().name}')
}

// via_deserialize reads an argument of a filter, test or function through
// deserialize, as MiniJinja's ViaDeserialize.
pub fn via_deserialize[T](arg ?Value) !T {
	v := arg or { return error_of(.missing_argument) }
	if v.is_kwargs() {
		return new_error(.invalid_operation, 'cannot deserialize from kwargs')
	}
	return deserialize[T](v)
}

fn de_error(msg string) IError {
	return new_error(.cannot_deserialize, msg)
}

// de_unexpected names a value as serde's Unexpected does.
fn de_unexpected(v Value) string {
	return match v.repr {
		.undefined, .none_ {
			'unit value'
		}
		.bool {
			'boolean `${v.flag}`'
		}
		.u64 {
			'integer `${v.u}`'
		}
		.i64 {
			'integer `${v.i}`'
		}
		.f64 {
			mut text := f64_display(v.f)
			if !text.contains('.') && !text.contains('inf') && !text.contains('NaN') {
				text += '.0'
			}
			'floating point `${text}`'
		}
		.u128, .i128 {
			if v.wide.bit_len() <= 63 || (v.repr == .u128 && v.wide.bit_len() <= 64) {
				'integer `${v.wide}`'
			} else {
				'u128'
			}
		}
		.string {
			'string ${debug_str(v.s)}'
		}
		.bytes {
			'byte array'
		}
		.invalid {
			'<invalid value>'
		}
		.object {
			match v.kind() {
				.seq, .iterable { 'sequence' }
				.map { 'map' }
				else { '<dynamic value>' }
			}
		}
	}
}

fn de_invalid_type(v Value, expected string) IError {
	if v.kind() == .plain {
		return de_error('cannot deserialize plain objects')
	}
	return de_error('invalid type: ${de_unexpected(v)}, expected ${expected}')
}

fn de_int[T](v Value) !T {
	name := typeof[T]().name
	match v.repr {
		.u64 {
			$if T is u64 {
				return T(v.u)
			} $else {
				if v.u <= u64(de_max[T]()) {
					return T(v.u)
				}
			}
			return de_error('invalid value: integer `${v.u}`, expected ${name}')
		}
		.i64 {
			if v.i >= 0 {
				$if T is u64 {
					return T(v.i)
				} $else {
					if u64(v.i) <= u64(de_max[T]()) {
						return T(v.i)
					}
				}
			} else if v.i >= de_min[T]() {
				return T(v.i)
			}
			return de_error('invalid value: integer `${v.i}`, expected ${name}')
		}
		else {
			return de_invalid_type(v, name)
		}
	}
}

fn de_max[T]() i64 {
	$if T is i8 {
		return max_i8
	} $else $if T is i16 {
		return max_i16
	} $else $if T is i32 {
		return max_i32
	} $else $if T is u8 {
		return max_u8
	} $else $if T is u16 {
		return max_u16
	} $else $if T is u32 {
		return max_u32
	}
	return max_i64
}

fn de_min[T]() i64 {
	$if T is i8 {
		return min_i8
	} $else $if T is i16 {
		return min_i16
	} $else $if T is i32 {
		return min_i32
	} $else $if T is u8 || T is u16 || T is u32 || T is u64 {
		return 0
	}
	return min_i64
}

fn de_items(v Value, expected string) ![]Value {
	match v.kind() {
		.seq, .iterable {
			mut it := v.try_iter()!
			return it.collect()
		}
		else {
			return de_invalid_type(v, expected)
		}
	}
}

fn de_array[E](v Value, _ []E) ![]E {
	items := de_items(v, 'a sequence')!
	mut out := []E{cap: items.len}
	for item in items {
		out << deserialize[E](item)!
	}
	return out
}

fn de_pairs(v Value, expected string) ![]Pair {
	if v.kind() != .map {
		return de_invalid_type(v, expected)
	}
	o := v.as_object() or { return de_invalid_type(v, expected) }
	return object_try_iter_pairs(o) or { []Pair{} }
}

fn de_map[K, E](v Value, _ map[K]E) !map[K]E {
	mut out := map[K]E{}
	for p in de_pairs(v, 'a map')! {
		key := deserialize[K](p.key)!
		out[key] = deserialize[E](p.value)!
	}
	return out
}

fn de_enum[T](v Value) !T {
	name := v.as_str() or {
		if v.kind() == .map {
			pairs := de_pairs(v, 'string or map')!
			if pairs.len != 1 {
				return de_error('invalid value: map, expected map with a single key')
			}
			// A unit variant's value must be empty.
			if !pairs[0].value.is_none() && !pairs[0].value.is_undefined() {
				return de_invalid_type(pairs[0].value, 'unit value')
			}
			return de_enum[T](pairs[0].key)
		}
		return de_invalid_type(v, 'string or map')
	}
	mut names := []string{}
	$for item in T.values {
		if item.name == name {
			return item.value
		}
		names << item.name
	}
	return de_error('unknown variant `${name}`, ${de_one_of(names)}')
}

fn de_one_of(names []string) string {
	return match names.len {
		0 { 'there are no variants' }
		1 { 'expected `${names[0]}`' }
		2 { 'expected `${names[0]}` or `${names[1]}`' }
		else { 'expected one of ${names.map('`${it}`').join(', ')}' }
	}
}

fn de_sum[T](v Value) !T {
	pairs := de_pairs(v, 'string or map')!
	if pairs.len != 1 {
		return de_error('invalid value: map, expected map with a single key')
	}
	name := pairs[0].key.as_str() or { return de_invalid_type(pairs[0].key, 'variant identifier') }
	mut names := []string{}
	$for variant in T.variants {
		sample := $zero(variant.typ)
		short := de_type_name(sample)
		if short == name {
			return de_variant[T](sample, pairs[0].value)!
		}
		names << short
	}
	return de_error('unknown variant `${name}`, ${de_one_of(names)}')
}

fn de_type_name[V](_ V) string {
	return typeof[V]().name.all_after_last('.')
}

fn de_variant[S, V](_ V, v Value) !S {
	found := deserialize[V](v)!
	return S(found)
}

fn de_struct[T](v Value) !T {
	mut out := T{}
	short := typeof[T]().name.all_after_last('.')
	mut fields := map[string]Value{}
	if v.kind() in [.seq, .iterable] {
		// serde's derived structs also read a sequence, in field order.
		items := de_items(v, 'struct ${short}')!
		mut i := 0
		$for field in T.fields {
			if de_field_name(field.name, field.attrs) != '' {
				if i < items.len {
					fields[de_field_name(field.name, field.attrs)] = items[i]
				}
				i++
			}
		}
	} else {
		for p in de_pairs(v, 'struct ${short}')! {
			key := p.key.as_str() or { continue }
			fields[key] = p.value
		}
	}
	de_fill(mut out, fields)!
	return out
}

// de_field_name is the key a field is read from, empty for a skipped one.
fn de_field_name(name string, attrs []string) string {
	mut key := name
	for attr in attrs {
		if attr == 'skip' {
			return ''
		}
		if attr.starts_with('json:') {
			renamed := attr.all_after(':').trim_space().trim('\'"')
			if renamed == '-' {
				return ''
			}
			if renamed != '' {
				key = renamed
			}
		}
	}
	return key
}

fn de_fill[T](mut out T, fields map[string]Value) ! {
	$for field in T.fields {
		key := de_field_name(field.name, field.attrs)
		if key != '' {
			$if field.is_embed {
				de_fill(mut out.$(field.name), fields)!
			} $else $if field.is_option {
				if found := fields[key] {
					if !found.is_none() && !found.is_undefined() {
						de_into_option(mut out.$(field.name), found)!
					}
				}
			} $else {
				found := fields[key] or { return de_error('missing field `${key}`') }
				de_into(mut out.$(field.name), found)!
			}
		}
	}
}

fn de_into[F](mut dst F, v Value) ! {
	dst = deserialize[F](v)!
}

// de_into_option reads an option field's value, keeping its inner type.
fn de_into_option[E](mut dst ?E, v Value) ! {
	found := deserialize[E](v)!
	dst = found
}
