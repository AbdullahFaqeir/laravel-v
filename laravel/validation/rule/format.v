module rule

import laravel.numeric as num
import laravel.regexp
import laravel.validation

// uuid needs a hyphenated UUID of 36 characters.
pub const uuid = Check{
	name:   'uuid'
	passes: fn (f validation.Field) bool {
		parse_uuid(f.str()) or { return false }
		return true
	}
}

// ulid needs a ULID of 26 characters, such as 01ARZ3NDEKTSV4RRFFQ69G5FAV.
pub const ulid = Check{
	name:   'ulid'
	passes: fn (f validation.Field) bool {
		value := text_of(f) or { return false }
		if value.len != 26 || value[0] < `0` || value[0] > `7` {
			return false
		}
		for c in value[1..] {
			if !is_crockford(c) {
				return false
			}
		}
		return true
	}
}

// ip needs an IPv4 or IPv6 address without a zone.
pub const ip = ip_rule('ip', fn (a IpAddr) bool {
	return true
})

// ipv4 needs an IPv4 address.
pub const ipv4 = ip_rule('ipv4', fn (a IpAddr) bool {
	return a.is4
})

// ipv6 needs an IPv6 address without a zone.
pub const ipv6 = ip_rule('ipv6', fn (a IpAddr) bool {
	return !a.is4
})

// mac_address needs a MAC address of 6 bytes, such as 00:1A:2B:3C:4D:5E.
pub const mac_address = Check{
	name:   'mac_address'
	passes: fn (f validation.Field) bool {
		n := parse_mac(f.str()) or { return false }
		return n == 6
	}
}

// hex_color needs a color of 3, 4, 6 or 8 hexadecimal digits after a #,
// such as #1e90ff or #fff.
pub const hex_color = Check{
	name:   'hex_color'
	passes: fn (f validation.Field) bool {
		mut value := text_of(f) or { return false }
		if value.ends_with('\n') {
			value = value[..value.len - 1]
		}
		if value.len < 1 || value[0] != `#` {
			return false
		}
		hex := value[1..]
		if hex.len !in [3, 4, 6, 8] {
			return false
		}
		for c in hex {
			if !is_hex(c) {
				return false
			}
		}
		return true
	}
}

// json needs text that is one JSON value, nested at most 511 levels deep.
// A finite number and true pass too, as HTML forms send them as text.
pub const json = Check{
	name:   'json'
	passes: fn (f validation.Field) bool {
		value := f.value
		match value {
			f64 { return is_finite(value) }
			f32 { return is_finite(f64(value)) }
			i64, u64, validation.Enum { return true }
			num.Decimal { return valid_json(value.str()) }
			bool { return value }
			string { return valid_json(value) }
			else { return false }
		}
	}
}

// base64 needs strict, padded standard Base64 text without line breaks.
pub const base64 = Check{
	name:   'base64'
	passes: fn (f validation.Field) bool {
		value := string_value(f.value) or { return false }
		return valid_base64(value) && !value.contains_any('\r\n')
	}
}

// uuid_version needs a hyphenated UUID of the given version, such as 4 or
// 7.
pub fn uuid_version(version int) Check {
	return Check{
		name:   'uuid'
		passes: fn [version] (f validation.Field) bool {
			id := parse_uuid(f.str()) or { return false }
			return int(id[6] >> 4) == version
		}
	}
}

fn is_hex(c u8) bool {
	return (c >= `0` && c <= `9`) || (c >= `a` && c <= `f`) || (c >= `A` && c <= `F`)
}

fn hex_value(c u8) u8 {
	return if c >= `0` && c <= `9` {
		c - `0`
	} else if c >= `a` && c <= `f` {
		c - `a` + 10
	} else {
		c - `A` + 10
	}
}

// is_crockford reports whether c is a digit of Crockford's Base32, as a
// ULID writes them.
fn is_crockford(c u8) bool {
	if c >= `0` && c <= `9` {
		return true
	}
	lower := if c >= `A` && c <= `Z` { c + 32 } else { c }
	return lower >= `a` && lower <= `z` && lower !in [`i`, `l`, `o`, `u`]
}

