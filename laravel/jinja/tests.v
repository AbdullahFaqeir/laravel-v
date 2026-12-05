module jinja

// The built-in tests, as MiniJinja's tests module.

fn builtin_tests() map[string]Value {
	mut rv := map[string]Value{}
	rv['undefined'] = test_fn('minijinja::tests::is_undefined', fn (v Value) bool {
		return v.is_undefined()
	})
	rv['defined'] = test_fn('minijinja::tests::is_defined', fn (v Value) bool {
		return !v.is_undefined()
	})
	rv['none'] = test_fn('minijinja::tests::is_none', fn (v Value) bool {
		return v.is_none()
	})
	is_safe := test_fn('minijinja::tests::is_safe', fn (v Value) bool {
		return v.is_safe()
	})
	rv['safe'] = is_safe
	rv['escaped'] = is_safe
	rv['boolean'] = test_fn('minijinja::tests::builtins::is_boolean', fn (v Value) bool {
		return v.kind() == .bool
	})
	rv['odd'] = test_fn('minijinja::tests::builtins::is_odd', fn (v Value) bool {
		i := v.to_i128() or { return false }
		_, r := euclid_div_rem(i, big_two)
		return !big_is_zero(r)
	})
	rv['even'] = test_fn('minijinja::tests::builtins::is_even', fn (v Value) bool {
		i := v.to_i128() or { return false }
		_, r := euclid_div_rem(i, big_two)
		return big_is_zero(r)
	})
	rv['divisibleby'] = test2('minijinja::tests::builtins::is_divisibleby', fn (v Value, other Value) !bool {
		c := coerce(v, other, false) or { return false }
		return match c.kind {
			.i128 {
				if big_is_zero(c.ib) {
					false
				} else {
					_, r := c.ia.abs().div_mod(c.ib.abs())
					big_is_zero(r)
				}
			}
			.f64 {
				fmod_rust(c.fa, c.fb) == 0.0
			}
			.str {
				false
			}
		}
	})
	rv['number'] = test_fn('minijinja::tests::builtins::is_number', fn (v Value) bool {
		return v.kind() == .number
	})
	is_integer := test_fn('minijinja::tests::builtins::is_integer', fn (v Value) bool {
		return v.is_integer()
	})
	rv['integer'] = is_integer
	rv['int'] = is_integer
	rv['float'] = test_fn('minijinja::tests::builtins::is_float', fn (v Value) bool {
		return v.repr == .f64
	})
	rv['string'] = test_fn('minijinja::tests::builtins::is_string', fn (v Value) bool {
		return v.kind() == .string
	})
	rv['sequence'] = test_fn('minijinja::tests::builtins::is_sequence', fn (v Value) bool {
		return v.kind() == .seq
	})
	rv['iterable'] = test_fn('minijinja::tests::builtins::is_iterable', fn (v Value) bool {
		_ := v.try_iter() or { return false }
		return true
	})
	rv['mapping'] = test_fn('minijinja::tests::builtins::is_mapping', fn (v Value) bool {
		return v.kind() == .map
	})
	rv['startingwith'] = test2('minijinja::tests::builtins::is_startingwith', fn (v Value, other Value) !bool {
		return value_to_cow_str(v)!.starts_with(value_to_cow_str(other)!)
	})
	rv['endingwith'] = test2('minijinja::tests::builtins::is_endingwith', fn (v Value, other Value) !bool {
		return value_to_cow_str(v)!.ends_with(value_to_cow_str(other)!)
	})
	rv['lower'] = test_str('minijinja::tests::builtins::is_lower', fn (s string) bool {
		for r in s.runes() {
			if !is_lowercase(r) {
				return false
			}
		}
		return true
	})
	rv['upper'] = test_str('minijinja::tests::builtins::is_upper', fn (s string) bool {
		for r in s.runes() {
			if !is_uppercase(r) {
				return false
			}
		}
		return true
	})
	rv['sameas'] = test2('minijinja::tests::builtins::is_sameas', fn (v Value, other Value) !bool {
		a := v.as_object()
		b := other.as_object()
		if x := a {
			if y := b {
				return same_object(x, y)
			}
			return false
		}
		if _ := b {
			return false
		}
		if v.kind() != other.kind() || v.is_integer() != other.is_integer() {
			return false
		}
		return values_equal(v, other)
	})
	is_eq := test2('minijinja::tests::builtins::is_eq', fn (v Value, other Value) !bool {
		return values_equal(v, other)
	})
	rv['eq'] = is_eq
	rv['equalto'] = is_eq
	rv['=='] = is_eq
	is_ne := test2('minijinja::tests::builtins::is_ne', fn (v Value, other Value) !bool {
		return !values_equal(v, other)
	})
	rv['ne'] = is_ne
	rv['!='] = is_ne
	is_lt := test2('minijinja::tests::builtins::is_lt', fn (v Value, other Value) !bool {
		return compare_values(v, other) < 0
	})
	rv['lt'] = is_lt
	rv['lessthan'] = is_lt
	rv['<'] = is_lt
	is_le := test2('minijinja::tests::builtins::is_le', fn (v Value, other Value) !bool {
		return compare_values(v, other) <= 0
	})
	rv['le'] = is_le
	rv['<='] = is_le
	is_gt := test2('minijinja::tests::builtins::is_gt', fn (v Value, other Value) !bool {
		return compare_values(v, other) > 0
	})
	rv['gt'] = is_gt
	rv['greaterthan'] = is_gt
	rv['>'] = is_gt
	is_ge := test2('minijinja::tests::builtins::is_ge', fn (v Value, other Value) !bool {
		return compare_values(v, other) >= 0
	})
	rv['ge'] = is_ge
	rv['>='] = is_ge
	rv['in'] = from_function('minijinja::tests::builtins::is_in', fn (mut state State, args []Value) !Value {
		mut a := new_args(args, false)
		value := a.value()!
		other := a.value()!
		a.done()!
		state.undefined_behavior().assert_iterable(other)!
		r := op_contains(other, value) or { return from_bool(false) }
		return from_bool(r.is_true())
	})
	rv['true'] = test_fn('minijinja::tests::builtins::is_true', fn (v Value) bool {
		return v.repr == .bool && v.flag
	})
	rv['false'] = test_fn('minijinja::tests::builtins::is_false', fn (v Value) bool {
		return v.repr == .bool && !v.flag
	})
	rv['filter'] = from_function('minijinja::tests::builtins::is_filter', fn (mut state State, args []Value) !Value {
		mut a := new_args(args, false)
		name := arg_str(a.value()!)!
		a.done()!
		return from_bool(state.env.get_filter(name) != none)
	})
	rv['test'] = from_function('minijinja::tests::builtins::is_test', fn (mut state State, args []Value) !Value {
		mut a := new_args(args, false)
		name := arg_str(a.value()!)!
		a.done()!
		return from_bool(state.env.get_test(name) != none)
	})
	return rv
}

const big_two = parse_big('2')

// test_fn wraps a test of one value.
fn test_fn(name string, f fn (v Value) bool) Value {
	return from_function(name, fn [f] (mut state State, args []Value) !Value {
		mut a := new_args(args, false)
		v := a.value()!
		a.done()!
		return from_bool(f(v))
	})
}

fn test2(name string, f fn (v Value, other Value) !bool) Value {
	return from_function(name, fn [f] (mut state State, args []Value) !Value {
		mut a := new_args(args, false)
		v := a.value()!
		other := a.value()!
		a.done()!
		return from_bool(f(v, other)!)
	})
}

fn test_str(name string, f fn (s string) bool) Value {
	return from_function(name, fn [f] (mut state State, args []Value) !Value {
		mut a := new_args(args, false)
		s := arg_str(a.value()!)!
		a.done()!
		return from_bool(f(s))
	})
}

// fmod_rust is Rust's f64 %: the remainder with the dividend's sign.
fn fmod_rust(a f64, b f64) f64 {
	return a - b * f64(i64(a / b))
}
