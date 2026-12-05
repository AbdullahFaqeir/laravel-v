module validation

import strings

// decode_json reads JSON text as a Value: objects as maps, arrays as
// lists and numbers as f64, as Go decodes JSON into any. Names may not
// repeat and text must be valid UTF-8, as Go's encoding/json/v2 has it.
pub fn decode_json(text string) !Value {
	mut numbers := map[string]string{}
	return decode_json_numbers(text, mut numbers)
}

// decode_json_numbers reads JSON text like decode_json and records the
// text of each number by its JSON pointer, for numbers that lose their
// spelling as f64, such as 1.10 or 12345678901234567890.
pub fn decode_json_numbers(text string, mut numbers map[string]string) !Value {
	mut p := JsonReader{
		s: text
	}
	p.space()
	value := p.value('', 0, mut numbers)!
	p.space()
	if p.i != text.len {
		return p.fail('text after the JSON value')
	}
	return value
}

struct JsonReader {
	s      string
	limits JsonLimits
mut:
	i         int
	fields    int
	key_bytes i64
}

// JsonLimits bounds a request's JSON body as the Go port's web package
// does: its nesting, its members and elements, and the bytes of its keys
// with their parents' keys. A negative limit is none; a zero depth is none.
pub struct JsonLimits {
pub:
	max_depth     int = -1
	max_fields    int = -1
	max_key_bytes i64 = -1
}

// JsonLimitError reports JSON that goes over a limit.
pub struct JsonLimitError {
	Error
pub:
	// kind is depth, fields or key_bytes.
	kind string
}

pub fn (e JsonLimitError) msg() string {
	return 'validation: JSON over its ${e.kind} limit'
}

// decode_request_json reads a JSON body as decode_json_numbers does,
// checking limits in the order Go's tokenizer meets them.
pub fn decode_request_json(text string, limits JsonLimits, mut numbers map[string]string) !Value {
	mut p := JsonReader{
		s:      text
		limits: limits
	}
	p.space()
	value := p.value('', 0, mut numbers)!
	p.space()
	if p.i != text.len {
		return p.fail('text after the JSON value')
	}
	return value
}

fn decimal_digits(n_in i64) i64 {
	mut n := n_in
	mut digits := i64(1)
	for n >= 10 {
		n /= 10
		digits++
	}
	return digits
}

// counted records one member or element and its key's bytes.
fn (mut p JsonReader) counted(key_len i64, parent_prefix i64) !i64 {
	if p.limits.max_fields >= 0 {
		p.fields++
		if p.fields > p.limits.max_fields {
			return JsonLimitError{
				kind: 'fields'
			}
		}
	}
	if p.limits.max_key_bytes >= 0 {
		p.key_bytes += parent_prefix + key_len
		if p.key_bytes > p.limits.max_key_bytes {
			return JsonLimitError{
				kind: 'key_bytes'
			}
		}
	}
	return parent_prefix + key_len + 1
}

const max_json_depth = 10000

fn (p &JsonReader) fail(what string) IError {
	return error('validation: invalid JSON at offset ${p.i}: ${what}')
}

fn (mut p JsonReader) space() {
	for p.i < p.s.len && p.s[p.i] in [` `, `\t`, `\n`, `\r`] {
		p.i++
	}
}

fn (mut p JsonReader) value(ptr string, depth int, mut numbers map[string]string) !Value {
	return p.value_in(ptr, depth, 0, -1, mut numbers)
}

// value_in reads a value. element is the value's index in its array, or
// -1; prefix is the bytes of the keys above it, with their separators.
fn (mut p JsonReader) value_in(ptr string, depth int, prefix i64, element int, mut numbers map[string]string) !Value {
	if depth > max_json_depth {
		return p.fail('too deep')
	}
	if p.i >= p.s.len {
		return p.fail('unexpected end')
	}
	c := p.s[p.i]
	mut own_prefix := prefix
	if c == `{` || c == `[` {
		if p.limits.max_depth > 0 && depth + 1 > p.limits.max_depth {
			return JsonLimitError{
				kind: 'depth'
			}
		}
		if element >= 0 {
			own_prefix = p.counted(decimal_digits(element), prefix)!
		}
	}
	match c {
		`{` {
			p.i++
			mut out := map[string]Value{}
			p.space()
			if p.i < p.s.len && p.s[p.i] == `}` {
				p.i++
				return out
			}
			for {
				p.space()
				if p.i >= p.s.len || p.s[p.i] != `"` {
					return p.fail('expected a name')
				}
				name := p.text()!
				if name in out {
					return p.fail('duplicate name ${name}')
				}
				member_prefix := p.counted(name.len, own_prefix)!
				p.space()
				if p.i >= p.s.len || p.s[p.i] != `:` {
					return p.fail('expected a colon')
				}
				p.i++
				p.space()
				out[name] = p.value_in(append_token(ptr, name), depth + 1, member_prefix, -1, mut
					numbers)!
				p.space()
				if p.i < p.s.len && p.s[p.i] == `,` {
					p.i++
					continue
				}
				if p.i < p.s.len && p.s[p.i] == `}` {
					p.i++
					return out
				}
				return p.fail('expected a comma or a closing brace')
			}
		}
		`[` {
			p.i++
			mut out := []Value{}
			p.space()
			if p.i < p.s.len && p.s[p.i] == `]` {
				p.i++
				return out
			}
			for {
				p.space()
				out << p.value_in(append_token(ptr, out.len.str()), depth + 1, own_prefix, out.len, mut
					numbers)!
				p.space()
				if p.i < p.s.len && p.s[p.i] == `,` {
					p.i++
					continue
				}
				if p.i < p.s.len && p.s[p.i] == `]` {
					p.i++
					return out
				}
				return p.fail('expected a comma or a closing bracket')
			}
		}
		else {}
	}
	scalar := p.scalar(ptr, mut numbers)!
	if element >= 0 {
		p.counted(decimal_digits(element), prefix)!
	}
	return scalar
}