// parse_uuid reads a hyphenated UUID of 36 characters, as Go's uuid.Parse
// does for that length.
fn parse_uuid(s string) ?[]u8 {
	if s.len != 36 || s[8] != `-` || s[13] != `-` || s[18] != `-` || s[23] != `-` {
		return none
	}
	mut out := []u8{cap: 16}
	mut i := 0
	for i < 36 {
		if i in [8, 13, 18, 23] {
			i++
			continue
		}
		if !is_hex(s[i]) || !is_hex(s[i + 1]) {
			return none
		}
		out << (hex_value(s[i]) << 4) | hex_value(s[i + 1])
		i += 2
	}
	return out
}

// IpAddr is a parsed IP address.
struct IpAddr {
	is4  bool
	zone string
}

fn ip_rule(name string, version fn (IpAddr) bool) Check {
	return Check{
		name:   name
		passes: fn [version] (f validation.Field) bool {
			address := parse_ip(f.str()) or { return false }
			return address.zone == '' && version(address)
		}
	}
}

// parse_ip reads an IP address as Go's netip.ParseAddr does: four decimal
// fields without leading zeros, or IPv6 with an optional zone.
fn parse_ip(s string) ?IpAddr {
	for c in s {
		match c {
			`.` {
				parse_ipv4_fields(s)?
				return IpAddr{
					is4: true
				}
			}
			`:` {
				return parse_ipv6(s)
			}
			`%` {
				return none
			}
			else {}
		}
	}
	return none
}

fn parse_ipv4_fields(s string) ?[]u8 {
	mut fields := []u8{len: 4}
	mut val := 0
	mut pos := 0
	mut dig_len := 0
	for i in 0 .. s.len {
		c := s[i]
		if c >= `0` && c <= `9` {
			if dig_len == 1 && val == 0 {
				return none
			}
			val = val * 10 + int(c - `0`)
			dig_len++
			if val > 255 {
				return none
			}
		} else if c == `.` {
			if i == 0 || i == s.len - 1 || s[i - 1] == `.` {
				return none
			}
			if pos == 3 {
				return none
			}
			fields[pos] = u8(val)
			pos++
			val = 0
			dig_len = 0
		} else {
			return none
		}
	}
	if pos < 3 {
		return none
	}
	fields[3] = u8(val)
	return fields
}

fn parse_ipv6(input string) ?IpAddr {
	mut s := input
	mut zone := ''
	if i := s.index('%') {
		zone = s[i + 1..]
		s = s[..i]
		if zone == '' {
			return none
		}
	}
	mut ellipsis := -1
	if s.len >= 2 && s[0] == `:` && s[1] == `:` {
		ellipsis = 0
		s = s[2..]
		if s.len == 0 {
			return IpAddr{
				zone: zone
			}
		}
	}
	mut i := 0
	for i < 16 {
		mut off := 0
		mut acc := u32(0)
		for off < s.len {
			c := s[off]
			if !is_hex(c) {
				break
			}
			acc = (acc << 4) + u32(hex_value(c))
			if off > 3 {
				return none
			}
			if acc > 0xFFFF {
				return none
			}
			off++
		}
		if off == 0 {
			return none
		}
		if off < s.len && s[off] == `.` {
			if ellipsis < 0 && i != 12 {
				return none
			}
			if i + 4 > 16 {
				return none
			}
			parse_ipv4_fields(s)?
			s = ''
			i += 4
			break
		}
		i += 2
		s = s[off..]
		if s.len == 0 {
			break
		}
		if s[0] != `:` {
			return none
		} else if s.len == 1 {
			return none
		}
		s = s[1..]
		if s[0] == `:` {
			if ellipsis >= 0 {
				return none
			}
			ellipsis = i
			s = s[1..]
			if s.len == 0 {
				break
			}
		}
	}
	if s.len != 0 {
		return none
	}
	if i < 16 {
		if ellipsis < 0 {
			return none
		}
	} else if ellipsis >= 0 {
		return none
	}
	return IpAddr{
		zone: zone
	}
}

