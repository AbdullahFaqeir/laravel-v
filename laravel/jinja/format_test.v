module jinja

import math
import math.big

// Ported from MiniJinja's tests/test_format_filter.rs.

fn fmt_env() &Environment {
	return new_environment()
}

fn format_val(env &Environment, val Value, spec string) string {
	mut m := new_value_map()
	m.insert(from_str('val'), val)
	expr := env.compile_expression("'%${spec}' | format(val)") or { panic(err) }
	return (expr.eval(from_map(m)) or { panic(err) }).display()
}

fn eval_fmt_expr(env &Environment, e string) string {
	expr := env.compile_expression(e) or { panic(err) }
	return (expr.eval(from_map(new_value_map())) or { panic(err) }).display()
}

fn eval_fmt_err_expr(e string) string {
	env := new_environment()
	expr := env.compile_expression(e) or { panic(err) }
	if v := expr.eval(from_map(new_value_map())) {
		panic('expected an error, got ${v.display()}')
	} else {
		return err.msg()
	}
}

fn test_format_integer_in_decimal() {
	env := fmt_env()
	assert eval_fmt_expr(env, '\'%10d\' | format(1234)') == '      1234'
	assert eval_fmt_expr(env, '\'%010d\' | format(1234)') == '0000001234'
	assert eval_fmt_expr(env, '\'horses: %03d\' | format(123)') == 'horses: 123'
	assert eval_fmt_expr(env, '\'%02d rabbits\' | format(123)') == '123 rabbits'
	assert eval_fmt_expr(env, '\'%4.5d\' | format(123)') == ' 123'
	assert format_val(env, from_i64(123), '+d') == '+123'
	assert format_val(env, from_i64(123), '+05d') == '+0123'
	assert format_val(env, from_i64(-123), '04d') == '-123'
	assert format_val(env, from_i64(-123), '05d') == '-0123'
	assert format_val(env, from_i64(-123), '+05d') == '-0123'
	assert format_val(env, from_i64(123), ' d') == ' 123'
	assert format_val(env, from_i64(-123), ' d') == '-123'
	assert format_val(env, from_i64(123), ' +d') == '+123'
	assert format_val(env, from_i64(-123), ' +d') == '-123'
	assert format_val(env, from_i64(123), '-5d') == '123  '
	assert format_val(env, from_i64(123), '-05d') == '123  '
	assert format_val(env, from_i64(123), '0d') == '123'
	assert format_val(env, from_i64(123), '-0d') == '123'
	assert format_val(env, from_i64(max_i64), '+d') == '+9223372036854775807'
	assert format_val(env, from_i64(min_i64), '+d') == '-9223372036854775808'
	assert format_val(env, from_i128(big.integer_from_string('-9223372036854775809') or { panic(err) }), '+d') == '-9223372036854775809'
	assert format_val(env, from_u64(max_u64), '+d') == '+18446744073709551615'
	assert format_val(env, from_u128(big.integer_from_string('18446744073709551616') or { panic(err) }), '+d') == '+18446744073709551616'
	assert eval_fmt_expr(env, '\'horses: %i\' | format(123)') == 'horses: 123'
	assert eval_fmt_expr(env, '\'%ld, %0hi, %Ld\' | format(1,2,3)') == '1, 2, 3'
}

fn test_format_integer_as_string() {
	env := fmt_env()
	assert format_val(env, from_i64(123), 's') == '123'
	assert format_val(env, from_i64(-123), 's') == '-123'
	assert format_val(env, from_i64(123), '+s') == '123'
	assert format_val(env, from_i64(-123), '+s') == '-123'
}

fn test_format_integer_in_octal() {
	env := fmt_env()
	assert format_val(env, from_i64(57), 'o') == '71'
	assert format_val(env, from_i64(57), '#o') == '0o71'
	assert format_val(env, from_i64(57), '#06o') == '0o0071'
	assert format_val(env, from_i64(57), '#6o') == '  0o71'
	assert format_val(env, from_i64(511), '+#o') == '+0o777'
	assert format_val(env, from_i64(-57), '+#o') == '-0o71'
	assert format_val(env, from_i64(7), '-3o') == '7  '
	assert format_val(env, from_i64(7), '-#5o') == '0o7  '
}

