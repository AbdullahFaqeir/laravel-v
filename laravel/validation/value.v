module validation

import io
import strings
import time
import laravel.date
import laravel.numeric

// Null is the value of a field that is missing or sent as null.
pub struct Null {}

// Value is a field's value: what a request sent, decoded from JSON or a
// form, or what a struct field holds. JSON numbers are f64, as Go decodes
// them; a struct field keeps its own kind (i64 for signed integers, u64
// for unsigned ones, f32 or f64 for floats). A struct other than a time, a
// date or a decimal is an Object. An enum is an Enum, which reads as its
// name.
pub type Value = Null
	| bool
	| i64
	| u64
	| f32
	| f64
	| string
	| time.Time
	| date.Date
	| numeric.Decimal
	| Enum
	| []Value
	| map[string]Value
	| File
	| Object

// Enum is the value of an enum field: its name, which it reads as, and
// its number.
pub struct Enum {
pub:
	name   string
	number i64
}

// Object is a struct value that rules see whole, such as a nested struct
// that a request sent as something other than an object.
pub struct Object {
pub:
	shape &Shape = unsafe { nil }
	ptr   voidptr
}

// File is an uploaded file that file rules inspect.
pub interface File {
	// name is the file name the client sent.
	name() string
	// size is the file's size in bytes.
	size() i64
	// content_type is the MIME type read from the file's contents.
	content_type() string
	// extension is the extension read from the file's contents, without
	// a dot.
	extension() string
	// open opens the file for reading.
	open() !io.Reader
}

// null is the value of a field that is missing or null.
pub const null = Value(Null{})

// is_null reports whether v is null.
pub fn (v Value) is_null() bool {
	return v is Null
}

// is_blank reports whether v is null or text with nothing but spaces.
pub fn is_blank(v Value) bool {
	match v {
		Null { return true }
		string { return trim_space(v) == '' }
		else { return false }
	}
}

// is_list_node reports whether v is a list or a map.
fn is_list_node(v Value) bool {
	return v is []Value || v is map[string]Value
}

// keys_of returns the keys of a list or map, numbers in numeric order
// first; nothing for any other value.
pub fn keys_of(v Value) []string {
	match v {
		map[string]Value {
			mut keys := v.keys()
			keys.sort_with_compare(fn (a &string, b &string) int {
				return compare_collection_keys(*a, *b)
			})
			return keys
		}
		[]Value {
			return []string{len: v.len, init: index.str()}
		}
		else {
			return []string{}
		}
	}
}

// child_of returns the item of a list or map at key.
pub fn child_of(v Value, key string) (Value, bool) {
	match v {
		map[string]Value {
			if key in v {
				return v[key] or { null }, true
			}
		}
		[]Value {
			index := atoi(key) or { return null, false }
			if index >= 0 && index < v.len {
				return v[int(index)], true
			}
		}
		else {}
	}
	return null, false
}

// value_at returns the value at a dot path in data, and whether it's there.
pub fn value_at(data Value, path string) (Value, bool) {
	return lookup_segments(data, path.split('.'))
}

// lookup_segments returns the value at segments in data and whether it's
// there.
pub fn lookup_segments(data Value, segments []string) (Value, bool) {
	mut node := data
	for segment in segments {
		child, ok := child_of(node, segment)
		if !ok {
			return null, false
		}
		node = child
	}
	return node, true
}

// set_at stores value at segments in node without discarding sibling
// fields or the items of a list. A list given a key that is not one of its
// indexes becomes a map holding its items.
pub fn set_at(node Value, segments []string, value Value) Value {
	if segments.len == 0 {
		return value
	}
	key := segments[0]
	rest := segments[1..]
	if node is []Value {
		mut list := []Value{}
		list << node
		index := atoi(key) or { -1 }
		if index >= 0 && index < list.len && index.str() == key {
			current := list[int(index)]
			list[int(index)] = set_at(current, rest, value)
			return Value(list)
		}
		mut fields := map[string]Value{}
		for i, item in list {
			fields[i.str()] = item
		}
		fields[key] = set_at(null, rest, value)
		return Value(fields)
	}
	mut fields := map[string]Value{}
	if node is map[string]Value {
		for k, item in node {
			fields[k] = item
		}
	}
	current := fields[key] or { null }
	fields[key] = set_at(current, rest, value)
	return fields
}

