module jinja

import math
import strconv

// Helpers that write and read text as Rust's standard library does, which
// MiniJinja's output and error messages follow.

// debug_str writes a string as Rust's Debug does: in double quotes, with
// escapes for quotes, backslashes and control characters.
fn debug_str(s string) string {
	mut out := []u8{cap: s.len + 2}
	out << `"`
	for r in s.runes() {
		match r {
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
			`\r` {
				out << `\\`
				out << `r`
			}
			`\t` {
				out << `\\`
				out << `t`
			}
			`\0` {
				out << `\\`
				out << `0`
			}
			else {
				if r < 0x20 || r == 0x7f || (r >= 0x80 && r < 0xa0) {
					out << '\\u{${u32(r):x}}'.bytes()
				} else {
					out << r.str().bytes()
				}
			}
		}
	}
	out << `"`
	return out.bytestr()
}

// is_whitespace is Rust's char::is_whitespace: Unicode's White_Space.
fn is_whitespace(r rune) bool {
	return match r {
		`\t`, `\n`, 0x0b, 0x0c, `\r`, ` `, 0x85, 0xa0, 0x1680, 0x2028, 0x2029, 0x202f, 0x205f,
		0x3000 {
			true
		}
		else {
			r >= 0x2000 && r <= 0x200a
		}
	}
}

// is_ascii_whitespace is Rust's u8::is_ascii_whitespace, which leaves out
// the vertical tab.
fn is_ascii_whitespace(b u8) bool {
	return b == ` ` || b == `\t` || b == `\n` || b == 0x0c || b == `\r`
}

// trim_start and trim_end trim Unicode whitespace, as Rust's str methods.
fn trim_start(s string) string {
	mut i := 0
	for i < s.len {
		r, size := decode_rune(s, i)
		if !is_whitespace(r) {
			break
		}
		i += size
	}
	return s[i..]
}

fn trim_end(s string) string {
	mut end := s.len
	for end > 0 {
		start := rune_start_before(s, end)
		r, _ := decode_rune(s, start)
		if !is_whitespace(r) {
			break
		}
		end = start
	}
	return s[..end]
}

fn trim(s string) string {
	return trim_end(trim_start(s))
}

// decode_rune reads the UTF-8 rune at byte i and its size.
fn decode_rune(s string, i int) (rune, int) {
	b := s[i]
	if b < 0x80 {
		return rune(b), 1
	}
	size := utf8_size(b)
	if size == 1 || i + size > s.len {
		return rune(0xfffd), 1
	}
	r := s[i..i + size].runes()
	if r.len == 0 {
		return rune(0xfffd), 1
	}
	return r[0], size
}

fn utf8_size(b u8) int {
	if b < 0x80 {
		return 1
	}
	if b >> 5 == 0b110 {
		return 2
	}
	if b >> 4 == 0b1110 {
		return 3
	}
	if b >> 3 == 0b11110 {
		return 4
	}
	return 1
}

// rune_start_before returns the start of the rune that ends at byte end.
fn rune_start_before(s string, end int) int {
	mut i := end - 1
	for i > 0 && s[i] & 0xc0 == 0x80 {
		i--
	}
	return i
}

// shortest_digits returns the shortest decimal digits that read back as f
// (f > 0) and the exponent: f is 0.digits times 10 to the exponent.
fn shortest_digits(f f64) (string, int) {
	text := strconv.ftoa_64(f)
	mut s := text.trim_left('+-')
	mantissa := s.all_before('e')
	exp := if s.contains('e') { s.all_after('e').int() } else { 0 }
	digits := mantissa.replace('.', '').trim_right('0')
	if digits == '' {
		return '0', 1
	}
	return digits, exp + 1
}

// fixed_from_digits writes digits with the decimal point at point, always
// with at least one digit after it.
fn fixed_from_digits(digits string, point int) string {
	if point <= 0 {
		return '0.' + '0'.repeat(-point) + digits
	}
	if point >= digits.len {
		return digits + '0'.repeat(point - digits.len) + '.0'
	}
	return digits[..point] + '.' + digits[point..]
}

// f64_display writes a float as Rust's Display does: the shortest digits
// that read back, never with an exponent, and with no fraction for a whole
// number.
fn f64_display(f f64) string {
	if math.is_nan(f) {
		return 'NaN'
	}
	if math.is_inf(f, 1) {
		return 'inf'
	}
	if math.is_inf(f, -1) {
		return '-inf'
	}
	sign := if math.signbit(f) { '-' } else { '' }
	if f == 0 {
		return sign + '0'
	}
	digits, point := shortest_digits(math.abs(f))
	text := fixed_from_digits(digits, point)
	return sign + text.trim_string_right('.0')
}

// f64_debug writes a float as Rust's Debug does: like Display but with a
// fraction always, and with an exponent below 1e-4 or from 1e16.
fn f64_debug(f f64) string {
	if math.is_nan(f) {
		return 'NaN'
	}
	if math.is_inf(f, 1) {
		return 'inf'
	}
	if math.is_inf(f, -1) {
		return '-inf'
	}
	sign := if math.signbit(f) { '-' } else { '' }
	if f == 0 {
		return sign + '0.0'
	}
	a := math.abs(f)
	digits, point := shortest_digits(a)
	if a < 1e-4 || a >= 1e16 {
		exp := point - 1
		mantissa := if digits.len > 1 { digits[..1] + '.' + digits[1..] } else { digits }
		return '${sign}${mantissa}e${exp}'
	}
	return sign + fixed_from_digits(digits, point)
}
