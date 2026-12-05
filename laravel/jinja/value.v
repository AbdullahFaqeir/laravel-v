module jinja

import math
import math.big
import strings
import encoding.utf8

// ValueKind is the kind of a value, as MiniJinja's, in the order values
// of different kinds sort.
pub enum ValueKind {
	undefined
	none_
	bool
	number
	string
	bytes
	seq
	map
	iterable
	plain
	invalid
}

// str is the kind as error messages name it.
pub fn (k ValueKind) str() string {
	return match k {
		.undefined { 'undefined' }
		.none_ { 'none' }
		.bool { 'bool' }
		.number { 'number' }
		.string { 'string' }
		.bytes { 'bytes' }
		.seq { 'sequence' }
		.map { 'map' }
		.iterable { 'iterator' }
		.plain { 'plain object' }
		.invalid { 'invalid value' }
	}
}

enum Repr {
	undefined
	none_
	bool
	u64
	i64
	f64
	invalid
	u128
	i128
	string
	bytes
	object
}

// Value is a template value, as MiniJinja's: undefined, none, a bool, a
// number, a string (marked safe or not), bytes or an object (a sequence,
// a map, an iterable or anything else).
pub struct Value {
	repr Repr
	// flag is the bool's value, a safe string, or a silent undefined.
	flag bool
	u    u64
	i    i64
	f    f64
	wide big.Integer
	s    string
	b    []u8
	obj  ?Object
	err  ?&TemplateError
}

pub const undefined = Value{
	repr: .undefined
}

// silent_undefined is an undefined that even strict templates accept,
// such as a macro's missing caller.
const silent_undefined = Value{
	repr: .undefined
	flag: true
}

pub const none_value = Value{
	repr: .none_
}

pub fn from_bool(b bool) Value {
	return Value{
		repr: .bool
		flag: b
	}
}

pub fn from_i64(i i64) Value {
	return Value{
		repr: .i64
		i:    i
	}
}

pub fn from_int(i int) Value {
	return from_i64(i64(i))
}

pub fn from_u64(u u64) Value {
	return Value{
		repr: .u64
		u:    u
	}
}

pub fn from_f64(f f64) Value {
	return Value{
		repr: .f64
		f:    f
	}
}

// from_i128 is a value of Rust's i128 kind, which must be within its
// range.
fn from_i128(v big.Integer) Value {
	return Value{
		repr: .i128
		wide: v
	}
}

fn from_u128(v big.Integer) Value {
	return Value{
		repr: .u128
		wide: v
	}
}

pub fn from_str(s string) Value {
	return Value{
		repr: .string
		s:    s
	}
}

// from_safe_string is a string that isn't escaped when it's printed.
pub fn from_safe_string(s string) Value {
	return Value{
		repr: .string
		s:    s
		flag: true
	}
}

pub fn from_bytes(b []u8) Value {
	return Value{
		repr: .bytes
		b:    b
	}
}

pub fn from_object(o Object) Value {
	return Value{
		repr: .object
		obj:  o
	}
}

// from_error is an invalid value that carries an error, which fails the
// template when it's used.
pub fn from_error(err TemplateError) Value {
	return Value{
		repr: .invalid
		err:  &TemplateError{
			...err
		}
	}
}

// from_seq is a sequence of values.
pub fn from_seq(items []Value) Value {
	return from_object(&SeqObject{
		items: items
	})
}

// from_map is a map with its keys in the order given.
pub fn from_map(m ValueMap) Value {
	return from_object(&MapObject{
		m: m
	})
}

// from_char is a one-character string.
fn from_char(r rune) Value {
	return from_str(r.str())
}

// int_as_value is a value for a 128-bit result, as an i64 when it fits.
fn int_as_value(v big.Integer) Value {
	if fits_i64(v) {
		return from_i64(big_to_i64(v))
	}
	return from_i128(v)
}

