module jinja

import math
import math.big
import strings
import strconv

// The format filter and str.format()-style formatting, as MiniJinja's
// format_utils: Python's printf-style and format-spec mini languages.

// FormatStyle picks the format string's style: printf ("%s, %s!") or
// str.format() ("{}, {}!").
pub enum FormatStyle {
	printf
	str_format
}

enum FormatConversion {
	other
	character
}

enum FmtAlign {
	left
	right
	center
}

enum FmtType {
	default_
	binary
	decimal
	octal
	lower_hex
	upper_hex
	lower_e
	upper_e
	lower_f
	upper_f
	lower_g
	upper_g
	char
	string
}

fn (t FmtType) description() string {
	return match t {
		.default_ { '' }
		.binary { "binary format ('b')" }
		.octal { "octal format ('o')" }
		.lower_hex { "hex format ('x')" }
		.upper_hex { "hex format ('X')" }
		.decimal { "decimal format ('d')" }
		.lower_e { "scientific notation ('e')" }
		.upper_e { "scientific notation ('E')" }
		.lower_f { "fixed-point notation ('f')" }
		.upper_f { "fixed-point notation ('F')" }
		.lower_g { "general format ('g')" }
		.upper_g { "general format ('G')" }
		.char { "character format ('c')" }
		.string { "string format ('s')" }
	}
}

enum FmtSeparator {
	none_
	comma
	underscore
}

fn (s FmtSeparator) char() string {
	return if s == .comma { ',' } else { '_' }
}

struct FmtFillAlign {
	fill     ?rune
	align    FmtAlign
}

// FormatSpec is a parsed field spec, for either style.
struct FormatSpec {
mut:
	fill_align                ?FmtFillAlign
	print_sign                bool
	space_before_positive_num bool
	alternate_form            bool
	zero_padded               bool
	width                     ?int
	integer_grouping          FmtSeparator
	precision                 ?int
	ty                        FmtType
	format_style              FormatStyle
	// location is the offset in the format string where the spec begins.
	location int
}

enum FieldNameKind {
	none_
	kwarg
	positional
	mapping_key
}

enum PathElemKind {
	attr
	key
}

struct PathElem {
	kind PathElemKind
	name string
}

struct ReplacementField {
	name_kind   FieldNameKind
	name        string
	index       int
	path        []PathElem
	format_spec FormatSpec
	location    int
}

// format_filter applies args to a format string of the given style.
pub fn format_filter(style FormatStyle, format_str string, args []Value) !string {
	return match style {
		.printf { printf_format_with(format_str, args, none)! }
		.str_format { str_format(format_str, args)! }
	}
}

type FormatTransform = fn (v Value, conversion FormatConversion) !(Value, bool)

fn (s &FormatSpec) format(val Value) !string {
	if val.repr == .bool {
		return s.format_bool(val.flag)
	}
	if abs, neg := cast_to_abs_integer(val) {
		return s.format_integer(abs, neg)
	}
	if val.repr == .f64 {
		return s.format_float(val.f)
	}
	return s.format_str(val.display())
}

fn (s &FormatSpec) type_conversion_err(val_kind string, ty FmtType) IError {
	return new_error(.invalid_operation, 'invalid format spec at offset ${s.location}; \'${val_kind}\' cannot be formatted in ${ty.description()}')
}

// cast_to_abs_integer is the integer's absolute value and whether it's
// negative, for integer values.
fn cast_to_abs_integer(v Value) ?(big.Integer, bool) {
	return match v.repr {
		.u64 { big.integer_from_u64(v.u), false }
		.i64 { big.integer_from_i64(v.i).abs(), v.i < 0 }
		.u128 { v.wide, false }
		.i128 { v.wide.abs(), v.wide.signum < 0 }
		else { none }
	}
}

fn (s &FormatSpec) format_bool(val bool) !string {
	treat_as_integer := s.fill_align != none || s.print_sign || s.alternate_form
		|| s.zero_padded || s.width != none || s.precision != none
	if s.ty == .default_ && !treat_as_integer {
		return s.apply_padding(if val { 'True' } else { 'False' }, .left)
	}
	if s.ty == .string {
		if s.format_style == .printf {
			return s.apply_padding(if val { 'True' } else { 'False' }, .right)
		}
		return s.type_conversion_err('bool', .string)
	}
	return s.format_integer(if val { big.one_int } else { big.zero_int }, false)
}

