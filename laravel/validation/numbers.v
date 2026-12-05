module validation

import math
import math.big
import strconv
import strings

#include <stdlib.h>

fn C.strtod(&char, &&char) f64

// parse_float reads text as a finite number, after trimming spaces: an
// optional sign, digits with an optional decimal point, and an optional
// exponent, as Go's ParseFloat reads them once the syntax checks out.
// Underscores, hexadecimal, NaN and Infinity are refused.
pub fn parse_float(s string) ?f64 {
	trimmed := trim_space(s)
	if !valid_decimal_syntax(trimmed) {
		return none
	}
	return strtod(trimmed)
}

// strtod reads checked decimal text, rounding correctly; none when it
// overflows.
fn strtod(text string) ?f64 {
	copy := text.clone()
	mut end := &char(unsafe { nil })
	n := C.strtod(&char(copy.str), &end)
	if math.is_inf(n, 0) || math.is_nan(n) {
		return none
	}
	return n
}

fn valid_decimal_syntax(s string) bool {
	if s == '' {
		return false
	}
	mut body := s
	i := index_any(body, 'eE')
	if i >= 0 {
		if !valid_signed_digits(body[i + 1..]) {
			return false
		}
		body = body[..i]
	}
	if body != '' && (body[0] == `+` || body[0] == `-`) {
		body = body[1..]
	}
	whole, frac := cut(body, '.')
	return whole.len + frac.len > 0 && all_digits(whole) && all_digits(frac)
}

fn valid_signed_digits(text string) bool {
	mut s := text
	if s != '' && (s[0] == `+` || s[0] == `-`) {
		s = s[1..]
	}
	return s.len > 0 && all_digits(s)
}

// all_digits reports whether s holds ASCII digits only; true when empty.
pub fn all_digits(s string) bool {
	for c in s {
		if c < `0` || c > `9` {
			return false
		}
	}
	return true
}

fn index_any(s string, chars string) int {
	for i, c in s {
		if chars.contains_u8(c) {
			return i
		}
	}
	return -1
}

// cut splits s around the first sep, as Go's strings.Cut does: the second
// part is empty when sep isn't there.
pub fn cut(s string, sep string) (string, string) {
	i := s.index(sep) or { return s, '' }
	return s[..i], s[i + sep.len..]
}

// Rat is an exact fraction, for comparing numbers as written.
pub struct Rat {
pub:
	num big.Integer
	den big.Integer = big.one_int
}

const max_exponent = 1000
const max_digits = 1000

// parse_rat reads decimal text exactly: 0.1 is one tenth, not the float
// nearest to it. Exponents and digit counts past 1000 are refused.
pub fn parse_rat(s string) ?Rat {
	trimmed := trim_space(s)
	if trimmed == '' {
		return none
	}
	mut body := trimmed
	mut exp := 0
	i := index_any(body, 'eE')
	if i >= 0 {
		exp_text := body[i + 1..]
		if !valid_signed_digits(exp_text) {
			return none
		}
		e := atoi(exp_text) or { return none }
		if e > max_exponent || e < -max_exponent {
			return none
		}
		body, exp = body[..i], int(e)
	}
	mut sign := ''
	if body != '' && (body[0] == `+` || body[0] == `-`) {
		sign, body = body[..1], body[1..]
	}
	mut whole, mut frac := cut(body, '.')
	if whole.len + frac.len == 0 || !all_digits(whole) || !all_digits(frac) {
		return none
	}
	whole = whole.trim_left('0')
	frac = frac.trim_right('0')
	if whole == '' && frac == '' {
		return Rat{
			num: big.zero_int
		}
	}
	mut sig := ''
	mut shift := 0
	if frac == '' {
		sig = whole.trim_right('0')
		shift = exp + (whole.len - sig.len)
	} else if whole == '' {
		sig = frac.trim_left('0')
		shift = exp - frac.len
	} else {
		if whole.len + frac.len > max_digits {
			return none
		}
		sig = whole + frac
		shift = exp - frac.len
	}
	if sig.len > max_digits || shift > max_exponent || shift < -max_exponent {
		return none
	}
	mut num := big.integer_from_string(sig) or { return none }
	if sign == '-' {
		num = num.neg()
	}
	if shift > 0 {
		return Rat{
			num: num * pow10(shift)
		}
	}
	if shift == 0 {
		return Rat{
			num: num
		}
	}
	return new_rat(num, pow10(-shift))
}

fn pow10(n int) big.Integer {
	return big.integer_from_int(10).pow(u32(n))
}

// new_rat makes num/den in lowest terms with a positive denominator.
pub fn new_rat(num big.Integer, den big.Integer) Rat {
	mut n := num
	mut d := den
	if d.signum < 0 {
		n = n.neg()
		d = d.neg()
	}
	if n.signum == 0 {
		return Rat{
			num: big.zero_int
		}
	}
	g := n.abs().gcd(d)
	if g != big.one_int {
		n = n / g
		d = d / g
	}
	return Rat{
		num: n
		den: d
	}
}

// rat_of returns f exactly.
pub fn rat_of(f f64) ?Rat {
	if math.is_nan(f) || math.is_inf(f, 0) {
		return none
	}
	return parse_rat(format_float(f, `e`, 64))
}

// cmp compares a and b: -1, 0 or 1.
pub fn (a Rat) cmp(b Rat) int {
	left := a.num * b.den
	right := b.num * a.den
	if left == right {
		return 0
	}
	return if left < right { -1 } else { 1 }
}

// is_int reports whether a is a whole number.
pub fn (a Rat) is_int() bool {
	return a.den == big.one_int
}

// sign is -1, 0 or 1.
pub fn (a Rat) sign() int {
	return a.num.signum
}