// parse_mac reads a MAC address as Go's net.ParseMAC does and returns how
// many bytes it has.
fn parse_mac(s string) ?int {
	if s.len < 12 {
		return none
	}
	if s[2] == `:` || s[2] == `-` {
		if (s.len + 1) % 3 != 0 {
			return none
		}
		n := (s.len + 1) / 3
		if n !in [6, 8, 20] {
			return none
		}
		mut x := 0
		for _ in 0 .. n {
			xtoi2(s[x..], s[2])?
			x += 3
		}
		return n
	}
	if s[4] == `.` {
		if (s.len + 1) % 5 != 0 {
			return none
		}
		n := 2 * (s.len + 1) / 5
		if n !in [6, 8, 20] {
			return none
		}
		mut x := 0
		for i := 0; i < n; i += 2 {
			xtoi2(s[x..x + 2], 0)?
			xtoi2(s[x + 2..], s[4])?
			x += 5
		}
		return n
	}
	if s.len % 2 != 0 {
		return none
	}
	n := s.len / 2
	if n !in [6, 8, 20] {
		return none
	}
	mut x := 0
	for _ in 0 .. n {
		xtoi2(s[x..x + 2], 0)?
		x += 2
	}
	return n
}

// xtoi2 reads the two hex digits that start s, followed by e unless s ends
// there.
fn xtoi2(s string, e u8) ?u8 {
	if s.len > 2 && s[2] != e {
		return none
	}
	if s.len < 2 || !is_hex(s[0]) || !is_hex(s[1]) {
		return none
	}
	return (hex_value(s[0]) << 4) | hex_value(s[1])
}

// valid_base64 reports whether s is padded standard Base64 whose last bits
// are zero, as Go's base64.StdEncoding.Strict() decodes it. Go skips line
// breaks while decoding; the rule refuses them itself.
fn valid_base64(input string) bool {
	s := input.replace('\r', '').replace('\n', '')
	if s.len % 4 != 0 {
		return false
	}
	for i := 0; i < s.len; i += 4 {
		quantum := s[i..i + 4]
		mut values := []int{}
		mut pad := 0
		for j, c in quantum {
			if c == `=` {
				// Padding comes only at the end, as == or =.
				if i + 4 != s.len || j < 2 {
					return false
				}
				pad++
				continue
			}
			if pad > 0 {
				return false
			}
			v := base64_value(c)
			if v < 0 {
				return false
			}
			values << v
		}
		// Strict decoding needs the bits a short final quantum leaves over
		// to be zero.
		if pad == 1 && values[2] & 0x3 != 0 {
			return false
		}
		if pad == 2 && values[1] & 0xF != 0 {
			return false
		}
	}
	return true
}

fn base64_value(c u8) int {
	return if c >= `A` && c <= `Z` {
		int(c - `A`)
	} else if c >= `a` && c <= `z` {
		int(c - `a`) + 26
	} else if c >= `0` && c <= `9` {
		int(c - `0`) + 52
	} else if c == `+` {
		62
	} else if c == `/` {
		63
	} else {
		-1
	}
}

// valid_json reports whether text is one JSON value, nested at most 511
// levels deep, its text valid UTF-8. An object may repeat a name, as
// Laravel allows.
fn valid_json(text string) bool {
	mut p := JsonCheck{
		s: text
	}
	p.skip_space()
	if !p.value(0) {
		return false
	}
	p.skip_space()
	return p.i == text.len
}

struct JsonCheck {
	s string
mut:
	i int
}

fn (mut p JsonCheck) skip_space() {
	for p.i < p.s.len && p.s[p.i] in [` `, `\t`, `\n`, `\r`] {
		p.i++
	}
}

fn (mut p JsonCheck) value(depth int) bool {
	if p.i >= p.s.len {
		return false
	}
	c := p.s[p.i]
	match c {
		`{` {
			if depth + 1 > 511 {
				return false
			}
			p.i++
			p.skip_space()
			if p.i < p.s.len && p.s[p.i] == `}` {
				p.i++
				return true
			}
			for {
				p.skip_space()
				if p.i >= p.s.len || p.s[p.i] != `"` || !p.string_token() {
					return false
				}
				p.skip_space()
				if p.i >= p.s.len || p.s[p.i] != `:` {
					return false
				}
				p.i++
				p.skip_space()
				if !p.value(depth + 1) {
					return false
				}
				p.skip_space()
				if p.i >= p.s.len {
					return false
				}
				if p.s[p.i] == `,` {
					p.i++
					continue
				}
				if p.s[p.i] == `}` {
					p.i++
					return true
				}
				return false
			}
		}
		`[` {
			if depth + 1 > 511 {
				return false
			}
			p.i++
			p.skip_space()
			if p.i < p.s.len && p.s[p.i] == `]` {
				p.i++
				return true
			}
			for {
				p.skip_space()
				if !p.value(depth + 1) {
					return false
				}
				p.skip_space()
				if p.i >= p.s.len {
					return false
				}
				if p.s[p.i] == `,` {
					p.i++
					continue
				}
				if p.s[p.i] == `]` {
					p.i++
					return true
				}
				return false
			}
		}
		`"` {
			return p.string_token()
		}
		`t` {
			return p.literal('true')
		}
		`f` {
			return p.literal('false')
		}
		`n` {
			return p.literal('null')
		}
		else {
			return p.number()
		}
	}
	return false
}