fn (s &FormatSpec) format_str(text string) !string {
	match s.ty {
		.default_, .string {
			default_align := if s.format_style == .printf { FmtAlign.right } else { FmtAlign.left }
			if p := s.precision {
				runes := text.runes()
				if p < runes.len {
					return s.apply_padding(runes[..p].string(), default_align)
				}
			}
			return s.apply_padding(text, default_align)
		}
		.char {
			if s.format_style == .str_format {
				return s.type_conversion_err('string', s.ty)
			}
			runes := text.runes()
			if runes.len == 1 {
				return s.format_char(runes[0])
			}
			return new_error(.invalid_operation, '${s.ty.description()} requires integer or char')
		}
		else {
			return s.type_conversion_err('string', s.ty)
		}
	}
}

// fix_decimal_point adds the point a zero precision drops, with '#'.
fn (s &FormatSpec) fix_decimal_point(num string) string {
	if p := s.precision {
		if p == 0 && s.alternate_form {
			return num + '.'
		}
	}
	return num
}

// remove_insignificants drops trailing zeros (and a bare point) unless
// '#' is used.
fn (s &FormatSpec) remove_insignificants(num string) string {
	if !s.alternate_form && num.contains('.') {
		return num.trim_right('0').trim_right('.')
	}
	return num
}

// FmtNum is a number to format: an integer's magnitude or a float's
// absolute value.
struct FmtNum {
	is_int bool
	int_v  big.Integer
	f      f64
}

// mantissa_and_exp is Rust's "{:.precision$e}" split at the 'e'.
fn mantissa_and_exp(n FmtNum, precision int) (string, int) {
	if n.is_int {
		return int_mantissa_and_exp(n.int_v.str(), precision)
	}
	return f64_mantissa_and_exp(n.f, precision)
}

// int_mantissa_and_exp formats a non-negative integer's decimal digits in
// scientific notation, rounding half to even as Rust does.
fn int_mantissa_and_exp(digits string, precision int) (string, int) {
	exp := digits.len - 1
	mut kept := digits
	if digits.len > precision + 1 {
		kept = digits[..precision + 1]
		rest := digits[precision + 1..]
		first := rest[0]
		tail_nonzero := rest[1..].trim_right('0').len > 0
		last_odd := (kept[kept.len - 1] - `0`) % 2 == 1
		if first > `5` || (first == `5` && (tail_nonzero || last_odd)) {
			kept = decimal_increment(kept)
		}
	}
	mut e := exp
	if kept.len > precision + 1 {
		// rounding carried into a new digit: 9.99 -> 10.0
		kept = kept[..precision + 1]
		e++
	}
	mut out := kept[..1]
	if precision > 0 {
		frac := kept[1..] + '0'.repeat(precision + 1 - kept.len)
		out += '.' + frac
	}
	return out, e
}

// decimal_increment adds one to a string of decimal digits.
fn decimal_increment(d string) string {
	mut b := d.bytes()
	mut i := b.len - 1
	for i >= 0 {
		if b[i] == `9` {
			b[i] = `0`
			i--
		} else {
			b[i]++
			return b.bytestr()
		}
	}
	return '1' + b.bytestr()
}

fn f64_mantissa_and_exp(f f64, precision int) (string, int) {
	s := c_format_f64(`e`, f, precision)
	idx := s.last_index('e') or { return s, 0 }
	return s[..idx], s[idx + 1..].int()
}

// c_format_f64 formats with C's "%.*e" or "%.*f", which, as Rust's
// formatting, rounds the exact binary value half to even.
fn c_format_f64(conv u8, f f64, precision int) string {
	fmt := if conv == `e` { c'%.*e' } else { c'%.*f' }
	size := 64 + precision + 330
	mut buf := []u8{len: size}
	n := unsafe { C.snprintf(&char(buf.data), size, fmt, precision, f) }
	return buf[..n].bytestr()
}

// fixed formats a number with a number of decimal places, as Rust's
// "{:.places$}" (which ignores the precision of integers).
fn fixed(n FmtNum, places int) string {
	if n.is_int {
		return n.int_v.str()
	}
	return c_format_f64(`f`, n.f, places)
}

fn exp_suffix(exp int) string {
	sign := if exp < 0 { '-' } else { '+' }
	a := if exp < 0 { -exp } else { exp }
	return sign + if a < 10 { '0${a}' } else { a.str() }
}

