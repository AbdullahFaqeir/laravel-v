module jinja

import math
import strings

// to_json serializes a value as serde_json does, compact when indent is
// below zero and pretty-printed with that many spaces otherwise.
pub fn to_json(v Value, indent int) !string {
	mut out := strings.new_builder(64)
	write_json(mut out, v, indent, 0)!
	return out.str()
}

fn write_json(mut out strings.Builder, v Value, indent int, depth int) ! {
	match v.repr {
		.none_, .undefined, .invalid {
			out.write_string('null')
		}
		.bool {
			out.write_string(if v.flag { 'true' } else { 'false' })
		}
		.u64 {
			out.write_string(v.u.str())
		}
		.i64 {
			out.write_string(v.i.str())
		}
		.u128, .i128 {
			out.write_string(v.wide.str())
		}
		.f64 {
			out.write_string(json_float(v.f))
		}
		.string {
			write_json_string(mut out, v.s)
		}
		.bytes {
			items := v.b.map(from_u64(u64(it)))
			write_json_seq(mut out, items, indent, depth)!
		}
		.object {
			o := v.obj or { return }
			match o.repr() {
				.plain {
					write_json_string(mut out, object_render(o))
				}
				.seq, .iterable {
					mut it := object_try_iter(o) or { empty_iter() }
					write_json_seq(mut out, it.collect(), indent, depth)!
				}
				.map {
					pairs := object_try_iter_pairs(o) or { []Pair{} }
					if pairs.len == 0 {
						out.write_string('{}')
						return
					}
					out.write_u8(`{`)
					for i, p in pairs {
						if i > 0 {
							out.write_u8(`,`)
						}
						json_newline(mut out, indent, depth + 1)
						write_json_string(mut out, json_key(p.key)!)
						out.write_string(if indent >= 0 { ': ' } else { ':' })
						write_json(mut out, p.value, indent, depth + 1)!
					}
					json_newline(mut out, indent, depth)
					out.write_u8(`}`)
				}
			}
		}
	}
}

fn write_json_seq(mut out strings.Builder, items []Value, indent int, depth int) ! {
	if items.len == 0 {
		out.write_string('[]')
		return
	}
	out.write_u8(`[`)
	for i, item in items {
		if i > 0 {
			out.write_u8(`,`)
		}
		json_newline(mut out, indent, depth + 1)
		write_json(mut out, item, indent, depth + 1)!
	}
	json_newline(mut out, indent, depth)
	out.write_u8(`]`)
}

fn json_newline(mut out strings.Builder, indent int, depth int) {
	if indent < 0 {
		return
	}
	out.write_u8(`\n`)
	out.write_string(' '.repeat(indent * depth))
}

// json_key is a map key as serde_json writes it: strings as they are,
// numbers and bools as their text.
fn json_key(k Value) !string {
	return match k.repr {
		.string { k.s }
		.u64, .i64, .u128, .i128, .bool { k.display() }
		.f64 { json_float(k.f) }
		else { new_error(.invalid_operation, 'cannot serialize to JSON').with_source(error('key must be a string')) }
	}
}

fn write_json_string(mut out strings.Builder, s string) {
	out.write_u8(`"`)
	for c in s.bytes() {
		match c {
			`"` {
				out.write_string('\\"')
			}
			`\\` {
				out.write_string('\\\\')
			}
			`\n` {
				out.write_string('\\n')
			}
			`\r` {
				out.write_string('\\r')
			}
			`\t` {
				out.write_string('\\t')
			}
			0x08 {
				out.write_string('\\b')
			}
			0x0c {
				out.write_string('\\f')
			}
			else {
				if c < 0x20 {
					out.write_string('\\u00${c:02x}')
				} else {
					out.write_u8(c)
				}
			}
		}
	}
	out.write_u8(`"`)
}

// json_float writes a float as serde_json does with ryu: whole numbers
// with ".0", an exponent past 16 digits or below 1e-5, and null for NaN
// and the infinities.
fn json_float(f f64) string {
	if math.is_nan(f) || math.is_inf(f, 0) {
		return 'null'
	}
	sign := if math.signbit(f) { '-' } else { '' }
	if f == 0 {
		return sign + '0.0'
	}
	digits, point := shortest_digits(math.abs(f))
	length := digits.len
	k := point - length
	kk := point
	if k >= 0 && kk <= 16 {
		return sign + digits + '0'.repeat(k) + '.0'
	}
	if kk > 0 && kk <= 16 {
		return sign + digits[..kk] + '.' + digits[kk..]
	}
	if kk > -5 && kk <= 0 {
		return sign + '0.' + '0'.repeat(-kk) + digits
	}
	exp := kk - 1
	if length == 1 {
		return '${sign}${digits}e${exp}'
	}
	return '${sign}${digits[..1]}.${digits[1..]}e${exp}'
}

// from_json parses JSON into a value as serde_json would deserialize it:
// objects keep their key order, integers are u64 (or i64 when negative)
// and other numbers f64.
pub fn from_json(text string) !Value {
	mut p := JsonParser{
		s: text
	}
	p.skip_ws()
	v := p.parse_value()!
	p.skip_ws()
	if p.i != p.s.len {
		return new_error(.cannot_deserialize, 'trailing characters')
	}
	return v
}

