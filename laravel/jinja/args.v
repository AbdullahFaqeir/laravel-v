module jinja

// Reading the arguments of filters, tests and functions, as MiniJinja's
// value::argtypes.

// Kwargs are the keyword arguments of a call, which track which ones the
// callee read.
@[heap]
pub struct Kwargs {
pub:
	m ValueMap
mut:
	used map[string]bool
}

// extract_kwargs returns the keyword arguments a value carries.
fn extract_kwargs(v Value) ?&Kwargs {
	o := v.as_object()?
	if o is KwargsObject {
		return &Kwargs{
			m: o.m
		}
	}
	return none
}

fn empty_kwargs() &Kwargs {
	return &Kwargs{}
}

// peek returns a keyword argument without marking it used.
pub fn (k &Kwargs) peek(key string) ?Value {
	return k.m.get(from_str(key))
}

pub fn (k &Kwargs) has(key string) bool {
	return k.m.contains(from_str(key))
}

// get returns a keyword argument and marks it used.
pub fn (mut k Kwargs) get(key string) ?Value {
	v := k.m.get(from_str(key))?
	k.used[key] = true
	return v
}

// get_opt is get for an Option<T> argument: none and undefined are none.
fn (mut k Kwargs) get_opt(key string) ?Value {
	v := k.get(key)?
	if v.is_none() || v.is_undefined() {
		return none
	}
	return v
}

// get_bool_or reads an Option<bool> keyword argument, with a default.
fn (mut k Kwargs) get_bool_or(key string, default bool) !bool {
	v := k.get_opt(key) or { return default }
	if v.repr != .bool {
		return unsupported_conversion(v.kind(), 'bool')
	}
	return v.flag
}

// get_str_opt reads an Option<&str> keyword argument, and false when it
// is missing.
fn (mut k Kwargs) get_str_opt(key string) !(string, bool) {
	v := k.get_opt(key) or { return '', false }
	s := v.as_str() or { return new_error(.invalid_operation, 'value is not a string') }
	return s, true
}

fn (mut k Kwargs) get_usize_or(key string, default int) !int {
	v := k.get_opt(key) or { return default }
	return v.as_usize() or { return unsupported_conversion(v.kind(), 'usize') }
}

// assert_all_used fails when the callee left a keyword argument unread.
pub fn (k &Kwargs) assert_all_used() ! {
	for key in k.m.keys {
		if s := key.as_str() {
			if s !in k.used {
				return new_error(.too_many_arguments, "unknown keyword argument '${s}'")
			}
		} else {
			return new_error(.invalid_operation, 'non string keys passed to kwargs')
		}
	}
}

// Args reads a call's arguments one at a time.
struct Args {
mut:
	values []Value
	idx    int
	kwargs &Kwargs = unsafe { nil }
}

// new_args splits off trailing keyword arguments when with_kwargs is set,
// as a function whose last parameter is Kwargs reads them.
fn new_args(values []Value, with_kwargs bool) Args {
	mut a := Args{
		values: values
	}
	if with_kwargs {
		if values.len > 0 {
			if kw := extract_kwargs(values.last()) {
				a.kwargs = kw
				a.values = values[..values.len - 1]
				return a
			}
		}
		a.kwargs = empty_kwargs()
	}
	return a
}

// value reads a required argument.
fn (mut a Args) value() !Value {
	if a.idx >= a.values.len {
		return error_of(.missing_argument)
	}
	v := a.values[a.idx]
	a.idx++
	return v
}

// opt reads an Option<T> argument: missing, none and undefined are none.
fn (mut a Args) opt() ?Value {
	if a.idx >= a.values.len {
		return none
	}
	v := a.values[a.idx]
	a.idx++
	if v.is_none() || v.is_undefined() {
		return none
	}
	return v
}

// rest reads the remaining arguments.
fn (mut a Args) rest() []Value {
	rv := a.values[a.idx..].clone()
	a.idx = a.values.len
	return rv
}

// done fails when arguments are left over.
fn (a &Args) done() ! {
	if a.idx < a.values.len {
		return error_of(.too_many_arguments)
	}
}