fn (s &FormatSpec) number_in_general_format(n FmtNum, is_uppercase bool) string {
	mut precision := s.precision or { 6 }
	if precision == 0 {
		precision = 1
	}
	manti, exp := mantissa_and_exp(n, precision - 1)
	if exp >= -4 && exp < precision {
		decimal_places := precision - 1 - exp
		num := fixed(n, decimal_places)
		return s.group_decimal_num(s.remove_insignificants(num))
	}
	m := s.group_decimal_num(s.remove_insignificants(manti))
	return m + (if is_uppercase { 'E' } else { 'e' }) + exp_suffix(exp)
}

// group splits digits into groups of group_size from the right.
fn fmt_group(num string, separator string, group_size int) string {
	prefix_len := num.len % group_size
	mut grouped := num[..prefix_len]
	mut i := prefix_len
	for i < num.len {
		if grouped != '' {
			grouped += separator
		}
		end := if i + group_size < num.len { i + group_size } else { num.len }
		grouped += num[i..end]
		i = end
	}
	return grouped
}

fn (s &FormatSpec) group_binary_num(number string) !string {
	return match s.integer_grouping {
		.comma {
			new_error(.invalid_operation, "invalid format spec at offset ${s.location}; ',' cannot be specified with ${s.ty.description()}")
		}
		.underscore {
			fmt_group(number, '_', 4)
		}
		.none_ {
			number
		}
	}
}

fn (s &FormatSpec) group_decimal_num(number string) string {
	separator := match s.integer_grouping {
		.comma { ',' }
		.underscore { '_' }
		.none_ { return number }
	}
	if idx := number.index('.') {
		return fmt_group(number[..idx], separator, 3) + '.' + number[idx + 1..]
	}
	return fmt_group(number, separator, 3)
}

fn (s &FormatSpec) format_integer(val big.Integer, is_negative bool) !string {
	mut sign := if is_negative {
		'-'
	} else if s.print_sign {
		'+'
	} else if s.space_before_positive_num {
		' '
	} else {
		''
	}
	n := FmtNum{
		is_int: true
		int_v:  val
	}
	number := match s.ty {
		.binary {
			s.group_binary_num(val.radix_str(2))!
		}
		.octal {
			s.group_binary_num(val.radix_str(8))!
		}
		.lower_hex {
			s.group_binary_num(val.radix_str(16).to_lower())!
		}
		.upper_hex {
			s.group_binary_num(val.radix_str(16).to_upper())!
		}
		.default_, .decimal {
			s.group_decimal_num(val.str())
		}
		.char {
			if is_negative {
				return new_error(.invalid_operation, '${s.ty.description()} arg not in range(0x110000)')
			}
			if s.format_style == .str_format {
				if s.print_sign || s.space_before_positive_num {
					return new_error(.invalid_operation, 'sign flags are not allowed with ${s.ty.description()}')
				}
				if s.alternate_form {
					return new_error(.invalid_operation, "invalid format spec at offset ${s.location}; '#' cannot be specified with ${s.ty.description()}")
				}
				if s.integer_grouping != .none_ {
					return new_error(.invalid_operation, "invalid format spec at offset ${s.location}; '${s.integer_grouping.char()}' cannot be specified with ${s.ty.description()}")
				}
			}
			code := if val.bit_len() > 32 { u64(0x110000) } else { big_to_u64(val) }
			if code > 0x10ffff || (code >= 0xd800 && code <= 0xdfff) {
				return new_error(.invalid_operation, '${s.ty.description()} arg not in range(0x110000)')
			}
			return s.format_char(rune(code))
		}
		.string {
			if s.format_style == .printf {
				// printf-style formatting ignores '+' with 's'
				sign = if is_negative { '-' } else { '' }
				val.str()
			} else {
				return s.type_conversion_err('integer', .string)
			}
		}
		.lower_e, .upper_e {
			mant, exp := mantissa_and_exp(n, s.precision or { 6 })
			m := s.group_decimal_num(s.fix_decimal_point(mant))
			m + (if s.ty == .upper_e { 'E' } else { 'e' }) + exp_suffix(exp)
		}
		.lower_f, .upper_f {
			prec := s.precision or { 6 }
			num := if prec != 0 { val.str() + '.' + '0'.repeat(prec) } else { val.str() }
			s.group_decimal_num(s.fix_decimal_point(num))
		}
		.lower_g, .upper_g {
			s.number_in_general_format(n, s.ty == .upper_g)
		}
	}
	return s.format_number(number, sign)
}