fn test_format_integer_in_hex() {
	env := fmt_env()
	assert format_val(env, from_i64(255), 'x') == 'ff'
	assert format_val(env, from_i64(255), '#X') == '0XFF'
	assert format_val(env, from_i64(127), '#x') == '0x7f'
	assert format_val(env, from_i64(127), '+#x') == '+0x7f'
	assert format_val(env, from_i64(-127), '#x') == '-0x7f'
	assert format_val(env, from_i64(-127), '05x') == '-007f'
	assert format_val(env, from_i64(max_i32), '05x') == '7fffffff'
	assert format_val(env, from_i64(max_i32 - 1), '-#12x') == '0x7ffffffe  '
	assert format_val(env, from_i128(big.integer_from_string('170141183460469231731687303715884105727') or { panic(err) }), '#x') == '0x7fffffffffffffffffffffffffffffff'
	assert format_val(env, from_u128(big.zero_int), '#x') == '0x0'
}

fn test_format_integer_as_float() {
	env := fmt_env()
	assert format_val(env, from_i64(42), 'f') == '42.000000'
	assert format_val(env, from_i64(42), 'F') == '42.000000'
	assert format_val(env, from_i64(42), 'e') == '4.200000e+01'
	assert format_val(env, from_i64(42), 'E') == '4.200000E+01'
	assert format_val(env, from_i64(42), '.3f') == '42.000'
	assert format_val(env, from_i64(42), '.2e') == '4.20e+01'
	assert format_val(env, from_i64(420), '.2e') == '4.20e+02'
	assert format_val(env, from_u64(max_u64), '.2e') == '1.84e+19'
	assert format_val(env, from_i64(-42), '.2f') == '-42.00'
	assert format_val(env, from_i64(42), '.0f') == '42'
	assert format_val(env, from_i64(42), '#.0f') == '42.'
	assert format_val(env, from_i64(42), '.0e') == '4e+01'
	assert format_val(env, from_i64(42), '#.0e') == '4.e+01'
	assert format_val(env, from_i64(42), '.0E') == '4E+01'
	assert format_val(env, from_i64(42), '#.0E') == '4.E+01'
}

fn test_format_float() {
	env := fmt_env()
	assert format_val(env, from_f64(math.pi), 'f') == '3.141593'
	assert format_val(env, from_f64(math.pi), '.2f') == '3.14'
	assert format_val(env, from_f64(math.pi), 'e') == '3.141593e+00'
	assert format_val(env, from_f64(math.pi), '.2E') == '3.14E+00'
	assert format_val(env, from_f64(math.pi), '010.4f') == '00003.1416'
	assert format_val(env, from_f64(math.pi), '012.4e') == '003.1416e+00'
	assert format_val(env, from_f64(math.pi), '6.2f') == '  3.14'
	assert format_val(env, from_f64(math.pi), '-6.2f') == '3.14  '
	assert format_val(env, from_f64(1.0 / 5.0), 'f') == '0.200000'
	assert format_val(env, from_f64(1.0 / 3.0), '.3f') == '0.333'
	assert format_val(env, from_f64(math.pi), '.0f') == '3'
	assert format_val(env, from_f64(math.pi), '#.0f') == '3.'
	assert format_val(env, from_f64(math.pi), '.0e') == '3e+00'
	assert format_val(env, from_f64(math.pi), '#.0e') == '3.e+00'
	assert format_val(env, from_f64(math.inf(1)), 'f') == 'inf'
	assert format_val(env, from_f64(math.inf(1)), '+f') == '+inf'
	assert format_val(env, from_f64(math.inf(1)), 'e') == 'inf'
	assert format_val(env, from_f64(math.inf(1)), '06e') == '000inf'
	assert format_val(env, from_f64(math.inf(-1)), '+f') == '-inf'
	assert format_val(env, from_f64(math.inf(-1)), 'f') == '-inf'
	assert format_val(env, from_f64(math.inf(-1)), '06f') == '-00inf'
	assert format_val(env, from_f64(0.0), 'f') == '0.000000'
	assert format_val(env, from_f64(0.0), '+f') == '+0.000000'
	assert format_val(env, from_f64(-0.0), '+f') == '-0.000000'
	assert format_val(env, from_f64(-0.0), '+05.1f') == '-00.0'
	assert format_val(env, from_f64(math.nan()), 'f') == 'nan'
	assert format_val(env, from_f64(math.nan()), 'F') == 'NAN'
	assert format_val(env, from_f64(math.nan()), 'e') == 'nan'
	assert format_val(env, from_f64(math.nan()), 'E') == 'NAN'
	assert format_val(env, from_f64(-math.max_f64), '.4e') == '-1.7977e+308'
	assert format_val(env, from_f64(2.2250738585072014e-308), '.4e') == '2.2251e-308'
	assert format_val(env, from_f64(math.max_f64), '.2e') == '1.80e+308'
	assert format_val(env, from_f64(f64(-math.max_f32)), '.5E') == '-3.40282E+38'
	assert format_val(env, from_f64(f64(f32(1.17549435e-38))), '.4E') == '1.1755E-38'
	assert format_val(env, from_f64(f64(math.max_f32)), '.2E') == '3.40E+38'
}