pub fn (v Value) kind() ValueKind {
	return match v.repr {
		.undefined {
			.undefined
		}
		.none_ {
			.none_
		}
		.bool {
			.bool
		}
		.u64, .i64, .f64, .u128, .i128 {
			.number
		}
		.string {
			.string
		}
		.bytes {
			.bytes
		}
		.invalid {
			.invalid
		}
		.object {
			o := v.obj or { return .invalid }
			match o.repr() {
				.map { .map }
				.seq { .seq }
				.iterable { .iterable }
				.plain { .plain }
			}
		}
	}
}

pub fn (v Value) is_number() bool {
	return v.repr in [.u64, .i64, .f64, .u128, .i128]
}

pub fn (v Value) is_integer() bool {
	return v.repr in [.u64, .i64, .u128, .i128]
}

pub fn (v Value) is_undefined() bool {
	return v.repr == .undefined
}

pub fn (v Value) is_none() bool {
	return v.repr == .none_
}

pub fn (v Value) is_safe() bool {
	return v.repr == .string && v.flag
}

fn (v Value) is_silent_undefined() bool {
	return v.repr == .undefined && v.flag
}

pub fn (v Value) is_kwargs() bool {
	o := v.obj or { return false }
	return o is KwargsObject
}

// is_true is the value's truth: empty strings, zero, none, undefined and
// empty containers are false.
pub fn (v Value) is_true() bool {
	return match v.repr {
		.bool { v.flag }
		.u64 { v.u != 0 }
		.i64 { v.i != 0 }
		.f64 { v.f != 0.0 }
		.u128, .i128 { !big_is_zero(v.wide) }
		.string { v.s.len > 0 }
		.bytes { v.b.len > 0 }
		.none_, .undefined, .invalid { false }
		.object { object_is_true(v.obj or { return false }) }
	}
}

// as_str returns the string, or the bytes when they are valid UTF-8.
pub fn (v Value) as_str() ?string {
	return match v.repr {
		.string {
			v.s
		}
		.bytes {
			s := v.b.bytestr()
			if utf8.validate_str(s) {
				s
			} else {
				none
			}
		}
		else {
			none
		}
	}
}

pub fn (v Value) as_bytes() ?[]u8 {
	return match v.repr {
		.string { v.s.bytes() }
		.bytes { v.b }
		else { none }
	}
}

pub fn (v Value) as_object() ?Object {
	if v.repr == .object {
		return v.obj
	}
	return none
}

// to_i128 is Rust's i128::try_from(Value).
fn (v Value) to_i128() ?big.Integer {
	return match v.repr {
		.bool {
			if v.flag { big.one_int } else { big.zero_int }
		}
		.i64 {
			big.integer_from_i64(v.i)
		}
		.u64 {
			big.integer_from_u64(v.u)
		}
		.f64 {
			if f64_as_i64_exact(v.f) {
				big.integer_from_i64(f64_as_i64(v.f))
			} else {
				none
			}
		}
		.i128 {
			v.wide
		}
		.u128 {
			if fits_i128(v.wide) {
				v.wide
			} else {
				none
			}
		}
		else {
			none
		}
	}
}

// as_i64 is Rust's i64::try_from(Value).
pub fn (v Value) as_i64() ?i64 {
	return match v.repr {
		.bool {
			if v.flag { i64(1) } else { i64(0) }
		}
		.i64 {
			v.i
		}
		.u64 {
			if v.u <= u64(max_i64) { i64(v.u) } else { none }
		}
		.f64 {
			if f64_as_i64_exact(v.f) { f64_as_i64(v.f) } else { none }
		}
		.i128, .u128 {
			if fits_i64(v.wide) { big_to_i64(v.wide) } else { none }
		}
		else {
			none
		}
	}
}

// as_usize is Rust's usize::try_from(Value).
pub fn (v Value) as_usize() ?int {
	return match v.repr {
		.bool {
			if v.flag { 1 } else { 0 }
		}
		.i64 {
			if v.i >= 0 && v.i <= max_int { int(v.i) } else { none }
		}
		.u64 {
			if v.u <= u64(max_int) { int(v.u) } else { none }
		}
		.f64 {
			if f64_as_i64_exact(v.f) {
				n := f64_as_i64(v.f)
				if n >= 0 && n <= max_int { int(n) } else { none }
			} else {
				none
			}
		}
		.i128, .u128 {
			if v.wide.signum >= 0 && v.wide <= big.integer_from_int(max_int) {
				big_to_i64(v.wide)
			} else {
				none
			}
		}
		else {
			none
		}
	}
}