fn (s &FormatSpec) format_float(val f64) !string {
	negative := math.signbit(val)
	sign := if negative {
		'-'
	} else if s.print_sign && s.ty != .string {
		'+'
	} else if s.space_before_positive_num {
		' '
	} else {
		''
	}
	abs := FmtNum{
		f: math.abs(val)
	}
	upper := s.ty in [.upper_e, .upper_f, .upper_g]
	nan := if upper { 'NAN' } else { 'nan' }
	inf := if upper { 'INF' } else { 'inf' }
	match s.ty {
		.default_, .string {
			if s.ty == .string && s.format_style != .printf {
				return s.type_conversion_err('float', .string)
			}
			if math.is_nan(val) {
				return s.format_number('nan', '')
			}
			if math.is_inf(val, 0) {
				return s.format_number('inf', sign)
			}
			if val == 0.0 {
				return s.format_number('0', sign)
			}
			mut num := s.number_in_general_format(abs, false)
			if !num.contains_any('.eE') {
				num += '.0'
			}
			return s.format_number(num, sign)
		}
		.lower_e, .upper_e, .lower_f, .upper_f {
			if math.is_nan(val) {
				return s.format_number(nan, '')
			}
			if math.is_inf(val, 0) {
				return s.format_number(inf, sign)
			}
			precision := s.precision or { 6 }
			if s.ty in [.lower_f, .upper_f] {
				num := s.group_decimal_num(s.fix_decimal_point(c_format_f64(`f`, abs.f,
					precision)))
				return s.format_number(num, sign)
			}
			mant, exp := mantissa_and_exp(abs, precision)
			m := s.group_decimal_num(s.fix_decimal_point(mant))
			return s.format_number(m + (if upper { 'E' } else { 'e' }) + exp_suffix(exp),
				sign)
		}
		.lower_g, .upper_g {
			if math.is_nan(val) {
				return s.format_number(nan, '')
			}
			if math.is_inf(val, 0) {
				return s.format_number(inf, sign)
			}
			if val == 0.0 {
				return s.format_number('0', sign)
			}
			return s.format_number(s.number_in_general_format(abs, upper), sign)
		}
		else {
			return s.type_conversion_err('float', s.ty)
		}
	}
}

// apply_zero_padding puts fill_width zeros before a number, grouped as
// the number is when a grouping option is used.
fn (s &FormatSpec) apply_zero_padding(num string, fill_width int) string {
	sep, group_width := match s.integer_grouping {
		.comma {
			',', 3
		}
		.underscore {
			if s.ty in [.binary, .octal, .lower_hex, .upper_hex] { '_', 4 } else { '_', 3 }
		}
		.none_ {
			return '0'.repeat(fill_width) + num
		}
	}
	first_separator := if point := num.index('.') {
		num[..point].index(sep) or { point }
	} else {
		num.index(sep) or { num.index_any('eE') }
	}
	end := if first_separator < 0 { num.len } else { first_separator }
	prefix := num[..end]
	grouped_suffix := num[end..]
	zero_padded_prefix := '0'.repeat(fill_width) + prefix
	grouped := fmt_group(zero_padded_prefix, sep, group_width)
	trim_index := grouped.len - prefix.len - fill_width
	grouped_prefix := grouped[trim_index..]
	lead := if grouped_prefix.starts_with(sep) { '0' } else { '' }
	return lead + grouped_prefix + grouped_suffix
}

fn (s &FormatSpec) format_number(number string, sign string) string {
	radix := if s.alternate_form {
		match s.ty {
			.binary { '0b' }
			.octal { '0o' }
			.lower_hex { '0x' }
			.upper_hex { '0X' }
			else { '' }
		}
	} else {
		''
	}
	if s.zero_padded {
		min_width := s.width or { 0 }
		curr_width := sign.len + radix.len + number.len
		if curr_width < min_width {
			return sign + radix + s.apply_zero_padding(number, min_width - curr_width)
		}
		return sign + radix + number
	}
	return s.apply_padding(sign + radix + number, .right)
}

fn (s &FormatSpec) format_char(c rune) string {
	if s.format_style == .printf {
		align := if fa := s.fill_align { fa.align } else { FmtAlign.right }
		return s.apply_padding_with_width(c.str(), align, 1)
	}
	if fa := s.fill_align {
		return s.apply_padding_with_width(c.str(), fa.align, 1)
	}
	if s.zero_padded {
		if min_width := s.width {
			if 1 < min_width {
				return '0'.repeat(min_width - 1) + c.str()
			}
		}
		return c.str()
	}
	return s.apply_padding_with_width(c.str(), .right, 1)
}