fn test_format_general() {
	env := fmt_env()
	assert format_val(env, from_f64(123.456), 'g') == '123.456'
	assert format_val(env, from_f64(123.000), 'g') == '123'
	assert format_val(env, from_f64(120.0), 'g') == '120'
	assert format_val(env, from_f64(1234.012), 'g') == '1234.01'
	assert format_val(env, from_f64(12345.1234), 'g') == '12345.1'
	assert format_val(env, from_f64(123456.1234), 'g') == '123456'
	assert format_val(env, from_f64(1234564.1234), 'g') == '1.23456e+06'
	assert format_val(env, from_f64(12345678.1234), 'g') == '1.23457e+07'
	assert format_val(env, from_f64(12345000.00), 'g') == '1.2345e+07'
	assert format_val(env, from_f64(12345000.00), 'G') == '1.2345E+07'
	assert format_val(env, from_f64(0.123456), 'g') == '0.123456'
	assert format_val(env, from_f64(0.0123456), 'g') == '0.0123456'
	assert format_val(env, from_f64(0.00123456), 'g') == '0.00123456'
	assert format_val(env, from_f64(0.000123456), 'g') == '0.000123456'
	assert format_val(env, from_f64(0.000123), 'g') == '0.000123'
	assert format_val(env, from_f64(0.0000123456), 'g') == '1.23456e-05'
	assert format_val(env, from_f64(0.0000123), 'g') == '1.23e-05'
	assert format_val(env, from_f64(0.0000123456789), 'g') == '1.23457e-05'
	assert format_val(env, from_f64(0.0000000456789), 'g') == '4.56789e-08'
	assert format_val(env, from_f64(0.0000000456780), 'g') == '4.5678e-08'
	assert format_val(env, from_f64(0.00000004), 'g') == '4e-08'
	assert format_val(env, from_f64(0.00000004), '#g') == '4.00000e-08'
	assert format_val(env, from_f64(123.456), '.2g') == '1.2e+02'
	assert format_val(env, from_f64(123.456), '.2g') == '1.2e+02'
	assert format_val(env, from_i64(1000), '.4g') == '1000'
	assert format_val(env, from_i64(1000), '.3g') == '1e+03'
	assert format_val(env, from_f64(1000.00), '.4g') == '1000'
	assert format_val(env, from_f64(1000.10), '.5g') == '1000.1'
	assert format_val(env, from_f64(1000.10), '.6g') == '1000.1'
	assert format_val(env, from_f64(123456789.1234), '.6g') == '1.23457e+08'
	assert format_val(env, from_f64(123456789.1234), '.10g') == '123456789.1'
	assert format_val(env, from_f64(0.123456), '.2g') == '0.12'
	assert format_val(env, from_f64(0.00012345), '.4g') == '0.0001234'
	assert format_val(env, from_f64(0.000012345), '.4g') == '1.234e-05'
	assert format_val(env, from_f64(123.456), '.0g') == '1e+02'
	assert format_val(env, from_f64(0.456), '.0g') == '0.5'
	assert format_val(env, from_f64(-123.456), 'g') == '-123.456'
	assert format_val(env, from_f64(-123.456), '.2g') == '-1.2e+02'
	assert format_val(env, from_i64(-1000), '.4g') == '-1000'
	assert format_val(env, from_f64(-100.100), '.4g') == '-100.1'
	assert format_val(env, from_f64(-123456789.1234), '15g') == '   -1.23457e+08'
	assert format_val(env, from_f64(-123456789.1234), '015g') == '-0001.23457e+08'
	assert format_val(env, from_f64(-0.123456), 'g') == '-0.123456'
	assert format_val(env, from_f64(-0.0000123456), 'g') == '-1.23456e-05'
	assert format_val(env, from_f64(-0.0000123456), '09.2g') == '-01.2e-05'
	assert format_val(env, from_f64(0.0), 'g') == '0'
	assert format_val(env, from_f64(-0.0), 'g') == '-0'
	assert format_val(env, from_f64(math.nan()), 'g') == 'nan'
	assert format_val(env, from_f64(math.nan()), 'G') == 'NAN'
	assert format_val(env, from_f64(math.inf(1)), 'g') == 'inf'
	assert format_val(env, from_f64(math.inf(1)), 'G') == 'INF'
	assert format_val(env, from_f64(math.inf(-1)), 'g') == '-inf'
	assert format_val(env, from_f64(math.inf(-1)), 'G') == '-INF'
}

