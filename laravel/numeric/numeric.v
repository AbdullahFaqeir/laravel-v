// Module numeric provides Decimal, an exact decimal number for prices,
// balances and other amounts where float rounding won't do.
//
//	price := numeric.parse('19.99')!
//	total := price.mul(numeric.from_int(3)) // 59.97
//
// A Decimal encodes to JSON as a string, so clients keep every digit.
module numeric

import math.big

// Exponents and scales past 1000, and more than 1000 significant digits,
// are refused, so input such as 1e999999999 can't allocate huge numbers.
const max_exponent = 1000
const max_digits = 1000

// Decimal is an exact decimal number with a fixed scale: the number of
// digits after its point, so 19.990 has a scale of 3. The zero value is 0.
//
// A Decimal never changes; arithmetic returns a new one. Compare with cmp
// or equal rather than ==, as 1.5 and 1.50 are equal with other scales.
pub struct Decimal {
	// unscaled is the number times 10 to the scale.
	unscaled big.Integer = big.zero_int
	scale    int
}

fn pow10(n int) big.Integer {
	return big.integer_from_int(10).pow(u32(n))
}

// parse reads a decimal such as 19.99, -0.5 or 1.5e3, keeping trailing
// zeros, so 19.90 has a scale of 2.
pub fn parse(s string) !Decimal {
	mut text := s
	mut exponent := 0
	i := index_any(text, 'eE')
	if i >= 0 {
		e := atoi(text[i + 1..]) or { return syntax_error(s) }
		if e > max_exponent || e < -max_exponent {
			return syntax_error(s)
		}
		text, exponent = text[..i], int(e)
	}
	mut sign := ''
	if text != '' && (text[0] == `-` || text[0] == `+`) {
		sign, text = text[..1], text[1..]
	}
	mut whole, fraction := cut(text, '.')
	if whole.len + fraction.len == 0 || !all_digits(whole) || !all_digits(fraction) {
		return syntax_error(s)
	}
	whole = whole.trim_left('0')
	mut scale := fraction.len - exponent
	if scale > max_exponent || scale < -max_exponent {
		return syntax_error(s)
	}
	frac_trim := fraction.trim_right('0')
	if whole == '' && frac_trim == '' {
		if scale < 0 {
			scale = 0
		}
		return Decimal{
			scale: scale
		}
	}
	mut sig_len := 0
	mut shift := 0
	if frac_trim == '' {
		whole_sig := whole.trim_right('0')
		sig_len = whole_sig.len
		shift = exponent + (whole.len - whole_sig.len)
	} else if whole == '' {
		sig_len = frac_trim.trim_left('0').len
		shift = exponent - frac_trim.len
	} else {
		sig_len = whole.len + frac_trim.len
		shift = exponent - frac_trim.len
	}
	if sig_len > max_digits || shift > max_exponent || shift < -max_exponent {
		return syntax_error(s)
	}
	mut unscaled := big.integer_from_string(whole + fraction) or { return syntax_error(s) }
	if sign == '-' {
		unscaled = unscaled.neg()
	}
	if scale < 0 {
		unscaled = unscaled * pow10(-scale)
		scale = 0
	}
	return Decimal{
		unscaled: unscaled
		scale:    scale
	}
}

fn syntax_error(s string) IError {
	return error("numeric: ${quote(s)} isn't a decimal number, such as 19.99")
}

fn quote(s string) string {
	return '"' + s.replace('\\', '\\\\').replace('"', '\\"') + '"'
}

// must_parse reads s like parse and panics when it isn't a decimal, for
// values written in source code.
pub fn must_parse(s string) Decimal {
	return parse(s) or { panic(err) }
}

// from_int returns n with a scale of 0.
pub fn from_int(n i64) Decimal {
	return Decimal{
		unscaled: big.integer_from_i64(n)
	}
}

// new returns unscaled divided by 10 to the scale, so new(1999, 2) is
// 19.99, handy for amounts kept in cents. A negative scale counts as 0.
pub fn new(unscaled i64, scale int) Decimal {
	return Decimal{
		unscaled: big.integer_from_i64(unscaled)
		scale:    if scale < 0 { 0 } else { scale }
	}
}

// rescaled returns d's unscaled value at a scale no smaller than its own.
fn (d Decimal) rescaled(scale int) big.Integer {
	if scale == d.scale {
		return d.unscaled
	}
	return d.unscaled * pow10(scale - d.scale)
}

// scale returns the number of digits after d's point.
pub fn (d Decimal) scale() int {
	return d.scale
}

// add returns d + other exactly, at the larger of their scales.
pub fn (d Decimal) add(other Decimal) Decimal {
	scale := if d.scale > other.scale { d.scale } else { other.scale }
	return Decimal{
		unscaled: d.rescaled(scale) + other.rescaled(scale)
		scale:    scale
	}
}

// sub returns d - other exactly, at the larger of their scales.
pub fn (d Decimal) sub(other Decimal) Decimal {
	scale := if d.scale > other.scale { d.scale } else { other.scale }
	return Decimal{
		unscaled: d.rescaled(scale) - other.rescaled(scale)
		scale:    scale
	}
}

// mul returns d * other exactly, with the sum of their scales.
pub fn (d Decimal) mul(other Decimal) Decimal {
	return Decimal{
		unscaled: d.unscaled * other.unscaled
		scale:    d.scale + other.scale
	}
}