fn (s &FormatSpec) apply_padding_with_width(text string, default_align FmtAlign, curr_width int) string {
	min_width := s.width or { return text }
	if curr_width >= min_width {
		return text
	}
	fill_width := min_width - curr_width
	mut fill_char := ` `
	mut align := default_align
	if fa := s.fill_align {
		align = fa.align
		if f := fa.fill {
			fill_char = f
		}
	}
	fill := fill_char.str()
	return match align {
		.left {
			text + fill.repeat(fill_width)
		}
		.right {
			fill.repeat(fill_width) + text
		}
		.center {
			left_width := fill_width / 2
			fill.repeat(left_width) + text + fill.repeat(fill_width - left_width)
		}
	}
}

// apply_padding pads text, whose width is its length in bytes, as Rust's.
fn (s &FormatSpec) apply_padding(text string, default_align FmtAlign) string {
	return s.apply_padding_with_width(text, default_align, text.len)
}

// FmtCursor walks a format string.
struct FmtCursor {
	source string
mut:
	pos int
}

fn (c &FmtCursor) peek() ?u8 {
	if c.pos < c.source.len {
		return c.source[c.pos]
	}
	return none
}

fn (mut c FmtCursor) advance(n int) string {
	s := c.source[c.pos..c.pos + n]
	c.pos += n
	return s
}

fn (mut c FmtCursor) advance_if(ch u8) bool {
	if b := c.peek() {
		if b == ch {
			c.pos++
			return true
		}
	}
	return false
}

fn (c &FmtCursor) is_end() bool {
	return c.pos == c.source.len
}

// FmtToken is a literal, or a replacement field when is_field.
struct FmtToken {
	is_field bool
	literal  string
	field    ReplacementField
}

struct FmtTokenizer {
	style FormatStyle
mut:
	cursor FmtCursor
}

// next_token is the next token, and false at the end.
fn (mut t FmtTokenizer) next_token() !(FmtToken, bool) {
	mut offset := 0
	mut found_spec := false
	mut escape_seq := false
	start := t.cursor.pos
	src := t.cursor.source
	delimiter := if t.style == .printf { `%` } else { `{` }
	for {
		if start + offset >= src.len {
			break
		}
		c := src[start + offset]
		if c == delimiter {
			if start + offset + 1 < src.len && src[start + offset + 1] == delimiter {
				escape_seq = true
				offset++
				break
			}
			found_spec = true
			break
		}
		if c == `}` && t.style == .str_format {
			if start + offset + 1 < src.len && src[start + offset + 1] == `}` {
				escape_seq = true
				offset++
				break
			}
			return new_error(.invalid_operation, "invalid single '}' in format string at offset ${offset}; use escape sequence '}}'")
		}
		offset++
	}
	if offset > 0 {
		lit := t.cursor.advance(offset)
		if escape_seq {
			t.cursor.advance(1)
		}
		return FmtToken{
			literal: lit
		}, true
	}
	if found_spec {
		field := if t.style == .printf {
			printf_replacement_field(mut t.cursor)!
		} else {
			str_replacement_field(mut t.cursor)!
		}
		return FmtToken{
			is_field: true
			field:    field
		}, true
	}
	return FmtToken{}, false
}

// fmt_parse_number parses digits, and -1 when there are none.
fn fmt_parse_number(mut c FmtCursor) !int {
	mut n := 0
	for c.pos + n < c.source.len && c.source[c.pos + n].is_digit() {
		n++
	}
	if n == 0 {
		return -1
	}
	s := c.advance(n)
	v := strconv.parse_uint(s, 10, 64) or {
		return new_error(.invalid_operation, 'invalid integer in the format string at offset ${c.pos}')
	}
	if v > u64(max_int) {
		return new_error(.invalid_operation, 'invalid integer in the format string at offset ${c.pos}')
	}
	return int(v)
}

fn fmt_opt(n int) ?int {
	if n < 0 {
		return none
	}
	return n
}