struct JsonParser {
	s string
mut:
	i int
}

fn (mut p JsonParser) skip_ws() {
	for p.i < p.s.len && p.s[p.i] in [` `, `\t`, `\n`, `\r`] {
		p.i++
	}
}

fn (mut p JsonParser) fail(msg string) TemplateError {
	return new_error(.cannot_deserialize, '${msg} at ${p.i}')
}

fn (mut p JsonParser) parse_value() !Value {
	if p.i >= p.s.len {
		return p.fail('unexpected end')
	}
	c := p.s[p.i]
	match c {
		`{` {
			p.i++
			mut m := new_value_map()
			p.skip_ws()
			if p.i < p.s.len && p.s[p.i] == `}` {
				p.i++
				return from_map(m)
			}
			for {
				p.skip_ws()
				key := p.parse_string()!
				p.skip_ws()
				if p.i >= p.s.len || p.s[p.i] != `:` {
					return p.fail('expected :')
				}
				p.i++
				p.skip_ws()
				v := p.parse_value()!
				m.insert(from_str(key), v)
				p.skip_ws()
				if p.i < p.s.len && p.s[p.i] == `,` {
					p.i++
					continue
				}
				if p.i < p.s.len && p.s[p.i] == `}` {
					p.i++
					return from_map(m)
				}
				return p.fail('expected , or }')
			}
		}
		`[` {
			p.i++
			mut items := []Value{}
			p.skip_ws()
			if p.i < p.s.len && p.s[p.i] == `]` {
				p.i++
				return from_seq(items)
			}
			for {
				p.skip_ws()
				items << p.parse_value()!
				p.skip_ws()
				if p.i < p.s.len && p.s[p.i] == `,` {
					p.i++
					continue
				}
				if p.i < p.s.len && p.s[p.i] == `]` {
					p.i++
					return from_seq(items)
				}
				return p.fail('expected , or ]')
			}
		}
		`"` {
			return from_str(p.parse_string()!)
		}
		`t` {
			return p.literal('true', from_bool(true))
		}
		`f` {
			return p.literal('false', from_bool(false))
		}
		`n` {
			return p.literal('null', none_value)
		}
		else {
			return p.parse_number()
		}
	}
	return p.fail('unexpected')
}

fn (mut p JsonParser) literal(word string, v Value) !Value {
	if p.s[p.i..].starts_with(word) {
		p.i += word.len
		return v
	}
	return p.fail('unexpected literal')
}

fn (mut p JsonParser) parse_number() !Value {
	start := p.i
	if p.i < p.s.len && p.s[p.i] == `-` {
		p.i++
	}
	for p.i < p.s.len && p.s[p.i].is_digit() {
		p.i++
	}
	mut is_float := false
	if p.i < p.s.len && p.s[p.i] == `.` {
		is_float = true
		p.i++
		for p.i < p.s.len && p.s[p.i].is_digit() {
			p.i++
		}
	}
	if p.i < p.s.len && (p.s[p.i] == `e` || p.s[p.i] == `E`) {
		is_float = true
		p.i++
		if p.i < p.s.len && (p.s[p.i] == `+` || p.s[p.i] == `-`) {
			p.i++
		}
		for p.i < p.s.len && p.s[p.i].is_digit() {
			p.i++
		}
	}
	text := p.s[start..p.i]
	if text.len == 0 || text == '-' {
		return p.fail('invalid number')
	}
	if !is_float {
		if text.starts_with('-') {
			if v := parse_uint(text[1..], 10, 64) {
				if v <= u64(max_i64) + 1 {
					return from_i64(if v == u64(max_i64) + 1 { min_i64 } else { -i64(v) })
				}
			}
		} else if v := parse_uint(text, 10, 64) {
			return from_u64(v)
		}
	}
	return from_f64(text.f64())
}

fn (mut p JsonParser) parse_string() !string {
	if p.i >= p.s.len || p.s[p.i] != `"` {
		return p.fail('expected string')
	}
	p.i++
	mut out := []u8{}
	for p.i < p.s.len {
		c := p.s[p.i]
		if c == `"` {
			p.i++
			return out.bytestr()
		}
		if c == `\\` {
			p.i++
			if p.i >= p.s.len {
				break
			}
			e := p.s[p.i]
			p.i++
			match e {
				`"`, `\\`, `/` {
					out << e
				}
				`b` {
					out << 0x08
				}
				`f` {
					out << 0x0c
				}
				`n` {
					out << `\n`
				}
				`r` {
					out << `\r`
				}
				`t` {
					out << `\t`
				}
				`u` {
					mut code := u32(parse_uint(p.s[p.i..p.i + 4], 16, 16) or {
						return p.fail('bad escape')
					})
					p.i += 4
					if code >= 0xd800 && code <= 0xdbff && p.s[p.i..].starts_with('\\u') {
						low := u32(parse_uint(p.s[p.i + 2..p.i + 6], 16, 16) or {
							return p.fail('bad escape')
						})
						p.i += 6
						code = 0x10000 + ((code - 0xd800) << 10) + (low - 0xdc00)
					}
					out << rune(code).bytes()
				}
				else {
					return p.fail('bad escape')
				}
			}
			continue
		}
		out << c
		p.i++
	}
	return p.fail('unterminated string')
}
