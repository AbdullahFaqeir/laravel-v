module jinja

// The format filter (printf-style), as MiniJinja's format_utils. Ported in
// full later; for now a minimal %s/%d printf.
fn filter_format(mut state State, args []Value) !Value {
	mut a := new_args(args, false)
	format_str := a.value()!
	rest := a.rest()
	s := format_str.as_str() or { return new_error(.invalid_operation, 'value is not a string') }
	return from_str(printf_basic(s, rest)!)
}

fn printf_basic(f string, args []Value) !string {
	mut out := []u8{}
	mut ai := 0
	mut i := 0
	for i < f.len {
		c := f[i]
		if c == `%` && i + 1 < f.len {
			n := f[i + 1]
			if n == `%` {
				out << `%`
				i += 2
				continue
			}
			if ai >= args.len {
				return new_error(.invalid_operation, 'missing argument')
			}
			out << args[ai].display().bytes()
			ai++
			i += 2
			continue
		}
		out << c
		i++
	}
	return out.bytestr()
}
