module jinja

// The built-in global functions, as MiniJinja's functions module.

fn builtin_globals() map[string]Value {
	mut rv := map[string]Value{}
	rv['range'] = from_function('minijinja::functions::builtins::range', fn_range)
	rv['dict'] = from_function('minijinja::functions::builtins::dict', fn_dict)
	rv['debug'] = from_function('minijinja::functions::builtins::debug', fn_debug)
	rv['namespace'] = from_function('minijinja::functions::builtins::namespace', fn_namespace)
	return rv
}

fn fn_range(mut state State, args []Value) !Value {
	mut a := new_args(args, false)
	lower := arg_isize(a.value()!)!
	upper := if u := a.opt() { ?i64(arg_isize(u)!) } else { ?i64(none) }
	step := if s := a.opt() { ?i64(arg_isize(s)!) } else { ?i64(none) }
	a.done()!
	mut start := i64(0)
	mut end := lower
	if u := upper {
		start = lower
		end = u
	}
	mut items := []i64{}
	st := step or { 1 }
	if st == 0 {
		return new_error(.invalid_operation, 'cannot create range with step of 0')
	}
	mut count := i64(0)
	if st > 0 {
		count = if end > start { (end - start + st - 1) / st } else { 0 }
	} else {
		count = if start > end { (start - end + (-st) - 1) / (-st) } else { 0 }
	}
	if count > 100000 {
		return new_error(.invalid_operation, 'range has too many elements')
	}
	for i in 0 .. count {
		items << start + i * st
	}
	values := items.map(from_i64(it))
	return make_iterable(fn [values] () ValueIter {
		return values_iter(values)
	}, values.len)
}

fn fn_dict(mut state State, args []Value) !Value {
	mut a := new_args(args, true)
	value := a.opt()
	a.done()!
	mut rv := new_value_map()
	if v := value {
		if o := v.as_object() {
			if o.repr() != .map {
				return error_of(.invalid_operation)
			}
			for p in object_try_iter_pairs(o) or { []Pair{} } {
				rv.insert(p.key, p.value)
			}
		} else {
			return error_of(.invalid_operation)
		}
	}
	update := a.kwargs.m
	if update.len() > 0 {
		for i, k in update.keys {
			rv.insert(k, update.vals[i])
		}
	}
	return from_map(rv)
}

fn fn_debug(mut state State, args []Value) !Value {
	if args.len == 0 {
		return from_str(state.debug())
	}
	if args.len == 1 {
		return from_str(pretty_debug(args[0], 0))
	}
	return from_str(pretty_list(args, 0))
}

fn fn_namespace(mut state State, args []Value) !Value {
	mut a := new_args(args, false)
	defaults := a.opt()
	a.done()!
	mut ns := &NamespaceObject{}
	if d := defaults {
		mut ok := false
		if o := d.as_object() {
			if o.repr() == .map {
				if pairs := object_try_iter_pairs(o) {
					ok = true
					for p in pairs {
						if k := p.key.as_str() {
							ns.set_value(k, p.value)
						}
					}
				}
			}
		}
		if !ok {
			return new_error(.invalid_operation, 'expected object or keyword arguments, got ${d.kind()}')
		}
	}
	return from_object(ns)
}