// value_to_string_cow is how a Cow<str> argument reads a value.
fn value_to_cow_str(v Value) !string {
	return match v.repr {
		.string {
			v.s
		}
		.u64, .i64 {
			v.display()
		}
		.bool {
			if v.flag { 'True' } else { 'False' }
		}
		else {
			if v.is_kwargs() {
				return new_error(.invalid_operation, 'cannot convert kwargs to string')
			}
			v.display()
		}
	}
}

// StringInput is a string argument that remembers whether it was safe.
struct StringInput {
	s    string
	safe bool
}

fn string_input(v Value) !StringInput {
	return StringInput{value_to_cow_str(v)!, v.is_safe()}
}

// string_input_checked is a StringInput read with the state, which fails
// on undefined in strict mode.
fn string_input_checked(state &State, v Value) !StringInput {
	state.undefined_behavior().assert_value_not_undefined(v)!
	return string_input(v)
}

fn (s StringInput) preserve_safety(out string) Value {
	if s.safe {
		return from_safe_string(out)
	}
	return from_str(out)
}

fn (s StringInput) format(mut state State) !string {
	if s.safe {
		return s.s
	}
	escaped := filter_escape(mut state, from_str(s.s))!
	return escaped.s
}

// arg_str is how a &str argument reads a value.
fn arg_str(v Value) !string {
	return v.as_str() or { new_error(.invalid_operation, 'value is not a string') }
}

// arg_string is how a String argument reads a value: any value as text.
fn arg_string(v Value) !string {
	if v.is_kwargs() {
		return new_error(.invalid_operation, 'cannot convert kwargs to string')
	}
	return v.display()
}

fn arg_usize(v Value) !int {
	return v.as_usize() or { return unsupported_conversion(v.kind(), 'usize') }
}

fn arg_i64(v Value) !i64 {
	return v.as_i64() or { return unsupported_conversion(v.kind(), 'i64') }
}

fn arg_bool(v Value) !bool {
	if v.repr != .bool {
		return unsupported_conversion(v.kind(), 'bool')
	}
	return v.flag
}

// arg_isize reads an isize argument.
fn arg_isize(v Value) !i64 {
	return v.as_i64() or { return unsupported_conversion(v.kind(), 'isize') }
}

fn arg_i32(v Value) !i64 {
	i := v.as_i64() or { return unsupported_conversion(v.kind(), 'i32') }
	if i < -2147483648 || i > 2147483647 {
		return unsupported_conversion(v.kind(), 'i32')
	}
	return i
}

// string_arg reads an argument as a Rust filter's String parameter does:
// any value as its text, except undefined in strict and semi-strict mode.
pub fn string_arg(state &State, v Value) !string {
	state.undefined_behavior().assert_value_not_undefined(v)!
	return arg_string(v)
}

// string_list_arg reads a sequence argument as a Vec<String> parameter
// does, each item as string_arg reads it.
pub fn string_list_arg(state &State, v Value) ![]string {
	o := v.as_object() or { return new_error(.invalid_operation, 'not iterable') }
	if o.repr() !in [.seq, .iterable] {
		return new_error(.invalid_operation, 'not iterable')
	}
	mut it := object_try_iter(o) or { return new_error(.invalid_operation, 'not iterable') }
	mut rv := []string{}
	for {
		item := it.next() or { break }
		rv << string_arg(state, item)!
	}
	return rv
}

// string_rest_args reads the remaining arguments as a Rest<String>
// parameter does.
pub fn string_rest_args(state &State, values []Value) ![]string {
	mut rv := []string{}
	for v in values {
		rv << string_arg(state, v)!
	}
	return rv
}

// split_kwargs splits a call's arguments into its positional arguments and
// its keyword arguments, which come last.
pub fn split_kwargs(args []Value) ([]Value, &Kwargs) {
	if args.len > 0 {
		if k := extract_kwargs(args.last()) {
			return args[..args.len - 1], k
		}
	}
	return args, empty_kwargs()
}

// keys lists the keyword arguments' names.
pub fn (k &Kwargs) keys() []string {
	mut names := []string{}
	for key in k.m.keys {
		if s := key.as_str() {
			names << s
		}
	}
	return names
}