// f64_as_i64 is Rust's saturating `f as i64`.
fn f64_as_i64(f f64) i64 {
	if math.is_nan(f) {
		return 0
	}
	if f >= 9223372036854775807.0 {
		return max_i64
	}
	if f <= -9223372036854775808.0 {
		return min_i64
	}
	return i64(f)
}

// f64_as_i64_exact is Rust's `f as i64 as f64 == f`.
fn f64_as_i64_exact(f f64) bool {
	return f64(f64_as_i64(f)) == f
}

// as_f64 is MiniJinja's ops::as_f64: a number (or bool) as a float, and
// with lossy false only when it converts exactly.
fn (v Value) as_f64(lossy bool) ?f64 {
	match v.repr {
		.bool {
			return if v.flag { 1.0 } else { 0.0 }
		}
		.u64 {
			rv := f64(v.u)
			if lossy || f64_as_u64(rv) == v.u {
				return rv
			}
			return none
		}
		.i64 {
			rv := f64(v.i)
			if lossy || f64_as_i64(rv) == v.i {
				return rv
			}
			return none
		}
		.u128, .i128 {
			rv := big_to_f64(v.wide)
			if lossy || (!math.is_inf(rv, 0) && f64_trunc_to_big(rv) == v.wide) {
				return rv
			}
			return none
		}
		.f64 {
			return v.f
		}
		else {
			return none
		}
	}
}

// f64_as_u64 is Rust's saturating `f as u64`.
fn f64_as_u64(f f64) u64 {
	if math.is_nan(f) || f <= 0 {
		return 0
	}
	if f >= 18446744073709551615.0 {
		return max_u64
	}
	return u64(f)
}

// to_f64 is Rust's f64::try_from(Value).
fn (v Value) to_f64() ?f64 {
	return match v.repr {
		.u64 { f64(v.u) }
		.i64 { f64(v.i) }
		.u128, .i128 { big_to_f64(v.wide) }
		.f64 { v.f }
		else { none }
	}
}

// len is the length of a string (in characters), bytes or a container
// that knows its length.
pub fn (v Value) len() ?int {
	return match v.repr {
		.string { v.s.runes().len }
		.bytes { v.b.len }
		.object { object_len(v.obj or { return none }) }
		else { none }
	}
}

// display is the value as `{{ value }}` prints it without escaping.
pub fn (v Value) display() string {
	return match v.repr {
		.undefined {
			''
		}
		.bool {
			if v.flag { 'True' } else { 'False' }
		}
		.u64 {
			v.u.str()
		}
		.i64 {
			v.i.str()
		}
		.f64 {
			f64_value_display(v.f)
		}
		.none_ {
			'None'
		}
		.invalid {
			'<invalid value: ${(v.err or { &TemplateError{} }).msg()}>'
		}
		.u128, .i128 {
			v.wide.str()
		}
		.string {
			v.s
		}
		.bytes {
			utf8_lossy(v.b)
		}
		.object {
			object_render(v.obj or { return '' })
		}
	}
}

pub fn (v Value) str() string {
	return v.display()
}

// f64_value_display is how a float prints: Rust's Display, with ".0" for a
// whole number.
fn f64_value_display(f f64) string {
	if math.is_nan(f) {
		return 'NaN'
	}
	if math.is_inf(f, 0) {
		return if math.signbit(f) { '-inf' } else { 'inf' }
	}
	mut num := f64_display(f)
	if !num.contains('.') {
		num += '.0'
	}
	return num
}