fn fmt_parse_type(mut c FmtCursor, style FormatStyle) !FmtType {
	b := c.peek() or {
		return new_error(.invalid_operation, 'incomplete format spec at offset ${c.pos}; missing conversion type')
	}
	t := match b {
		`b` {
			if style == .str_format { FmtType.binary } else { FmtType.default_ }
		}
		`d` {
			FmtType.decimal
		}
		`i` {
			if style == .printf { FmtType.decimal } else { FmtType.default_ }
		}
		`e` {
			FmtType.lower_e
		}
		`E` {
			FmtType.upper_e
		}
		`f` {
			FmtType.lower_f
		}
		`F` {
			FmtType.upper_f
		}
		`g` {
			FmtType.lower_g
		}
		`G` {
			FmtType.upper_g
		}
		`o` {
			FmtType.octal
		}
		`x` {
			FmtType.lower_hex
		}
		`X` {
			FmtType.upper_hex
		}
		`c` {
			FmtType.char
		}
		`s` {
			FmtType.string
		}
		else {
			FmtType.default_
		}
	}
	if t == .default_ {
		if b == `}` && style == .str_format {
			return .default_
		}
		return new_error(.invalid_operation, "invalid conversion type '${rune(b)}' in format spec at offset ${c.pos}")
	}
	c.advance(1)
	return t
}

fn fmt_parse_till(mut c FmtCursor, end_delim u8) !string {
	start := c.pos
	for {
		if c.advance_if(end_delim) {
			break
		} else if c.is_end() {
			return new_error(.invalid_operation, "incomplete format key at offset ${start}; missing closing '${rune(end_delim)}'")
		} else {
			c.advance(1)
		}
	}
	return c.source[start..c.pos - 1]
}

// printf_replacement_field parses '%' [key] flag* [width] ['.' precision]
// [len_modifier] type.
fn printf_replacement_field(mut c FmtCursor) !ReplacementField {
	location := c.pos
	c.advance(1)
	mut name_kind := FieldNameKind.none_
	mut name := ''
	if c.advance_if(`(`) {
		name = fmt_parse_till(mut c, `)`)!
		name_kind = .mapping_key
	}
	spec := printf_parse_format_spec(mut c)!
	return ReplacementField{
		name_kind:   name_kind
		name:        name
		format_spec: spec
		location:    location
	}
}

fn printf_parse_format_spec(mut c FmtCursor) !FormatSpec {
	location := c.pos
	mut spec := FormatSpec{
		format_style: .printf
		location:     location
	}
	for {
		b := c.peek() or { break }
		match b {
			`#` { spec.alternate_form = true }
			`0` { spec.zero_padded = true }
			`-` { spec.fill_align = FmtFillAlign{
					align: .left
				} }
			` ` { spec.space_before_positive_num = true }
			`+` { spec.print_sign = true }
			else { break }
		}
		c.advance(1)
	}
	if spec.print_sign {
		spec.space_before_positive_num = false
	}
	if fa := spec.fill_align {
		if fa.align == .left {
			spec.zero_padded = false
		}
	}
	spec.width = fmt_opt(fmt_parse_number(mut c)!)
	if spec.zero_padded && spec.width == none {
		spec.zero_padded = false
		spec.width = 0
	}
	if c.advance_if(`.`) {
		spec.precision = fmt_opt(fmt_parse_number(mut c)!)
	}
	if b := c.peek() {
		if b in [`h`, `l`, `L`] {
			c.advance(1)
		}
	}
	spec.ty = fmt_parse_type(mut c, .printf)!
	return spec
}

fn missing_printf_arg(location int) IError {
	return new_error(.invalid_operation, "missing an argument for format spec at offset '${location}'")
}

// printf_format_with does printf-style formatting; transform may replace
// an argument before it's formatted.
fn printf_format_with(format_str string, args []Value, transform ?FormatTransform) !string {
	mut input := FmtTokenizer{
		style:  .printf
		cursor: FmtCursor{
			source: format_str
		}
	}
	mut result := strings.new_builder(format_str.len)
	mut arg_index := 0
	for {
		token, ok := input.next_token()!
		if !ok {
			break
		}
		if !token.is_field {
			result.write_string(token.literal)
			continue
		}
		f := token.field
		mut arg := undefined
		if f.name_kind == .mapping_key {
			if args.len == 0 {
				return missing_printf_arg(f.format_spec.location)
			}
			if args[0].kind() != .map {
				return new_error(.invalid_operation, 'format argument must be a mapping')
			}
			val := args[0].get_attr(f.name) or { undefined }
			if val.is_undefined() {
				return missing_printf_arg(f.format_spec.location)
			}
			arg = val
		} else if arg_index < args.len {
			arg = args[arg_index]
			arg_index++
		} else {
			return missing_printf_arg(f.format_spec.location)
		}
		if t := transform {
			conversion := if f.format_spec.ty == .char {
				FormatConversion.character
			} else {
				FormatConversion.other
			}
			replaced, changed := t(arg, conversion)!
			if changed {
				arg = replaced
			}
		}
		result.write_string(f.format_spec.format(arg)!)
	}
	return result.str()
}