fn (mut p JsonReader) scalar(ptr string, mut numbers map[string]string) !Value {
	c := p.s[p.i]
	match c {
		`"` {
			return p.text()!
		}
		`t` {
			return p.word('true', Value(true))!
		}
		`f` {
			return p.word('false', Value(false))!
		}
		`n` {
			return p.word('null', null)!
		}
		else {
			start := p.i
			p.number()!
			raw := p.s[start..p.i]
			n := strtod(raw) or { return p.fail('number out of range') }
			numbers[ptr] = raw
			return n
		}
	}
	return p.fail('unexpected character')
}

fn (mut p JsonReader) word(word string, value Value) !Value {
	if p.s[p.i..].starts_with(word) {
		p.i += word.len
		return value
	}
	return p.fail('unexpected character')
}

fn (mut p JsonReader) number() ! {
	if p.i < p.s.len && p.s[p.i] == `-` {
		p.i++
	}
	if p.i >= p.s.len {
		return p.fail('expected a number')
	}
	if p.s[p.i] == `0` {
		p.i++
	} else if p.s[p.i] >= `1` && p.s[p.i] <= `9` {
		for p.i < p.s.len && p.s[p.i] >= `0` && p.s[p.i] <= `9` {
			p.i++
		}
	} else {
		return p.fail('unexpected character')
	}
	if p.i < p.s.len && p.s[p.i] == `.` {
		p.i++
		start := p.i
		for p.i < p.s.len && p.s[p.i] >= `0` && p.s[p.i] <= `9` {
			p.i++
		}
		if p.i == start {
			return p.fail('expected a digit')
		}
	}
	if p.i < p.s.len && (p.s[p.i] == `e` || p.s[p.i] == `E`) {
		p.i++
		if p.i < p.s.len && (p.s[p.i] == `+` || p.s[p.i] == `-`) {
			p.i++
		}
		start := p.i
		for p.i < p.s.len && p.s[p.i] >= `0` && p.s[p.i] <= `9` {
			p.i++
		}
		if p.i == start {
			return p.fail('expected a digit')
		}
	}
}

fn (mut p JsonReader) text() !string {
	p.i++
	mut b := strings.new_builder(16)
	for p.i < p.s.len {
		c := p.s[p.i]
		if c == `"` {
			p.i++
			return b.str()
		}
		if c < 0x20 {
			return p.fail('control character in a string')
		}
		if c == `\\` {
			p.i++
			if p.i >= p.s.len {
				break
			}
			e := p.s[p.i]
			p.i++
			match e {
				`"` { b.write_u8(`"`) }
				`\\` { b.write_u8(`\\`) }
				`/` { b.write_u8(`/`) }
				`b` { b.write_u8(8) }
				`f` { b.write_u8(12) }
				`n` { b.write_u8(`\n`) }
				`r` { b.write_u8(`\r`) }
				`t` { b.write_u8(`\t`) }
				`u` {
					mut r := p.hex4()!
					if r >= 0xD800 && r <= 0xDBFF {
						if p.i + 1 < p.s.len && p.s[p.i] == `\\` && p.s[p.i + 1] == `u` {
							p.i += 2
							low := p.hex4()!
							if low < 0xDC00 || low > 0xDFFF {
								return p.fail('invalid surrogate pair')
							}
							r = 0x10000 + ((r - 0xD800) << 10) + (low - 0xDC00)
						} else {
							return p.fail('invalid surrogate pair')
						}
					} else if r >= 0xDC00 && r <= 0xDFFF {
						return p.fail('invalid surrogate pair')
					}
					b.write_string(encode_rune(rune(r)))
				}
				else {
					return p.fail('invalid escape')
				}
			}
			continue
		}
		if c < 0x80 {
			b.write_u8(c)
			p.i++
			continue
		}
		r, size := decode_rune(p.s, p.i)
		if r == rune_error && size == 1 {
			return p.fail('invalid UTF-8')
		}
		b.write_string(p.s[p.i..p.i + size])
		p.i += size
	}
	return p.fail('unterminated string')
}

fn (mut p JsonReader) hex4() !int {
	if p.i + 4 > p.s.len {
		return p.fail('short escape')
	}
	mut v := 0
	for k in 0 .. 4 {
		c := p.s[p.i + k]
		d := if c >= `0` && c <= `9` {
			int(c - `0`)
		} else if c >= `a` && c <= `f` {
			int(c - `a`) + 10
		} else if c >= `A` && c <= `F` {
			int(c - `A`) + 10
		} else {
			return p.fail('invalid escape')
		}
		v = v * 16 + d
	}
	p.i += 4
	return v
}

// data_of decodes a JSON object as request data.
pub fn data_of(text string) !map[string]Value {
	value := decode_json(text)!
	if value is map[string]Value {
		return value
	}
	return error('validation: request data must be a JSON object')
}
