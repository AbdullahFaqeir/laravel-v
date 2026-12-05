module numeric

import math
import strconv
import strings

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
	mantissa := s.all_before('e')
	exp := if s.contains('e') { s.all_after('e').int() } else { 0 }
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