// str_replacement_field parses '{' [field_name] [':' format_spec] '}'.
fn str_replacement_field(mut c FmtCursor) !ReplacementField {
	location := c.pos
	c.advance(1)
	mut name_kind := FieldNameKind.none_
	mut name := ''
	mut index := 0
	mut path := []PathElem{}
	num := fmt_parse_number(mut c)!
	if num >= 0 {
		name_kind = .positional
		index = num
		path = str_parse_path(mut c)!
	} else if ident := str_parse_identifier(mut c) {
		name_kind = .kwarg
		name = ident
		path = str_parse_path(mut c)!
	}
	spec := if c.advance_if(`:`) {
		str_parse_format_spec(mut c)!
	} else {
		FormatSpec{
			format_style: .str_format
			location:     location
		}
	}
	if c.advance_if(`}`) {
		return ReplacementField{
			name_kind:   name_kind
			name:        name
			index:       index
			path:        path
			format_spec: spec
			location:    location
		}
	}
	if n := c.peek() {
		return new_error(.invalid_operation, "expected closing '}' in format spec at offset ${location}; found '${rune(n)}'")
	}
	return new_error(.invalid_operation, "missing closing '}' in format spec at offset ${location}")
}

fn str_parse_path(mut c FmtCursor) ![]PathElem {
	mut elems := []PathElem{}
	for {
		if c.advance_if(`.`) {
			attr := str_parse_identifier(mut c) or {
				return new_error(.invalid_operation, "missing attribute name after '.' in format spec at offset ${c.pos}")
			}
			elems << PathElem{
				kind: .attr
				name: attr
			}
		} else if c.advance_if(`[`) {
			elems << PathElem{
				kind: .key
				name: fmt_parse_till(mut c, `]`)!
			}
		} else {
			break
		}
	}
	return elems
}

fn str_parse_identifier(mut c FmtCursor) ?string {
	mut n := 0
	for c.pos + n < c.source.len {
		b := c.source[c.pos + n]
		ok := if b == `_` {
			true
		} else if n == 0 {
			b.is_letter()
		} else {
			b.is_letter() || b.is_digit()
		}
		if !ok {
			break
		}
		n++
	}
	if n == 0 {
		return none
	}
	return c.advance(n)
}

fn str_parse_fill_align(mut c FmtCursor) ?FmtFillAlign {
	rest := c.source[c.pos..]
	if rest.len == 0 {
		return none
	}
	f, flen := decode_rune(rest, 0)
	if flen < rest.len {
		a := rest[flen]
		align := match a {
			`<` { FmtAlign.left }
			`>` { FmtAlign.right }
			`^` { FmtAlign.center }
			else { FmtAlign.left }
		}
		if a in [`<`, `>`, `^`] {
			c.advance(flen + 1)
			return FmtFillAlign{
				fill:  f
				align: align
			}
		}
	}
	first := rest[0]
	if first in [`<`, `>`, `^`] {
		c.advance(1)
		return FmtFillAlign{
			align: match first {
				`<` { FmtAlign.left }
				`>` { FmtAlign.right }
				else { FmtAlign.center }
			}
		}
	}
	return none
}

fn str_parse_format_spec(mut c FmtCursor) !FormatSpec {
	location := c.pos
	mut spec := FormatSpec{
		format_style: .str_format
		location:     location
	}
	mut minus_sign := false
	spec.fill_align = str_parse_fill_align(mut c)
	if c.advance_if(`+`) {
		spec.print_sign = true
	} else if c.advance_if(` `) {
		spec.space_before_positive_num = true
	} else if c.advance_if(`-`) {
		minus_sign = true
	}
	spec.alternate_form = c.advance_if(`#`)
	spec.zero_padded = c.advance_if(`0`)
	spec.width = fmt_opt(fmt_parse_number(mut c)!)
	if spec.zero_padded && spec.width == none {
		spec.zero_padded = false
		spec.width = 0
	}
	if c.advance_if(`,`) {
		spec.integer_grouping = .comma
	} else if c.advance_if(`_`) {
		spec.integer_grouping = .underscore
	}
	if c.advance_if(`.`) {
		spec.precision = fmt_opt(fmt_parse_number(mut c)!)
	}
	spec.ty = fmt_parse_type(mut c, .str_format)!
	if spec.ty == .char {
		if spec.print_sign || spec.space_before_positive_num || minus_sign {
			return new_error(.invalid_operation, 'invalid format spec at offset ${location}; sign flags are not allowed with ${spec.ty.description()}')
		}
		if spec.alternate_form {
			return new_error(.invalid_operation, "invalid format spec at offset ${location}; '#' cannot be specified with ${spec.ty.description()}")
		}
		if spec.integer_grouping != .none_ {
			return new_error(.invalid_operation, "invalid format spec at offset ${location}; '${spec.integer_grouping.char()}' cannot be specified with ${spec.ty.description()}")
		}
	}
	return spec
}

