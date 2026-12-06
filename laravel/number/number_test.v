module number

// The Go port's number_test.go.

fn test_numbers() {
	cases := [
		['Format separates thousands', format(1234567), '1,234,567'],
		['Format rounds halves away from zero', format(1234.5), '1,235'],
		['Format keeps decimals', format(-1234.5, 2), '-1,234.50'],
		['Format below a thousand', format(i64(999)), '999'],
		['Format keeps every signed digit', format(i64(-9007199254740993), 2),
			'-9,007,199,254,740,993.00'],
		['Format keeps every unsigned digit', format(u64(18446744073709551615)),
			'18,446,744,073,709,551,615'],
		['Format rounds to tens beyond uint64', format(u64(18446744073709551615), -1),
			'18,446,744,073,709,551,620'],
		['Format drops the sign of what rounds to zero', format(-0.004, 2), '0.00'],
		['Percentage drops the sign of what rounds to zero', percentage(-0.2), '0%'],
		['Abbreviate drops the sign of what rounds to zero', abbreviate(-0.04), '0'],
		['Currency drops the sign of what rounds to zero', currency(-0.004, 'USD'), '$0.00'],
		['Currency with a sign', currency(1999.5, 'USD'), '$1,999.50'],
		['Currency below zero', currency(-5, 'usd'), '-$5.00'],
		['Currency without a sign', currency(1999.5, 'CHF'), '1,999.50 CHF'],
		['Currency without a minor unit', currency(1999.5, 'JPY'), '¥2,000'],
		['Currency without a minor unit or a sign', currency(-1500000, 'krw'), '-1,500,000 KRW'],
		['Cents', cents(i64(199950), 'EUR'), '€1,999.50'],
		['Cents keeps every minor unit', cents(i64(-9223372036854775807 - 1), 'USD'),
			'-$92,233,720,368,547,758.08'],
		['Ordinal keeps unsigned digits', ordinal(u64(18446744073709551601)), '18446744073709551601st'],
		['Ordinal keeps the sign', ordinal(-22), '-22nd'],
		['Cents without a minor unit', cents(i64(1999), 'jpy'), '¥1,999'],
		['FileSize in bytes', file_size(512), '512 B'],
		['FileSize in kilobytes', file_size(1536), '1.5 KB'],
		['FileSize in gigabytes', file_size(i64(5) << 30), '5 GB'],
		['Abbreviate below a thousand', abbreviate(950), '950'],
		['Abbreviate millions', abbreviate(1_250_000), '1.3M'],
		['Percentage', percentage(87.25), '87%'],
		['Percentage with decimals', percentage(87.25, 1), '87.3%'],
	]
	for c in cases {
		assert c[1] == c[2], '${c[0]}: got ${c[1]}, want ${c[2]}'
	}
}

fn test_ordinals() {
	for n, want in {
		1:   '1st'
		2:   '2nd'
		3:   '3rd'
		4:   '4th'
		11:  '11th'
		12:  '12th'
		13:  '13th'
		22:  '22nd'
		101: '101st'
		111: '111th'
	} {
		assert ordinal(n) == want
	}
}
