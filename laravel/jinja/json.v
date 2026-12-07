module jinja

import encoding.base64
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

// MarshalOptions are how marshal writes JSON.
@[params]
pub struct MarshalOptions {
pub:
	// escape_html writes <, > and & as <, > and &, so the
	// JSON can sit in a <script> element, as Go's EscapeForHTML.
	escape_html bool
}

// marshal writes a value as compact JSON, as Go's encoding/json does:
// maps keep their order, whole floats have no ".0", floats past 1e21 or
// below 1e-6 take an exponent (1e+300), bytes are base64, and NaN or an
// infinity fails. Invalid UTF-8 is written as U+FFFD.
pub fn marshal(v Value, opts MarshalOptions) !string {
	mut out := strings.new_builder(64)
	marshal_into(mut out, v, opts)!
	return out.str()
}

fn marshal_into(mut out strings.Builder, v Value, opts MarshalOptions) ! {
	match v.repr {
		.none_, .undefined {
			out.write_string('null')
		}
		.invalid {
			return error(v.display())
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
			out.write_string(go_float(v.f)!)
		}
		.string {
			marshal_string(mut out, v.s, opts.escape_html)
		}
		.bytes {
			marshal_string(mut out, base64.encode(v.b), false)
		}
		.object {
			o := v.obj or { return }
			match o.repr() {
				.plain {
					marshal_string(mut out, object_render(o), opts.escape_html)
				}
				.seq, .iterable {
					mut it := object_try_iter(o) or { empty_iter() }
					out.write_u8(`[`)
					for i, item in it.collect() {
						if i > 0 {
							out.write_u8(`,`)
						}
						marshal_into(mut out, item, opts)!
					}
					out.write_u8(`]`)
				}
				.map {
					pairs := object_try_iter_pairs(o) or { []Pair{} }
					out.write_u8(`{`)
					for i, p in pairs {
						if i > 0 {
							out.write_u8(`,`)
						}
						marshal_string(mut out, json_key(p.key)!, opts.escape_html)
						out.write_u8(`:`)
						marshal_into(mut out, p.value, opts)!
					}
					out.write_u8(`}`)
				}
			}
		}
	}
}

// marshal_string writes a JSON string as Go does: the short escapes for
// \b, \f, \n, \r and \t, \u00XX for the other control characters, and
// U+FFFD for each byte of invalid UTF-8.
fn marshal_string(mut out strings.Builder, s string, escape_html bool) {
	out.write_u8(`"`)
	mut i := 0
	for i < s.len {
		c := s[i]
		if c < 0x80 {
			match c {
				`"` { out.write_string('\\"') }
				`\\` { out.write_string('\\\\') }
				`\n` { out.write_string('\\n') }
				`\r` { out.write_string('\\r') }
				`\t` { out.write_string('\\t') }
				0x08 { out.write_string('\\b') }
				0x0c { out.write_string('\\f') }
				`<`, `>`, `&` {
					if escape_html {
						out.write_string('\\u00${c:02x}')
					} else {
						out.write_u8(c)
					}
				}
				else {
					if c < 0x20 {
						out.write_string('\\u00${c:02x}')
					} else {
						out.write_u8(c)
					}
				}
			}
			i++
			continue
		}
		n := utf8_sequence_len(s, i)
		if n == 0 {
			out.write_string('�')
			i++
			continue
		}
		out.write_string(s[i..i + n])
		i += n
	}
	out.write_u8(`"`)
}

// utf8_sequence_len is the length of the valid UTF-8 sequence at i, or 0.
fn utf8_sequence_len(s string, i int) int {
	c := s[i]
	n, min := if c & 0xe0 == 0xc0 {
		2, u32(0x80)
	} else if c & 0xf0 == 0xe0 {
		3, u32(0x800)
	} else if c & 0xf8 == 0xf0 {
		4, u32(0x10000)
	} else {
		0, u32(0)
	}
	if n == 0 || i + n > s.len {
		return 0
	}
	mut r := u32(c) & (u32(0x7f) >> n)
	for j in 1 .. n {
		b := s[i + j]
		if b & 0xc0 != 0x80 {
			return 0
		}
		r = (r << 6) | u32(b & 0x3f)
	}
	if r < min || r > 0x10ffff || (r >= 0xd800 && r <= 0xdfff) {
		return 0
	}
	return n
}

// go_float writes a float as Go's encoding/json: the shortest digits that
// read back, in plain notation from 1e-6 up to 1e21 and with an exponent
// of at least one digit otherwise.
fn go_float(f f64) !string {
	if math.is_nan(f) || math.is_inf(f, 0) {
		// Go names them as strconv.FormatFloat does.
		name := if math.is_nan(f) {
			'NaN'
		} else if f > 0 {
			'+Inf'
		} else {
			'-Inf'
		}
		return error('json: unsupported value: ${name}')
	}
	sign := if math.signbit(f) { '-' } else { '' }
	if f == 0 {
		return sign + '0'
	}
	abs := math.abs(f)
	digits, point := shortest_digits(abs)
	if abs < 1e-6 || abs >= 1e21 {
		exp := point - 1
		mantissa := if digits.len == 1 { digits } else { digits[..1] + '.' + digits[1..] }
		exp_sign := if exp < 0 { '-' } else { '+' }
		exp_abs := if exp < 0 { -exp } else { exp }
		exp_text := if exp_abs < 10 && exp >= 0 { '0${exp_abs}' } else { exp_abs.str() }
		return '${sign}${mantissa}e${exp_sign}${exp_text}'
	}
	if point <= 0 {
		return sign + '0.' + '0'.repeat(-point) + digits
	}
	if point >= digits.len {
		return sign + digits + '0'.repeat(point - digits.len)
	}
	return sign + digits[..point] + '.' + digits[point..]
}