fn (mut p JsonCheck) literal(word string) bool {
	if p.s[p.i..].starts_with(word) {
		p.i += word.len
		return true
	}
	return false
}

fn (mut p JsonCheck) number() bool {
	start := p.i
	if p.i < p.s.len && p.s[p.i] == `-` {
		p.i++
	}
	if p.i >= p.s.len {
		return false
	}
	if p.s[p.i] == `0` {
		p.i++
	} else if p.s[p.i] >= `1` && p.s[p.i] <= `9` {
		for p.i < p.s.len && p.s[p.i] >= `0` && p.s[p.i] <= `9` {
			p.i++
		}
	} else {
		return false
	}
	if p.i < p.s.len && p.s[p.i] == `.` {
		p.i++
		digits := p.i
		for p.i < p.s.len && p.s[p.i] >= `0` && p.s[p.i] <= `9` {
			p.i++
		}
		if p.i == digits {
			return false
		}
	}
	if p.i < p.s.len && (p.s[p.i] == `e` || p.s[p.i] == `E`) {
		p.i++
		if p.i < p.s.len && (p.s[p.i] == `+` || p.s[p.i] == `-`) {
			p.i++
		}
		digits := p.i
		for p.i < p.s.len && p.s[p.i] >= `0` && p.s[p.i] <= `9` {
			p.i++
		}
		if p.i == digits {
			return false
		}
	}
	return p.i > start
}

// string_token reads a JSON string: no control characters, known escapes, and
// surrogates only in pairs.
fn (mut p JsonCheck) string_token() bool {
	p.i++
	for p.i < p.s.len {
		c := p.s[p.i]
		if c == `"` {
			p.i++
			return true
		}
		if c < 0x20 {
			return false
		}
		if c == `\\` {
			p.i++
			if p.i >= p.s.len {
				return false
			}
			e := p.s[p.i]
			if e in [`"`, `\\`, `/`, `b`, `f`, `n`, `r`, `t`] {
				p.i++
				continue
			}
			if e != `u` {
				return false
			}
			r := p.hex4(p.i + 1) or { return false }
			p.i += 5
			if r >= 0xD800 && r <= 0xDBFF {
				if p.i + 6 > p.s.len || p.s[p.i] != `\\` || p.s[p.i + 1] != `u` {
					return false
				}
				low := p.hex4(p.i + 2) or { return false }
				if low < 0xDC00 || low > 0xDFFF {
					return false
				}
				p.i += 6
			} else if r >= 0xDC00 && r <= 0xDFFF {
				return false
			}
			continue
		}
		if c < 0x80 {
			p.i++
			continue
		}
		r, size := validation.decode_rune(p.s, p.i)
		if r == validation.rune_error && size == 1 {
			return false
		}
		p.i += size
	}
	return false
}

fn (p &JsonCheck) hex4(at int) ?int {
	if at + 4 > p.s.len {
		return none
	}
	mut v := 0
	for k in 0 .. 4 {
		c := p.s[at + k]
		if !is_hex(c) {
			return none
		}
		v = v * 16 + int(hex_value(c))
	}
	return v
}

// regex needs text that matches the regular expression, written in the
// syntax of Go's regexp package (RE2). It panics when the pattern doesn't
// parse.
pub fn regex(pattern string) Check {
	compiled := regexp.must_compile(pattern)
	return Check{
		name:   'regex'
		passes: fn [compiled] (f validation.Field) bool {
			value := text_of(f) or { return false }
			return compiled.match_string(value)
		}
	}
}

// not_regex needs text that doesn't match the regular expression. It
// panics when the pattern doesn't parse.
pub fn not_regex(pattern string) Check {
	compiled := regexp.must_compile(pattern)
	return Check{
		name:   'not_regex'
		passes: fn [compiled] (f validation.Field) bool {
			value := text_of(f) or { return false }
			return !compiled.match_string(value)
		}
	}
}