fn test_format_bool() {
	env := fmt_env()
	assert format_val(env, from_bool(false), 's') == 'False'
	assert format_val(env, from_bool(true), 's') == 'True'
	assert format_val(env, from_bool(true), '.2d') == '1'
	assert format_val(env, from_bool(true), '-5d') == '1    '
	assert format_val(env, from_bool(false), '5d') == '    0'
	assert format_val(env, from_bool(true), 'd') == '1'
	assert format_val(env, from_bool(true), '#x') == '0x1'
	assert format_val(env, from_bool(false), '#o') == '0o0'
	assert format_val(env, from_bool(true), '04d') == '0001'
}

fn test_format_char() {
	env := fmt_env()
	assert format_val(env, from_i64(65), 'c') == 'A'
	assert format_val(env, from_i64(97), 'c') == 'a'
	assert format_val(env, from_i64(128512), 'c') == '😀'
	assert format_val(env, from_str('a'), 'c') == 'a'
	assert format_val(env, from_i64(97), '5c') == '    a'
	assert format_val(env, from_i64(97), '05c') == '    a'
	assert format_val(env, from_i64(97), '-5c') == 'a    '
	assert format_val(env, from_i64(97), '-05c') == 'a    '
	assert format_val(env, from_i64(128512), '5c') == '    😀'
	assert format_val(env, from_bool(true), 'c') == '\x01'
	assert format_val(env, from_bool(false), 'c') == '\x00'
}

fn test_format_char_error() {
	env := fmt_env()
	assert eval_fmt_err_expr('\'%c\' | format(\'abc\')').contains('character format (\'c\') requires integer or char')
	assert eval_fmt_err_expr('\'%c\' | format(\'\')').contains('character format (\'c\') requires integer or char')
	assert eval_fmt_err_expr('\'%c\' | format(97.0)').contains('\'float\' cannot be formatted in character format (\'c\')')
	assert eval_fmt_err_expr('\'%c\' | format(2000000)').contains('character format (\'c\') arg not in range(0x110000)')
	assert eval_fmt_err_expr('\'%c\' | format(-1)').contains('character format (\'c\') arg not in range(0x110000)')
}

fn test_format_str() {
	env := fmt_env()
	assert format_val(env, from_str('Hello world!'), 's') == 'Hello world!'
	assert format_val(env, from_str('Hello'), '9s') == '    Hello'
	assert format_val(env, from_str('Hello'), '-9s') == 'Hello    '
	assert format_val(env, from_str('Hello'), '.2s') == 'He'
	assert format_val(env, from_str('Hello'), '4.2s') == '  He'
	assert eval_fmt_expr(env, '\'Hello %s and %s!\'|format(\'Bob\',\'Alice\')') == 'Hello Bob and Alice!'
}

fn test_format_with_mapping_arg() {
	env := fmt_env()
	mapping := '{ \'key\' : 42, \'1\' : \'magic\' }'
	assert eval_fmt_expr(env, '\'read from mapping: %(key)d\' | format(${mapping})') == 'read from mapping: 42'
	assert eval_fmt_expr(env, '\'%(key)d is %(1)s number\' | format(${mapping})') == '42 is magic number'
	assert eval_fmt_err_expr('\'%(key)d must be in mapping\' | format(42)').contains('format argument must be a mapping')
	with_bad_key := '\'%(bad-key)d must be in mapping\' | format(${mapping})'
	assert eval_fmt_err_expr(with_bad_key).contains('missing an argument for format spec')
}

fn test_format_escaping() {
	env := fmt_env()
	assert eval_fmt_expr(env, '\'%% %d\'|format(42)') == '% 42'
	assert eval_fmt_expr(env, '\'%%%d\'|format(42)') == '%42'
	assert eval_fmt_expr(env, '\'first %% second %% consecutive %%%% %d\'|format(42)') == 'first % second % consecutive %% 42'
}

fn test_format_error() {
	env := fmt_env()
	assert eval_fmt_err_expr('\'missing type: %04\' | format(\'arg\')').contains('missing conversion type')
	assert eval_fmt_err_expr('\'missing type: %a\' | format(\'arg\')').contains('invalid conversion type \'a\' in format spec')
	assert eval_fmt_err_expr('\'% %s\' | format(\'arg\')').contains('invalid conversion type \'%\' in format spec')
}