// rat_string is a's numerator, then a slash and its denominator unless
// it is 1.
pub fn (a Rat) rat_string() string {
	if a.is_int() {
		return a.num.str()
	}
	return '${a.num.str()}/${a.den.str()}'
}

// int64 returns a's numerator when it fits in an i64.
pub fn (a Rat) int64() ?i64 {
	text := a.num.str()
	return atoi(text)
}

// uint64 returns a's numerator when it fits in a u64.
pub fn (a Rat) uint64() ?u64 {
	return parse_u64(a.num.str())
}

// parse_u64 reads base-10 digits as a u64, as Go's strconv.ParseUint
// does: no sign, no spaces.
pub fn parse_u64(s string) ?u64 {
	if s == '' {
		return none
	}
	mut n := u64(0)
	for c in s {
		if c < `0` || c > `9` {
			return none
		}
		d := u64(c - `0`)
		if n > (max_u64 - d) / 10 {
			return none
		}
		n = n * 10 + d
	}
	return n
}

// float_digits returns the shortest decimal digits that read back as f,
// and where the decimal point goes: f is 0.digits times 10 to the point.
fn float_digits(f f64, bits int) (bool, string, int) {
	text := if bits == 32 { strconv.ftoa_32(f32(f)) } else { strconv.ftoa_64(f) }
	mut s := text
	mut negative := false
	if s.starts_with('-') {
		negative = true
		s = s[1..]
	} else if s.starts_with('+') {
		s = s[1..]
	}
	mantissa, exp_text := cut(s, 'e')
	exp := int(atoi(exp_text) or { 0 })
	digits := mantissa.replace('.', '')
	trimmed := digits.trim_right('0')
	if trimmed == '' {
		return negative, '0', 1
	}
	// The mantissa has one digit before its point.
	return negative, trimmed, exp + 1
}

// format_float writes f as Go's strconv.FormatFloat does with the shortest
// precision: `f` for plain decimals, `e` for an exponent and `g` for
// whichever is shorter.
pub fn format_float(f f64, form u8, bits int) string {
	if math.is_nan(f) {
		return 'NaN'
	}
	if math.is_inf(f, 1) {
		return '+Inf'
	}
	if math.is_inf(f, -1) {
		return '-Inf'
	}
	negative, digits, point := float_digits(f, bits)
	zero := digits == '0'
	mut b := strings.new_builder(24)
	if negative {
		b.write_u8(`-`)
	}
	match form {
		`e` {
			write_exponent_form(mut b, digits, if zero { 1 } else { point })
		}
		`g` {
			// With the shortest digits Go's %g turns to an exponent
			// below 1e-4 and from 1e6 up.
			exp := if zero { 0 } else { point - 1 }
			if exp < -4 || exp >= 6 {
				write_exponent_form(mut b, digits, if zero { 1 } else { point })
			} else {
				write_fixed_form(mut b, digits, if zero { 1 } else { point })
			}
		}
		else {
			write_fixed_form(mut b, digits, if zero { 1 } else { point })
		}
	}
	return b.str()
}

fn write_fixed_form(mut b strings.Builder, digits string, point int) {
	if point <= 0 {
		b.write_string('0.')
		b.write_string('0'.repeat(-point))
		b.write_string(digits)
		return
	}
	if point >= digits.len {
		b.write_string(digits)
		b.write_string('0'.repeat(point - digits.len))
		return
	}
	b.write_string(digits[..point])
	b.write_u8(`.`)
	b.write_string(digits[point..])
}

fn write_exponent_form(mut b strings.Builder, digits string, point int) {
	b.write_u8(digits[0])
	if digits.len > 1 {
		b.write_u8(`.`)
		b.write_string(digits[1..])
	}
	exp := point - 1
	b.write_u8(`e`)
	if exp < 0 {
		b.write_u8(`-`)
	} else {
		b.write_u8(`+`)
	}
	abs := if exp < 0 { -exp } else { exp }
	if abs < 10 {
		b.write_u8(`0`)
	}
	b.write_string(abs.str())
}

// format_json_float writes f as Go's JSON encoder does.
pub fn format_json_float(f f64, bits int) string {
	abs := math.abs(f)
	mut form := `f`
	if abs != 0 {
		if (bits == 64 && (abs < 1e-6 || abs >= 1e21))
			|| (bits == 32 && (f32(abs) < f32(1e-6) || f32(abs) >= f32(1e21))) {
			form = `e`
		}
	}
	mut text := format_float(f, form, bits)
	if form == `e` {
		n := text.len
		if n >= 4 && text[n - 4] == `e` && text[n - 3] == `-` && text[n - 2] == `0` {
			text = text[..n - 2] + text[n - 1..]
		}
	}
	return text
}

// rat_from_int returns n as a Rat.
pub fn rat_from_int(n i64) Rat {
	return Rat{
		num: big.integer_from_i64(n)
	}
}

// rat_from_uint returns n as a Rat.
pub fn rat_from_uint(n u64) Rat {
	return Rat{
		num: big.integer_from_u64(n)
	}
}

// is_multiple_of reports whether a is a whole multiple of b, which must not
// be zero.
pub fn (a Rat) is_multiple_of(b Rat) bool {
	// a/b = (a.num * b.den) / (a.den * b.num)
	num := a.num * b.den
	den := a.den * b.num
	_, rem := num.div_mod(den)
	return rem.signum == 0
}

// fits_int64 reports whether a is a whole number that fits in an i64.
pub fn (a Rat) fits_int64() bool {
	return a.is_int() && a.int64() != none
}

// fits_uint64 reports whether a is a whole number from 0 that fits in a
// u64.
pub fn (a Rat) fits_uint64() bool {
	return a.is_int() && a.sign() >= 0 && a.uint64() != none
}