// compare_collection_keys orders numbers before other keys, numbers by
// value and other keys as text.
pub fn compare_collection_keys(a string, b string) int {
	x := atoi(a)
	y := atoi(b)
	if x != none && y != none {
		xv := x
		yv := y
		return if xv < yv {
			-1
		} else if xv > yv {
			1
		} else {
			0
		}
	}
	if (x != none) != (y != none) {
		return if x != none { -1 } else { 1 }
	}
	return compare_strings(a, b)
}

// compare_strings compares two strings by their bytes, as Go does.
pub fn compare_strings(a string, b string) int {
	return if a < b {
		-1
	} else if a > b {
		1
	} else {
		0
	}
}

// atoi reads a base-10 integer with an optional sign, as Go's strconv.Atoi
// does: no spaces, underscores or other bases.
pub fn atoi(s string) ?i64 {
	if s == '' {
		return none
	}
	mut i := 0
	mut negative := false
	if s[0] == `+` || s[0] == `-` {
		negative = s[0] == `-`
		i = 1
		if s.len == 1 {
			return none
		}
	}
	mut n := u64(0)
	for i < s.len {
		c := s[i]
		if c < `0` || c > `9` {
			return none
		}
		d := u64(c - `0`)
		if n > (u64(9223372036854775808) - d) / 10 {
			return none
		}
		n = n * 10 + d
		i++
	}
	if negative {
		if n > u64(9223372036854775808) {
			return none
		}
		return i64(-n)
	}
	if n > u64(9223372036854775807) {
		return none
	}
	return i64(n)
}

// is_index reports whether segment is a list index: digits only, as Go's
// strconv.ParseUint reads them.
fn is_index(segment string) bool {
	if segment == '' || segment.len > 20 {
		return false
	}
	for c in segment {
		if c < `0` || c > `9` {
			return false
		}
	}
	if segment.len == 20 && segment > '18446744073709551615' {
		return false
	}
	return true
}

// unicode_spaces are the characters Go's unicode.IsSpace reports, beyond
// ASCII.
const unicode_spaces = [rune(0x85), 0xA0, 0x1680, 0x2000, 0x2001, 0x2002, 0x2003, 0x2004, 0x2005,
	0x2006, 0x2007, 0x2008, 0x2009, 0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000]

// is_space reports whether r is white space, as Go's unicode.IsSpace does.
pub fn is_space(r rune) bool {
	if r < 0x80 {
		return r == ` ` || (r >= `\t` && r <= `\r`)
	}
	return r in unicode_spaces
}

// trim_space removes leading and trailing white space, Unicode spaces
// included, as Go's strings.TrimSpace does.
pub fn trim_space(s string) string {
	mut start := 0
	for start < s.len {
		r, size := decode_rune(s, start)
		if !is_space(r) {
			break
		}
		start += size
	}
	mut end := s.len
	for end > start {
		r, size := decode_last_rune(s[start..end])
		if !is_space(r) {
			break
		}
		end -= size
	}
	return s[start..end]
}

// rune_error stands for an invalid byte, as Go's utf8.RuneError does.
pub const rune_error = rune(0xFFFD)

// decode_rune reads the UTF-8 character at s[i..], as Go's
// utf8.DecodeRuneInString does: an invalid byte reads as rune_error and is
// one byte long.
pub fn decode_rune(s string, i int) (rune, int) {
	if i >= s.len {
		return rune_error, 0
	}
	b0 := s[i]
	if b0 < 0x80 {
		return rune(b0), 1
	}
	mut need := 0
	mut r := u32(0)
	mut low := u32(0)
	if b0 & 0xE0 == 0xC0 {
		need, r, low = 1, u32(b0 & 0x1F), 0x80
	} else if b0 & 0xF0 == 0xE0 {
		need, r, low = 2, u32(b0 & 0x0F), 0x800
	} else if b0 & 0xF8 == 0xF0 {
		need, r, low = 3, u32(b0 & 0x07), 0x10000
	} else {
		return rune_error, 1
	}
	if i + need >= s.len {
		return rune_error, 1
	}
	for k in 1 .. need + 1 {
		c := s[i + k]
		if c & 0xC0 != 0x80 {
			return rune_error, 1
		}
		r = (r << 6) | u32(c & 0x3F)
	}
	if r < low || r > 0x10FFFF || (r >= 0xD800 && r <= 0xDFFF) {
		return rune_error, 1
	}
	return rune(r), need + 1
}

