module validation

import math

// The expected values come from Go: its strings and strconv packages, and
// the unicode package of Go 1.27 (Unicode 17), which the Go port uses.

fn test_case_mapping_matches_go() {
	cases := [
		['İSTANBUL ǅ', 'istanbul ǆ', 'İSTANBUL Ǆ', '10'],
		['ß ǆ ǈ', 'ß ǆ ǉ', 'ß Ǆ Ǉ', '5'],
		['ΣΑΣ σας', 'σασ σας', 'ΣΑΣ ΣΑΣ', '7'],
		['\xff\xfeabc', '��abc', '��ABC', '5'],
		['Ⅻ ⓐ', 'ⅻ ⓐ', 'Ⅻ Ⓐ', '3'],
		['ﬀ ŉ', 'ﬀ ŉ', 'ﬀ ŉ', '3'],
		['Hello World', 'hello world', 'HELLO WORLD', '11'],
		['ǰ', 'ǰ', 'ǰ', '1'],
		['ⴀ Ⴀ', 'ⴀ ⴀ', 'Ⴀ Ⴀ', '3'],
		['ꙁ Ꙁ', 'ꙁ ꙁ', 'Ꙁ Ꙁ', '3'],
		['𐐀 𐐨', '𐐨 𐐨', '𐐀 𐐀', '3'],
		['ᲀ', 'ᲀ', 'В', '1'],
	]
	for c in cases {
		assert go_to_lower(c[0]) == c[1], c[0]
		assert go_to_upper(c[0]) == c[2], c[0]
		assert rune_count(c[0]).str() == c[3], c[0]
	}
	assert trim_space('   x 　\u0085') == 'x'
}

fn test_float_formats_match_go() {
	cases := {
		'1':                   [1.0]
		'0.1':                 [0.1]
		'0.30000000000000004': [0.30000000000000004]
		'123.456':             [123.456]
		'100':                 [100.0]
		'2.5':                 [2.5]
	}
	for want, fs in cases {
		assert format_float(fs[0], `f`, 64) == want
	}
	assert format_float(1e21, `f`, 64) == '1000000000000000000000'
	assert format_float(1e21, `g`, 64) == '1e+21'
	assert format_float(1e20, `g`, 64) == '1e+20'
	assert format_float(1e-7, `f`, 64) == '0.0000001'
	assert format_float(1e-7, `g`, 64) == '1e-07'
	assert format_float(5e-324, `g`, 64) == '5e-324'
	assert format_float(math.max_f64, `e`, 64) == '1.7976931348623157e+308'
	assert format_float(-0.0, `f`, 64) == '-0'
	assert format_float(-0.0, `e`, 64) == '-0e+00'
	assert format_float(123456789, `g`, 64) == '1.23456789e+08'
	assert format_float(1e6, `g`, 64) == '1e+06'
	assert format_float(999999, `g`, 64) == '999999'
	assert format_float(999999, `e`, 64) == '9.99999e+05'
	assert format_float(0.0001, `g`, 64) == '0.0001'
	assert format_float(0.00001, `g`, 64) == '1e-05'
	assert format_float(0.1, `f`, 32) == '0.1'
	assert format_float(16777216, `g`, 32) == '1.6777216e+07'
	assert format_float(f64(math.max_f32), `f`, 32) == '340282350000000000000000000000000000000'
	assert format_float(f64(f32(1e-45)), `f`, 32) == '0.000000000000000000000000000000000000000000001'
}

fn test_rats_are_exact() {
	a := parse_rat('0.1') or { panic('') }
	b := parse_rat('1e-1') or { panic('') }
	assert a.cmp(b) == 0
	assert a.rat_string() == '1/10'
	assert (parse_rat('-2.50') or { panic('') }).rat_string() == '-5/2'
	assert (parse_rat('1.5e3') or { panic('') }).rat_string() == '1500'
	assert parse_rat('1e1001') == none
	assert parse_rat('abc') == none
	assert (parse_rat('9007199254740993') or { panic('') }).is_int()
	assert parse_float('1_000') == none
	assert parse_float('0x10') == none
	assert parse_float('NaN') == none
	assert parse_float(' 42.5 ') or { 0 } == 42.5
	assert parse_float('1e400') == none
	assert parse_float('.5') or { 0 } == 0.5
	assert parse_float('5.') or { 0 } == 5
}