// debug is the value as Rust's Debug writes it, as lists and maps print
// their items.
pub fn (v Value) debug() string {
	return match v.repr {
		.undefined {
			'undefined'
		}
		.bool {
			if v.flag { 'True' } else { 'False' }
		}
		.u64 {
			v.u.str()
		}
		.i64 {
			v.i.str()
		}
		.f64 {
			f64_debug(v.f)
		}
		.none_ {
			'None'
		}
		.invalid {
			'<invalid value: ${(v.err or { &TemplateError{} }).msg()}>'
		}
		.u128, .i128 {
			v.wide.str()
		}
		.string {
			debug_str(v.s)
		}
		.bytes {
			bytes_debug(v.b)
		}
		.object {
			object_render(v.obj or { return '' })
		}
	}
}

fn bytes_debug(b []u8) string {
	mut out := strings.new_builder(b.len + 3)
	out.write_string("b'")
	for c in b {
		if c == `"` {
			out.write_u8(`"`)
		} else {
			out.write_string(escape_ascii(c))
		}
	}
	out.write_u8(`'`)
	return out.str()
}

// escape_ascii is Rust's u8::escape_ascii.
fn escape_ascii(c u8) string {
	return match c {
		`\t` { '\\t' }
		`\r` { '\\r' }
		`\n` { '\\n' }
		`\\` { '\\\\' }
		`'` { "\\'" }
		`"` { '\\"' }
		else { if c >= 0x20 && c < 0x7f { c.ascii_str() } else { '\\x${c:02x}' } }
	}
}

// validate returns the value, or the error of an invalid value.
fn (v Value) validate() !Value {
	if v.repr == .invalid {
		e := v.err or { return error_of(.invalid_operation) }
		return *e
	}
	return v
}

// get_attr returns an attribute (a map's key or an object's field), or
// undefined; it fails on undefined.
pub fn (v Value) get_attr(key string) !Value {
	if v.repr == .undefined {
		return error_of(.undefined_error)
	}
	if v.repr == .object {
		o := v.obj or { return undefined }
		return o.get_value(from_str(key)) or { undefined }
	}
	return undefined
}

fn (v Value) get_attr_fast(key string) ?Value {
	if v.repr == .object {
		o := v.obj or { return none }
		return o.get_value(from_str(key))
	}
	return none
}

pub fn (v Value) get_item(key Value) !Value {
	if v.repr == .undefined {
		return error_of(.undefined_error)
	}
	return v.get_item_opt(key) or { undefined }
}

fn (v Value) get_item_by_index(idx int) !Value {
	return v.get_item(from_u64(u64(idx)))
}

// resolve_index turns a negative index into one from the end.
fn resolve_index(key Value, len fn () ?int) ?int {
	i := key.as_i64()?
	if i < 0 {
		l := len()?
		r := i64(l) + i
		if r < 0 {
			return none
		}
		return int(r)
	}
	if i > max_int {
		return none
	}
	return int(i)
}

fn (v Value) get_item_opt(key Value) ?Value {
	match v.repr {
		.object {
			o := v.obj or { return none }
			match o.repr() {
				.map, .plain {
					return o.get_value(key)
				}
				.iterable {
					if rv := o.get_value(key) {
						return rv
					}
					idx := resolve_index(key, fn [o] () ?int {
						return object_len(o)
					})?
					mut it := object_try_iter(o)?
					return it.nth(idx)
				}
				.seq {
					idx := resolve_index(key, fn [o] () ?int {
						return object_len(o)
					})
					if i := idx {
						return o.get_value(from_u64(u64(i)))
					}
					return o.get_value(key)
				}
			}
		}
		.string {
			runes := v.s.runes()
			idx := resolve_index(key, fn [runes] () ?int {
				return runes.len
			})?
			if idx < runes.len {
				return from_char(runes[idx])
			}
			return none
		}
		.bytes {
			b := v.b
			idx := resolve_index(key, fn [b] () ?int {
				return b.len
			})?
			if idx < b.len {
				return from_u64(b[idx])
			}
			return none
		}
		else {
			return none
		}
	}
}

// try_iter iterates a value: none and undefined are empty, a string gives
// its characters, and a sequence, map (its keys) or iterable its items.
pub fn (v Value) try_iter() !ValueIter {
	match v.repr {
		.none_, .undefined {
			return empty_iter()
		}
		.string {
			return values_iter(v.s.runes().map(from_char(it)))
		}
		.object {
			o := v.obj or { return error_of(.invalid_operation) }
			if it := object_try_iter(o) {
				return it
			}
		}
		else {}
	}
	return new_error(.invalid_operation, '${v.kind()} is not iterable')
}