// decode_last_rune reads the last UTF-8 character of s.
fn decode_last_rune(s string) (rune, int) {
	if s.len == 0 {
		return rune_error, 0
	}
	mut start := s.len - 1
	for start > 0 && s.len - start < 4 && s[start] & 0xC0 == 0x80 {
		start--
	}
	r, size := decode_rune(s, start)
	if start + size != s.len {
		return rune_error, 1
	}
	return r, size
}

// runes_of splits s into characters, an invalid byte reading as
// rune_error, as ranging over a Go string does.
pub fn runes_of(s string) []rune {
	mut out := []rune{cap: s.len}
	mut i := 0
	for i < s.len {
		r, size := decode_rune(s, i)
		out << r
		i += size
	}
	return out
}

// rune_count counts the characters in s, an invalid byte counting as one,
// as Go's utf8.RuneCountInString does.
pub fn rune_count(s string) int {
	mut n := 0
	mut i := 0
	for i < s.len {
		_, size := decode_rune(s, i)
		i += size
		n++
	}
	return n
}

// encode_rune writes r as UTF-8.
pub fn encode_rune(r rune) string {
	if r < 0 || r > 0x10FFFF || (r >= 0xD800 && r <= 0xDFFF) {
		return encode_rune(rune_error)
	}
	return r.str()
}

// write_json writes v as JSON with sorted keys, the way Go's deterministic
// encoding writes the values a request can send.
fn write_json(mut b strings.Builder, v Value) {
	match v {
		Null {
			b.write_string('null')
		}
		bool {
			b.write_string(if v { 'true' } else { 'false' })
		}
		i64, u64 {
			b.write_string(v.str())
		}
		f32 {
			b.write_string(format_json_float(f64(v), 32))
		}
		f64 {
			b.write_string(format_json_float(v, 64))
		}
		string {
			write_json_string(mut b, v)
		}
		time.Time {
			write_json_string(mut b, format_rfc3339_nano(v))
		}
		Enum {
			write_json_string(mut b, v.name)
		}
		date.Date {
			write_json_string(mut b, v.str())
		}
		numeric.Decimal {
			write_json_string(mut b, v.str())
		}
		[]Value {
			b.write_u8(`[`)
			for i, item in v {
				if i > 0 {
					b.write_u8(`,`)
				}
				write_json(mut b, item)
			}
			b.write_u8(`]`)
		}
		map[string]Value {
			mut keys := v.keys()
			keys.sort()
			b.write_u8(`{`)
			for i, key in keys {
				if i > 0 {
					b.write_u8(`,`)
				}
				write_json_string(mut b, key)
				b.write_u8(`:`)
				write_json(mut b, v[key] or { null })
			}
			b.write_u8(`}`)
		}
		File {
			b.write_string('{}')
		}
		Object {
			b.write_string('{}')
		}
	}
}

// to_json returns v as JSON with sorted keys.
pub fn to_json(v Value) string {
	mut b := strings.new_builder(64)
	write_json(mut b, v)
	return b.str()
}

// write_json_string writes s as a JSON string, escaping as Go does: <, >
// and & as \u escapes, invalid bytes as the replacement character.
fn write_json_string(mut b strings.Builder, s string) {
	b.write_u8(`"`)
	mut i := 0
	for i < s.len {
		c := s[i]
		if c < 0x80 {
			match c {
				`"` {
					b.write_string('\\"')
				}
				`\\` {
					b.write_string('\\\\')
				}
				`\n` {
					b.write_string('\\n')
				}
				`\r` {
					b.write_string('\\r')
				}
				`\t` {
					b.write_string('\\t')
				}
				`\b` {
					b.write_string('\\b')
				}
				`\f` {
					b.write_string('\\f')
				}
				`<`, `>`, `&` {
					b.write_string('\\u00' + '${c:02x}')
				}
				else {
					if c < 0x20 {
						b.write_string('\\u00' + '${c:02x}')
					} else {
						b.write_u8(c)
					}
				}
			}
			i++
			continue
		}
		r, size := decode_rune(s, i)
		if r == rune_error && size == 1 {
			b.write_string('�')
		} else if r == 0x2028 || r == 0x2029 {
			b.write_string('\\u${u32(r):04x}')
		} else {
			b.write_string(s[i..i + size])
		}
		i += size
	}
	b.write_u8(`"`)
}