// div returns d / other rounded half away from zero to places digits after
// the point. It panics when other is zero, so check a divisor that comes
// from input first.
pub fn (d Decimal) div(other Decimal, places_in int) Decimal {
	if other.is_zero() {
		panic('numeric: division by zero')
	}
	places := if places_in < 0 { 0 } else { places_in }
	mut numerator := d.unscaled
	mut denominator := other.unscaled
	shift := places - d.scale + other.scale
	if shift >= 0 {
		numerator = numerator * pow10(shift)
	} else {
		denominator = denominator * pow10(-shift)
	}
	return Decimal{
		unscaled: div_round(numerator, denominator)
		scale:    places
	}
}

// div_round returns n / d rounded half away from zero.
fn div_round(n big.Integer, d big.Integer) big.Integer {
	quotient, remainder := n.div_mod(d)
	// div_mod floors toward negative infinity; truncate toward zero as
	// Go's QuoRem does.
	mut q := quotient
	mut r := remainder
	if r.signum != 0 && (r.signum != n.signum) {
		if d.signum > 0 {
			q = q + big.one_int
			r = r - d
		} else {
			q = q - big.one_int
			r = r + d
		}
	}
	twice := r.abs().left_shift(1)
	if twice.abs_cmp(d) >= 0 {
		if n.signum * d.signum >= 0 {
			q = q + big.one_int
		} else {
			q = q - big.one_int
		}
	}
	return q
}

// round returns d rounded half away from zero to places digits after the
// point, padding with zeros when d has fewer: round(2) turns 1.005 into
// 1.01 and 1.5 into 1.50.
pub fn (d Decimal) round(places_in int) Decimal {
	places := if places_in < 0 { 0 } else { places_in }
	if places >= d.scale {
		return Decimal{
			unscaled: d.rescaled(places)
			scale:    places
		}
	}
	return Decimal{
		unscaled: div_round(d.unscaled, pow10(d.scale - places))
		scale:    places
	}
}

// neg returns -d at the same scale.
pub fn (d Decimal) neg() Decimal {
	return Decimal{
		unscaled: d.unscaled.neg()
		scale:    d.scale
	}
}

// abs returns |d| at the same scale.
pub fn (d Decimal) abs() Decimal {
	return Decimal{
		unscaled: d.unscaled.abs()
		scale:    d.scale
	}
}

// sign returns -1, 0 or 1.
pub fn (d Decimal) sign() int {
	return d.unscaled.signum
}

// is_zero reports whether d is zero, whatever its scale.
pub fn (d Decimal) is_zero() bool {
	return d.sign() == 0
}

// cmp compares d and other by value, ignoring scale: -1, 0 or 1. 1.5 and
// 1.50 are equal.
pub fn (d Decimal) cmp(other Decimal) int {
	scale := if d.scale > other.scale { d.scale } else { other.scale }
	a := d.rescaled(scale)
	b := other.rescaled(scale)
	if a == b {
		return 0
	}
	return if a < b { -1 } else { 1 }
}

// equal reports whether d and other are the same number, whatever their
// scales.
pub fn (d Decimal) equal(other Decimal) bool {
	return d.cmp(other) == 0
}

// unscaled returns d times 10 to its scale.
pub fn (d Decimal) unscaled() big.Integer {
	return d.unscaled
}

// f64 returns the float nearest to d.
pub fn (d Decimal) f64() f64 {
	return d.str().f64()
}

// str writes d with all of its digits after the point, such as 19.90, and
// no exponent.
pub fn (d Decimal) str() string {
	mut digits := d.unscaled.abs().str()
	sign := if d.sign() < 0 { '-' } else { '' }
	if d.scale == 0 {
		return sign + digits
	}
	pad := d.scale + 1 - digits.len
	if pad > 0 {
		digits = '0'.repeat(pad) + digits
	}
	point := digits.len - d.scale
	return sign + digits[..point] + '.' + digits[point..]
}

// to_json writes d as a JSON string, such as "19.99", so clients that read
// JSON numbers as floats keep every digit.
pub fn (d Decimal) to_json() string {
	return '"' + d.str() + '"'
}

// from_json_string reads a decimal sent as a JSON string, such as "19.99".
pub fn (mut d Decimal) from_json_string(raw string) ! {
	d = parse(raw)!
}

// from_json_number reads a decimal sent as a JSON number, every digit of
// it.
pub fn (mut d Decimal) from_json_number(raw string) ! {
	d = parse(raw)!
}

fn index_any(s string, chars string) int {
	for i, c in s {
		if chars.contains_u8(c) {
			return i
		}
	}
	return -1
}

fn cut(s string, sep string) (string, string) {
	i := s.index(sep) or { return s, '' }
	return s[..i], s[i + sep.len..]
}

fn all_digits(s string) bool {
	for c in s {
		if c < `0` || c > `9` {
			return false
		}
	}
	return true
}

// atoi reads a base-10 integer with an optional sign, as Go's strconv.Atoi
// does.
fn atoi(s string) ?i64 {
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
		digit := u64(c - `0`)
		if n > (u64(9223372036854775808) - digit) / 10 {
			return none
		}
		n = n * 10 + digit
		i++
	}
	if negative {
		return i64(-n)
	}
	if n > u64(9223372036854775807) {
		return none
	}
	return i64(n)
}