// reverse returns the value reversed, as the reverse filter does.
pub fn (v Value) reverse() !Value {
	match v.repr {
		.undefined, .none_ {
			return v
		}
		.string {
			return from_str(v.s.runes().reverse().string())
		}
		.bytes {
			return from_bytes(v.b.reverse())
		}
		.object {
			o := v.obj or { return error_of(.invalid_operation) }
			e := o.enumerate()
			match e.kind {
				.non_enumerable {}
				.empty {
					return make_iterable(fn () ValueIter {
						return empty_iter()
					}, 0)
				}
				.default_ {
					if o.repr() != .plain {
						return make_iterable(fn () ValueIter {
							return empty_iter()
						}, 0)
					}
				}
				.seq {
					l := e.len
					return make_iterable(fn [o, l] () ValueIter {
						mut items := []Value{cap: l}
						for idx := l - 1; idx >= 0; idx-- {
							items << (o.get_value(from_u64(u64(idx))) or { undefined })
						}
						return values_iter(items)
					}, l)
				}
				.str {
					items := e.strs.reverse().map(from_str(it))
					return make_iterable(fn [items] () ValueIter {
						return values_iter(items)
					}, items.len)
				}
				.values {
					items := e.values.reverse()
					return make_iterable(fn [items] () ValueIter {
						return values_iter(items)
					}, items.len)
				}
				.iter, .rev_iter {
					mut it := e.iter
					items := it.collect().reverse()
					return make_iterable(fn [items] () ValueIter {
						return values_iter(items)
					}, items.len)
				}
			}
		}
		else {}
	}
	return new_error(.invalid_operation, 'cannot reverse values of type ${v.kind()}')
}

// call calls the value: a function, a macro or a callable object.
pub fn (v Value) call(mut state State, args []Value) !Value {
	if v.repr == .object {
		o := v.obj or { return error_of(.invalid_operation) }
		return o.call(mut state, args)
	}
	return new_error(.invalid_operation, 'value of type ${v.kind()} is not callable')
}

// call_method calls a method of the value, falling back to the
// environment's unknown_method_callback and then to a callable item of the
// same name.
pub fn (v Value) call_method(mut state State, name string, args []Value) !Value {
	mut failure := error_of(.unknown_method)
	if v.repr == .object {
		o := v.obj or { return error_of(.invalid_operation) }
		if rv := o.call_method(mut state, name, args) {
			return rv
		} else {
			failure = as_template_error(err)
		}
	}
	if failure.kind != .unknown_method {
		return failure
	}
	if callback := state.env.unknown_method_callback {
		if rv := callback(mut state, v, name, args) {
			return rv
		} else {
			callback_err := as_template_error(err)
			if callback_err.kind == .unknown_method {
				failure = callback_err
			} else {
				return callback_err
			}
		}
	}
	if o := v.as_object() {
		if item := o.get_value(from_str(name)) {
			return item.call(mut state, args)
		}
	}
	if failure.detail == none {
		failure.detail = '${v.kind()} has no method named ${name}'
	}
	return failure
}

// get_path reads a dotted path, such as "user.name" or "items.0".
fn (v Value) get_path(path string) !Value {
	mut rv := v
	for part in path.split('.') {
		if is_usize_text(part) {
			rv = rv.get_item_by_index(part.int())!
		} else {
			rv = rv.get_attr(part)!
		}
	}
	return rv
}

fn is_usize_text(s string) bool {
	if s.len == 0 || s.len > 18 {
		return false
	}
	for c in s.bytes() {
		if !c.is_digit() {
			return false
		}
	}
	return true
}

fn (v Value) get_path_or_default(path string, default Value) Value {
	rv := v.get_path(path) or { return default }
	if rv.is_undefined() {
		return default
	}
	return rv
}

fn (v Value) is_loop_object() bool {
	o := v.obj or { return false }
	return o is LoopObject
}