fn get_nested_val(root Value, path []PathElem) !Value {
	mut curr := root
	for elem in path {
		curr = match elem.kind {
			.attr {
				curr.get_attr(elem.name)!
			}
			.key {
				if idx := strconv.parse_uint(elem.name, 10, 64) {
					curr.get_item(from_u64(idx))!
				} else {
					curr.get_attr(elem.name)!
				}
			}
		}
	}
	if curr.is_undefined() {
		return error_of(.undefined_error)
	}
	return curr
}

fn missing_str_arg(location int, source ?IError) IError {
	mut e := new_error(.invalid_operation, 'argument not found for format field at offset ${location}')
	if s := source {
		return e.with_source(s)
	}
	return e
}

fn switch_err(location int, from string, to string) IError {
	return new_error(.invalid_operation, 'cannot switch from ${from} to ${to} in field at offset ${location}')
}

// str_format does str.format()-style formatting.
fn str_format(format_str string, all_args []Value) !string {
	mut input := FmtTokenizer{
		style:  .str_format
		cursor: FmtCursor{
			source: format_str
		}
	}
	mut result := strings.new_builder(format_str.len)
	mut args := all_args.clone()
	mut kwargs := empty_kwargs()
	if args.len > 0 {
		if k := extract_kwargs(args[args.len - 1]) {
			kwargs = k
			args = args[..args.len - 1].clone()
		}
	}
	mut arg_index := 0
	mut auto_numbering := false
	mut manual_numbering := false
	for {
		token, ok := input.next_token()!
		if !ok {
			break
		}
		if !token.is_field {
			result.write_string(token.literal)
			continue
		}
		f := token.field
		location := f.location
		arg := match f.name_kind {
			.kwarg {
				val := kwargs.peek(f.name) or {
					return missing_str_arg(location, new_error(.missing_argument, "missing keyword argument '${f.name}'"))
				}
				get_nested_val(val, f.path) or { return missing_str_arg(location, err) }
			}
			.positional {
				manual_numbering = true
				if auto_numbering {
					return switch_err(location, 'automatic numbering', 'manual field specification')
				}
				if f.index >= args.len {
					return missing_str_arg(location, none)
				}
				get_nested_val(args[f.index], f.path) or { return missing_str_arg(location, err) }
			}
			else {
				auto_numbering = true
				if manual_numbering {
					return switch_err(location, 'manual field specification', 'automatic numbering')
				}
				if arg_index >= args.len {
					return missing_str_arg(location, none)
				}
				arg_index++
				args[arg_index - 1]
			}
		}
		result.write_string(f.format_spec.format(arg)!)
	}
	return result.str()
}

// filter_format applies values to a printf-style format string. A safe
// format string escapes the string arguments first, as MarkupSafe does.
fn filter_format(mut state State, args []Value) !Value {
	mut a := new_args(args, false)
	format_str := a.value()!
	rest := a.rest()
	s := format_str.as_str() or { return new_error(.invalid_operation, 'value is not a string') }
	if format_str.is_safe() {
		st := unsafe { &state }
		output := printf_format_with(s, rest, fn [st] (value Value, conversion FormatConversion) !(Value, bool) {
			if conversion == .character {
				return new_error(.invalid_operation, 'character formatting is not supported for safe format strings')
			}
			if value.is_safe() || value.kind() in [.bool, .number] {
				return undefined, false
			}
			mut s2 := unsafe { st }
			escaped := filter_escape(mut s2, value)!
			return from_str(escaped.as_str() or { '' }), true
		})!
		return from_safe_string(output)
	}
	return from_str(format_filter(.printf, s, rest)!)
}
