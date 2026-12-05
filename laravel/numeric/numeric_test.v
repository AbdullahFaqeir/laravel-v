module numeric

import json2

fn test_parse_keeps_digits_as_written() {
	cases := {
		'19.90':   '19.90'
		'-0.05':   '-0.05'
		'+7':      '7'
		'.5':      '0.5'
		'5.':      '5'
		'1.5e3':   '1500'
		'1.5E-3':  '0.0015'
		'-12e-1':  '-1.2'
		'0000.10': '0.10'
	}
	for input, want in cases {
		d := parse(input) or { panic('${input}: ${err}') }
		assert d.str() == want, input
	}
	for input in ['', '.', '-', '1.2.3', '1,5', ' 1', '1e', '1e1001', '0x10', 'NaN', '1_000'] {
		if d := parse(input) {
			assert false, '${input} parsed as ${d}'
		}
	}
}

fn test_parse_bounds_huge_mantissa_and_scale() {
	for valid in ['1e1000', '1e-1000', '9'.repeat(1000), '0.' + '5'.repeat(1000)] {
		d := parse(valid) or { panic('${valid[..10]}: ${err}') }
		round_trip := parse(d.str()) or { panic(err) }
		assert round_trip.equal(d)
	}
	for bad in ['0.' + '5'.repeat(1_500_000), '0.' + '0'.repeat(1_500_000), '1' + '0'.repeat(1_500_000),
		'5'.repeat(1001), '0.' + '5'.repeat(1001), '1.5e-1000', '1' + '0'.repeat(999) + 'e1000'] {
		if _ := parse(bad) {
			assert false, '${bad[..10]} parsed'
		}
	}
}

fn test_arithmetic_is_exact() {
	d := must_parse
	cases := [
		[d('19.99').add(d('0.01')).str(), '20.00'],
		[d('0.1').add(d('0.2')).str(), '0.3'],
		[d('1.5').sub(d('2.75')).str(), '-1.25'],
		[d('19.99').mul(from_int(3)).str(), '59.97'],
		[d('-0.5').mul(d('0.25')).str(), '-0.125'],
		[from_int(2).div(from_int(3), 2).str(), '0.67'],
		[from_int(1).div(from_int(3), 2).str(), '0.33'],
		[from_int(-2).div(from_int(3), 2).str(), '-0.67'],
		[d('10.5').div(d('0.25'), 2).str(), '42.00'],
		[d('1').div(d('0.0003'), 0).str(), '3333'],
		[d('0.125').div(from_int(1), 2).str(), '0.13'],
		[d('1.005').round(2).str(), '1.01'],
		[d('-1.005').round(2).str(), '-1.01'],
		[d('1.004').round(2).str(), '1.00'],
		[d('1.5').round(2).str(), '1.50'],
		[d('2.5').round(0).str(), '3'],
		[new(1999, 2).str(), '19.99'],
		[new(-5, 2).str(), '-0.05'],
		[d('3.10').neg().str(), '-3.10'],
		[d('-3.10').abs().str(), '3.10'],
		[Decimal{}.str(), '0'],
		[Decimal{}.add(d('1.20')).str(), '1.20'],
		// Truncation toward zero before rounding, for negative divisors.
		[from_int(7).div(from_int(-2), 0).str(), '-4'],
		[from_int(-7).div(from_int(-2), 0).str(), '4'],
		[from_int(-7).div(from_int(2), 1).str(), '-3.5'],
		[from_int(-5).div(from_int(3), 0).str(), '-2'],
	]
	for c in cases {
		assert c[0] == c[1]
	}
}

fn test_comparison_ignores_scale() {
	d := must_parse
	assert d('1.5').equal(d('1.50')) && d('1.5').cmp(d('1.50')) == 0
	assert d('-2').cmp(d('1.99')) == -1 && d('10').cmp(d('9.999')) == 1
	assert Decimal{}.equal(d('0.00')) && d('0.00').is_zero() && d('-0.01').sign() == -1
	assert d('19.99').f64() == 19.99
}

struct Order {
	total numeric.Decimal
	tip   ?numeric.Decimal
}

fn test_json_is_a_string_and_reads_numbers_too() {
	assert json2.encode(Order{
		total: must_parse('149.90')
	}) == '{"total":"149.90"}'
	got := json2.decode[Order]('{"total": 12345678901234567890.123456789, "tip": "2.50"}')!
	assert got.total.str() == '12345678901234567890.123456789'
	tip := got.tip or { panic('no tip') }
	assert tip.str() == '2.50'
	if _ := json2.decode[Order]('{"total": "12abc"}') {
		assert false, 'a total of 12abc decoded'
	}
	if _ := json2.decode[Order]('{"total": true}') {
		assert false, 'a total of true decoded'
	}
}
