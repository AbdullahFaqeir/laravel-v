// Module number formats numbers for people to read, after the Go port's
// number package: thousands separators, currency amounts, file sizes,
// percentages, abbreviations and ordinals.
//
//	number.format(1234567.891, 2)  // '1,234,567.89'
//	number.currency(1999.5, 'USD') // '$1,999.50'
//	number.currency(1999, 'JPY')   // '¥1,999'
//	number.file_size(1536)         // '1.5 KB'
//	number.abbreviate(1_250_000)   // '1.3M'
//	number.ordinal(22)             // '22nd'
//
// The output follows English conventions: commas between thousands and a
// period before the fraction.
module number

import math
import laravel.numeric

// format returns n with commas between thousands, rounded half away from
// zero to decimals places (0 when none is given): format(1234.5) is
// '1,235', and format(1234.5, 2) is '1,234.50'.
pub fn format[N](n N, decimals ...int) string {
	places := if decimals.len > 0 { decimals[0] } else { 0 }
	$if N is $float {
		rounded := round(f64(n), places)
		text := if places < 0 { numeric.format_float(rounded, `f`, 64) } else { fixed(rounded, places) }
		return grouped(text)
	} $else {
		sign, magnitude := sign_magnitude(n)
		return format_integer(sign, magnitude, places)
	}
}

fn format_integer(sign string, magnitude_in u64, places int) string {
	mut magnitude := magnitude_in
	mut tail := ''
	if places > 0 {
		tail = '.' + '0'.repeat(places)
	} else if places < 0 {
		for p := places; p < 0 && magnitude != 0; p++ {
			digit := magnitude % 10
			magnitude /= 10
			if p == -1 && digit >= 5 {
				magnitude++
			}
		}
		if magnitude == 0 {
			return '0'
		}
		tail = '0'.repeat(-places)
	}
	return sign + grouped(magnitude.str() + tail)
}

// sign_magnitude splits an integer into its sign and its size.
fn sign_magnitude[N](n N) (string, u64) {
	$if N is u8 || N is u16 || N is u32 || N is u64 || N is usize {
		return '', u64(n)
	} $else {
		v := i64(n)
		if v < 0 {
			// -(v + 1) + 1 reaches the size of the smallest i64.
			return '-', u64(-(v + 1)) + 1
		}
		return '', u64(v)
	}
}

// fixed writes f with places decimals, as Go's strconv.FormatFloat(f,
// 'f', places, 64): the exact binary value, correctly rounded.
fn fixed(f f64, places int) string {
	mut buf := []u8{len: 400}
	n := unsafe { C.snprintf(&char(&buf[0]), 400, c'%.*f', places, f) }
	return unsafe { tos_clone(&buf[0]) }[..n].clone()
}

fn grouped(text_in string) string {
	mut sign := ''
	mut text := text_in
	if text.starts_with('-') {
		sign = '-'
		text = text[1..]
	}
	whole := text.all_before('.')
	mut out := sign
	for i, digit in whole {
		if i > 0 && (whole.len - i) % 3 == 0 {
			out += ','
		}
		out += digit.ascii_str()
	}
	if text.contains('.') {
		out += '.' + text.all_after('.')
	}
	return out
}

// symbols are the signs currency writes before amounts. Other currencies
// write their code after the amount, as in '1,999.50 CHF'.
const symbols = {
	'USD': '$'
	'EUR': '€'
	'GBP': '£'
	'JPY': '¥'
	'CAD': 'CA$'
	'AUD': 'A$'
}

// zero_decimal are the currencies without a minor unit, such as JPY,
// whose amounts have no decimals.
const zero_decimal = ['BIF', 'CLP', 'DJF', 'GNF', 'ISK', 'JPY', 'KMF', 'KRW', 'PYG', 'RWF', 'UGX',
	'VND', 'VUV', 'XAF', 'XOF', 'XPF']

// currency writes amount as money in the ISO 4217 currency: the symbol of
// one it knows first ('$1,999.50' in USD), or else the code after
// ('1,999.50 CHF'). A currency without a minor unit, such as JPY, has no
// decimals. For an amount kept in cents, use cents.
pub fn currency[N](amount N, code string) string {
	upper := code.to_upper()
	return money(format(amount, decimals(upper)), upper)
}

fn money(text_in string, code string) string {
	mut sign := ''
	mut text := text_in
	if text.starts_with('-') {
		sign = '-'
		text = text[1..]
	}
	if symbol := symbols[code] {
		return sign + symbol + text
	}
	return sign + text + ' ' + code
}

// cents writes an amount kept in the currency's smallest unit, such as
// cents: cents(199950, 'USD') is '$1,999.50'. A currency without a minor
// unit, such as JPY, counts whole units: cents(1999, 'JPY') is '¥1,999'.
pub fn cents[N](amount N, code string) string {
	upper := code.to_upper()
	value := numeric.new(i64(amount), decimals(upper))
	return money(grouped(value.str()), upper)
}

fn decimals(code string) int {
	return if code in zero_decimal { 0 } else { 2 }
}

// file_size writes a byte count in the largest binary unit (B, KB, MB,
// GB, TB or PB) that keeps it at least 1, to one decimal place:
// file_size(1536) is '1.5 KB'.
pub fn file_size[N](bytes N) string {
	return scaled(f64(bytes), 1024, [' B', ' KB', ' MB', ' GB', ' TB', ' PB'])
}

// abbreviate writes a large number with a unit (K, M, B or T) and up to
// one decimal place: abbreviate(1_250_000) is '1.3M', and abbreviate(950)
// is '950'.
pub fn abbreviate[N](n N) string {
	return scaled(f64(n), 1000, ['', 'K', 'M', 'B', 'T'])
}

fn scaled(n_in f64, step f64, units []string) string {
	mut n := n_in
	mut unit := 0
	for math.abs(n) >= step && unit < units.len - 1 {
		n /= step
		unit++
	}
	return numeric.format_float(round(n, 1), `f`, 64) + units[unit]
}

// round rounds n to places decimal places, halves away from zero, so
// 1234.5 rounds to 1235. What rounds to zero is a positive 0.
fn round(n f64, places int) f64 {
	scale := math.pow(10, places)
	rounded := math.round(n * scale) / scale
	if rounded == 0 {
		return 0
	}
	return rounded
}

// percentage writes n as a percentage, rounded to decimals places (0 when
// none is given): percentage(87.25) is '87%', and percentage(87.25, 1)
// is '87.3%'.
pub fn percentage[N](n N, decimals ...int) string {
	return format(n, ...decimals) + '%'
}

// ordinal writes a whole number with its English ordinal suffix, such as
// '1st', '2nd', '3rd', '4th', '11th' and '22nd'.
pub fn ordinal[N](n N) string {
	sign, magnitude := sign_magnitude(n)
	mut suffix := 'th'
	mod100 := magnitude % 100
	if mod100 < 11 || mod100 > 13 {
		match magnitude % 10 {
			1 { suffix = 'st' }
			2 { suffix = 'nd' }
			3 { suffix = 'rd' }
			else {}
		}
	}
	return sign + magnitude.str() + suffix
}
