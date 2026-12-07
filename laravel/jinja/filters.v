module jinja

import math
import math.big
import strings
import laravel.unicode

// The built-in filters, as MiniJinja's filters module.

fn builtin_filters() map[string]Value {
	mut rv := map[string]Value{}
	rv['safe'] = from_function('minijinja::filters::safe', fn (mut state State, args []Value) !Value {
		mut a := new_args(args, false)
		s := arg_string(a.value()!)!
		a.done()!
		return from_safe_string(s)
	})
	escape := from_function('minijinja::filters::escape', fn (mut state State, args []Value) !Value {
		mut a := new_args(args, false)
		v := a.value()!
		a.done()!
		return filter_escape(mut state, v)
	})
	rv['escape'] = escape
	rv['e'] = escape
	rv['lower'] = string_filter('minijinja::filters::builtins::lower', fn (s string) string {
		return rust_to_lowercase(s)
	})
	rv['upper'] = string_filter('minijinja::filters::builtins::upper', fn (s string) string {
		return rust_to_uppercase(s)
	})
	rv['title'] = from_function('minijinja::filters::builtins::title', fn (mut state State, args []Value) !Value {
		mut a := new_args(args, false)
		v := value_to_cow_str(a.value()!)!
		a.done()!
		mut out := strings.new_builder(v.len)
		mut capitalize := true
		for r in v.runes() {
			if is_ascii_punct(r) || is_whitespace(r) {
				out.write_string(r.str())
				capitalize = true
			} else if capitalize {
				out.write_string(rust_to_uppercase(r.str()))
				capitalize = false
			} else {
				out.write_string(rust_to_lowercase(r.str()))
			}
		}
		return from_str(out.str())
	})
	rv['capitalize'] = string_filter('minijinja::filters::builtins::capitalize', fn (s string) string {
		runes := s.runes()
		if runes.len == 0 {
			return ''
		}
		return rust_to_uppercase(runes[0].str()) + rust_to_lowercase(runes[1..].string())
	})
	rv['replace'] = from_function('minijinja::filters::builtins::replace', filter_replace)
	length := from_function('minijinja::filters::builtins::length', fn (mut state State, args []Value) !Value {
		mut a := new_args(args, false)
		v := a.value()!
		a.done()!
		n := v.len() or {
			return new_error(.invalid_operation, 'cannot calculate length of value of type ${v.kind()}')
		}
		return from_u64(u64(n))
	})
	rv['length'] = length
	rv['count'] = length
	rv['dictsort'] = from_function('minijinja::filters::builtins::dictsort', filter_dictsort)
	rv['items'] = from_function('minijinja::filters::builtins::items', fn (mut state State, args []Value) !Value {
		mut a := new_args(args, false)
		v := a.value()!
		a.done()!
		if v.kind() != .map {
			return new_error(.invalid_operation, 'cannot convert value into pairs')
		}
		o := v.as_object() or { return error_of(.invalid_operation) }
		size := object_len(o) or { -1 }
		return make_iterable(fn [o] () ValueIter {
			pairs := object_try_iter_pairs(o) or { []Pair{} }
			return values_iter(pairs.map(from_seq([it.key, it.value])))
		}, size)
	})
	rv['reverse'] = from_function('minijinja::filters::builtins::reverse', fn (mut state State, args []Value) !Value {
		mut a := new_args(args, false)
		v := a.value()!
		a.done()!
		if v.kind() == .string {
			out := v.s.runes().reverse().string()
			return if v.is_safe() { from_safe_string(out) } else { from_str(out) }
		}
		return v.reverse()
	})
	rv['trim'] = from_function('minijinja::filters::builtins::trim', fn (mut state State, args []Value) !Value {
		mut a := new_args(args, false)
		input := string_input_checked(state, a.value()!)!
		chars := if c := a.opt() { ?string(value_to_cow_str(c)!) } else { ?string(none) }
		a.done()!
		out := if c := chars { trim_matches(input.s, c.runes()) } else { trim(input.s) }
		return input.preserve_safety(out)
	})
	rv['join'] = from_function('minijinja::filters::builtins::join', filter_join)
	rv['split'] = from_function('minijinja::filters::builtins::split', filter_split)
	rv['lines'] = from_function('minijinja::filters::builtins::lines', fn (mut state State, args []Value) !Value {
		mut a := new_args(args, false)
		v := a.value()!
		a.done()!
		s := arc_str(v)!
		preserve := v.kind() == .string && v.is_safe()
		return from_seq(rust_lines(s).map(if preserve { from_safe_string(it) } else { from_str(it) }))
	})
	default := from_function('minijinja::filters::builtins::default', fn (mut state State, args []Value) !Value {
		mut a := new_args(args, false)
		value := a.value()!
		rest := a.rest()
		if rest.len > 2 {
			return error_of(.too_many_arguments)
		}
		other := if rest.len > 0 { rest[0] } else { from_str('') }
		lax := if rest.len > 1 { state.undefined_behavior().is_true(rest[1])! } else { false }
		if value.is_undefined() || (lax && !value.is_true()) {
			return other
		}
		return value
	})
	rv['default'] = default
	rv['d'] = default
	rv['round'] = from_function('minijinja::filters::builtins::round', fn (mut state State, args []Value) !Value {
		mut a := new_args(args, false)
		value := a.value()!
		precision := if p := a.opt() { arg_i32(p)! } else { i64(0) }
		a.done()!
		match value.repr {
			.i64, .i128, .u64, .u128 {
				return value
			}
			.f64 {
				x := math.pow(10.0, f64(precision))
				return from_f64(math.round(x * value.f) / x)
			}
			else {
				return new_error(.invalid_operation, 'cannot round value (${value.kind()})')
			}
		}
	})
	rv['abs'] = from_function('minijinja::filters::builtins::abs', fn (mut state State, args []Value) !Value {
		mut a := new_args(args, false)
		value := a.value()!
		a.done()!
		match value.repr {
			.u64, .u128 {
				return value
			}
			.i64 {
				if value.i == min_i64 {
					return from_i128(big.integer_from_i64(value.i).abs())
				}
				return from_i64(if value.i < 0 { -value.i } else { value.i })
			}
			.i128 {
				if value.wide == i128_min {
					return new_error(.invalid_operation, 'overflow on abs')
				}
				return from_i128(value.wide.abs())
			}
			.f64 {
				return from_f64(math.abs(value.f))
			}
			else {
				return new_error(.invalid_operation, 'cannot get absolute value')
			}
		}
	})
	rv['int'] = from_function('minijinja::filters::builtins::int', filter_int)
	rv['float'] = from_function('minijinja::filters::builtins::float', filter_float)
	rv['attr'] = from_function('minijinja::filters::builtins::attr', fn (mut state State, args []Value) !Value {
		mut a := new_args(args, false)
		value := a.value()!
		key := a.value()!
		a.done()!
		return value.get_item(key)
	})
	rv['first'] = from_function('minijinja::filters::builtins::first', fn (mut state State, args []Value) !Value {
		mut a := new_args(args, false)
		value := a.value()!
		a.done()!
		if s := value.as_str() {
			runes := s.runes()
			return if runes.len > 0 { from_char(runes[0]) } else { undefined }
		}
		if o := value.as_object() {
			if mut it := object_try_iter(o) {
				return it.next() or { undefined }
			}
		}
		return new_error(.invalid_operation, 'cannot get first item from value')
	})
	rv['last'] = from_function('minijinja::filters::builtins::last', fn (mut state State, args []Value) !Value {
		mut a := new_args(args, false)
		value := a.value()!
		a.done()!
		if s := value.as_str() {
			runes := s.runes()
			if runes.len == 0 {
				return undefined
			}
			ch := runes.last()
			return if value.is_safe() { from_safe_string(ch.str()) } else { from_char(ch) }
		}
		if value.kind() in [.seq, .iterable] {
			rev := value.reverse()!
			mut it := rev.try_iter()!
			return it.next() or { undefined }
		}
		return new_error(.invalid_operation, 'cannot get last item from value')
	})
	rv['min'] = from_function('minijinja::filters::builtins::min', fn (mut state State, args []Value) !Value {
		return min_max(mut state, args, -1)
	})
	rv['max'] = from_function('minijinja::filters::builtins::max', fn (mut state State, args []Value) !Value {
		return min_max(mut state, args, 1)
	})
	rv['sort'] = from_function('minijinja::filters::builtins::sort', filter_sort)
	rv['list'] = from_function('minijinja::filters::builtins::list', fn (mut state State, args []Value) !Value {
		mut a := new_args(args, false)
		value := a.value()!
		a.done()!
		mut it := state.undefined_behavior().try_iter(value) or {
			return new_error(.invalid_operation, 'cannot convert value to list').with_source(err)
		}
		return from_seq(it.collect())
	})
	rv['string'] = from_function('minijinja::filters::builtins::string', fn (mut state State, args []Value) !Value {
		mut a := new_args(args, false)
		value := a.value()!
		a.done()!
		state.undefined_behavior().assert_value_not_undefined(value)!
		if value.kind() == .string {
			return value
		}
		return from_str(value.display())
	})
	rv['bool'] = from_function('minijinja::filters::builtins::bool', fn (mut state State, args []Value) !Value {
		mut a := new_args(args, false)
		value := a.value()!
		a.done()!
		return from_bool(state.undefined_behavior().is_true(value)!)
	})
	rv['batch'] = from_function('minijinja::filters::builtins::batch', filter_batch)
	rv['slice'] = from_function('minijinja::filters::builtins::slice', filter_slice)
	rv['sum'] = from_function('minijinja::filters::builtins::sum', fn (mut state State, args []Value) !Value {
		mut a := new_args(args, false)
		values := a.value()!
		a.done()!
		mut rv := from_i64(0)
		mut it := state.undefined_behavior().try_iter(values)!
		for {
			value := it.next() or { break }
			if value.is_undefined() {
				state.undefined_behavior().handle_undefined(false)!
				continue
			} else if !value.is_number() {
				return new_error(.invalid_operation, 'can only sum numbers, got ${value.kind()}')
			}
			rv = op_add(rv, value)!
		}
		return rv
	})
	rv['indent'] = from_function('minijinja::filters::builtins::indent', filter_indent)
	rv['select'] = from_function('minijinja::filters::builtins::select', fn (mut state State, args []Value) !Value {
		return select_or_reject_args(mut state, args, false, false)
	})
	rv['reject'] = from_function('minijinja::filters::builtins::reject', fn (mut state State, args []Value) !Value {
		return select_or_reject_args(mut state, args, true, false)
	})
	rv['selectattr'] = from_function('minijinja::filters::builtins::selectattr', fn (mut state State, args []Value) !Value {
		return select_or_reject_args(mut state, args, false, true)
	})
	rv['rejectattr'] = from_function('minijinja::filters::builtins::rejectattr', fn (mut state State, args []Value) !Value {
		return select_or_reject_args(mut state, args, true, true)
	})
	rv['map'] = from_function('minijinja::filters::builtins::map', filter_map)
	rv['groupby'] = from_function('minijinja::filters::builtins::groupby', filter_groupby)
	rv['unique'] = from_function('minijinja::filters::builtins::unique', filter_unique)
	rv['chain'] = from_function('minijinja::filters::builtins::chain', filter_chain)
	rv['zip'] = from_function('minijinja::filters::builtins::zip', filter_zip)
	rv['pprint'] = from_function('minijinja::filters::builtins::pprint', fn (mut state State, args []Value) !Value {
		mut a := new_args(args, false)
		value := a.value()!
		a.done()!
		return from_str(pretty_debug(value, 0))
	})
	rv['format'] = from_function('minijinja::filters::builtins::format', filter_format)
	rv['tojson'] = from_function('minijinja::filters::builtins::tojson', filter_tojson)
	rv['urlencode'] = from_function('minijinja::filters::builtins::urlencode', filter_urlencode)
	return rv
}

// string_filter is a filter of a StringInput that keeps its safety.
fn string_filter(name string, f fn (s string) string) Value {
	return from_function(name, fn [f] (mut state State, args []Value) !Value {
		mut a := new_args(args, false)
		input := string_input_checked(state, a.value()!)!
		a.done()!
		return input.preserve_safety(f(input.s))
	})
}

// filter_escape escapes a value for the current auto-escape mode, or for
// HTML when the template has none.
pub fn filter_escape(mut state State, v Value) !Value {
	if v.is_safe() {
		return v
	}
	mut ae := state.auto_escape
	if ae.kind == .none_ {
		initial := state.env.initial_auto_escape(state.name())
		ae = if initial.kind == .none_ { auto_escape_html } else { initial }
	}
	mut out := new_output()
	if ae.kind == .custom {
		// The formatter reads the mode from the state, so it is set there
		// for the call: the default formatter refuses custom formats.
		saved := state.auto_escape
		state.auto_escape = ae
		defer {
			state.auto_escape = saved
		}
		state.env.format(v, state, mut out)!
	} else {
		write_escaped(mut out, ae, v)!
	}
	return from_safe_string(out.result())
}

fn filter_replace(mut state State, args []Value) !Value {
	mut a := new_args(args, false)
	value := string_input_checked(state, a.value()!)!
	from := string_input_checked(state, a.value()!)!
	to := string_input_checked(state, a.value()!)!
	a.done()!
	safety_aware := state.auto_escape.kind != .none_ && (value.safe || from.safe || to.safe)
	if safety_aware {
		output := value.format(mut state)!.replace(from.s, to.format(mut state)!)
		return from_safe_string(output)
	}
	return from_str(value.s.replace(from.s, to.s))
}

// cmp_helper compares for sorting, case-insensitively for strings unless
// case_sensitive.
fn cmp_helper(a Value, b Value, case_sensitive bool, reverse bool, fold bool) int {
	mut ordering := 0
	if !case_sensitive {
		if sa := a.as_str() {
			if sb := b.as_str() {
				// With unicode on, by Unicode's case folding, as unicase.
				ordering = if fold {
					compare_folded(sa, sb)
				} else {
					cmp_strings(sa.to_lower_ascii(), sb.to_lower_ascii())
				}
				return if reverse { -ordering } else { ordering }
			}
		}
	}
	ordering = compare_values(a, b)
	return if reverse { -ordering } else { ordering }
}

// stable_sort sorts with a comparison, keeping equal items in order, as
// Rust's sort_by does.
fn stable_sort[T](mut items []T, cmp fn (a T, b T) int) {
	// insertion merge sort: a simple stable merge sort.
	if items.len < 2 {
		return
	}
	mid := items.len / 2
	mut left := items[..mid].clone()
	mut right := items[mid..].clone()
	stable_sort(mut left, cmp)
	stable_sort(mut right, cmp)
	mut i := 0
	mut j := 0
	mut k := 0
	for i < left.len && j < right.len {
		if cmp(right[j], left[i]) < 0 {
			items[k] = right[j]
			j++
		} else {
			items[k] = left[i]
			i++
		}
		k++
	}
	for i < left.len {
		items[k] = left[i]
		i++
		k++
	}
	for j < right.len {
		items[k] = right[j]
		j++
		k++
	}
}

fn filter_dictsort(mut state State, args []Value) !Value {
	fold_unicode := state.env.unicode
	mut a := new_args(args, true)
	v := a.value()!
	a.done()!
	mut kwargs := a.kwargs
	if v.kind() != .map {
		return new_error(.invalid_operation, 'cannot convert value into pair list')
	}
	by, _ := kwargs.get_str_opt('by')!
	by_value := by == 'value'
	case_sensitive := kwargs.get_bool_or('case_sensitive', false)!
	reverse := kwargs.get_bool_or('reverse', false)!
	o := v.as_object() or { return error_of(.invalid_operation) }
	mut pairs := object_try_iter_pairs(o) or { []Pair{} }
	stable_sort(mut pairs, fn [by_value, case_sensitive, reverse, fold_unicode] (x Pair, y Pair) int {
		return if by_value {
			cmp_helper(x.value, y.value, case_sensitive, reverse, fold_unicode)
		} else {
			cmp_helper(x.key, y.key, case_sensitive, reverse, fold_unicode)
		}
	})
	kwargs.assert_all_used()!
	return from_seq(pairs.map(from_seq([it.key, it.value])))
}

fn filter_join(mut state State, args []Value) !Value {
	mut a := new_args(args, false)
	value := a.value()!
	joiner_v := a.opt()
	a.done()!
	joiner := if j := joiner_v { ?StringInput(string_input_checked(state, j)!) } else { ?StringInput(none) }
	joiner_str := if j := joiner { j.s } else { '' }
	mut it := value.try_iter() or {
		return new_error(.invalid_operation, 'cannot join value of type ${value.kind()}').with_source(err)
	}
	if state.auto_escape.kind == .none_ {
		return from_str(join_plain(mut it, joiner_str))
	}
	if j := joiner {
		if j.safe {
			return from_safe_string(join_safe(mut state, it.collect(), joiner_str)!)
		}
	}
	items := it.collect()
	if items.any(it.is_safe()) {
		formatted := if j := joiner { j.format(mut state)! } else { '' }
		return from_safe_string(join_safe(mut state, items, formatted)!)
	}
	mut plain := values_iter(items)
	return from_str(join_plain(mut plain, joiner_str))
}

fn join_plain(mut it ValueIter, joiner string) string {
	mut out := strings.new_builder(64)
	mut idx := 0
	for {
		item := it.next() or { break }
		if idx > 0 {
			out.write_string(joiner)
		}
		if s := item.as_str() {
			out.write_string(s)
		} else {
			out.write_string(item.display())
		}
		idx++
	}
	return out.str()
}

fn join_safe(mut state State, items []Value, joiner string) !string {
	mut out := strings.new_builder(64)
	for idx, item in items {
		if idx > 0 {
			out.write_string(joiner)
		}
		if item.is_safe() {
			out.write_string(item.s)
		} else {
			out.write_string(state.format(item)!)
		}
	}
	return out.str()
}

// arc_str is how an Arc<str> argument reads a value: strings and bytes.
fn arc_str(v Value) !string {
	return match v.repr {
		.string { v.s }
		.bytes { utf8_lossy(v.b) }
		else { new_error(.invalid_operation, 'value is not a string') }
	}
}

fn filter_split(mut state State, args []Value) !Value {
	mut a := new_args(args, false)
	value := a.value()!
	sep_v := a.opt()
	max_v := a.opt()
	a.done()!
	s := arc_str(value)!
	sep := if x := sep_v { ?string(arc_str(x)!) } else { ?string(none) }
	maxsplits := if m := max_v {
		n := arg_i64(m)!
		if n >= 0 { ?int(int(n) + 1) } else { ?int(none) }
	} else {
		?int(none)
	}
	preserve := value.kind() == .string && value.is_safe()
	mut parts := []string{}
	if sp := sep {
		if n := maxsplits {
			parts = rust_splitn(s, sp, n)
		} else {
			parts = rust_split(s, sp)
		}
	} else {
		if n := maxsplits {
			parts = splitn_whitespace(s, n)
		} else {
			parts = split_whitespace(s)
		}
	}
	return from_seq(parts.map(if preserve { from_safe_string(it) } else { from_str(it) }))
}

// rust_split is str::split with a string pattern: an empty pattern splits
// around every character.
fn rust_split(s string, sep string) []string {
	if sep.len == 0 {
		mut out := ['']
		for r in s.runes() {
			out << r.str()
		}
		out << ''
		return out
	}
	return s.split(sep)
}

fn rust_splitn(s string, sep string, n int) []string {
	if n <= 0 {
		return []
	}
	all := rust_split(s, sep)
	if all.len <= n {
		return all
	}
	if sep.len == 0 {
		mut out := all[..n - 1].clone()
		// the rest of the string after n - 1 pieces
		mut consumed := 0
		for p in all[..n - 1] {
			consumed += p.len
		}
		out << s[consumed..]
		return out
	}
	mut out := []string{}
	mut rest := s
	for _ in 0 .. n - 1 {
		idx := rest.index(sep) or { break }
		out << rest[..idx]
		rest = rest[idx + sep.len..]
	}
	out << rest
	return out
}

// split_whitespace is str::split_whitespace.
fn split_whitespace(s string) []string {
	mut out := []string{}
	mut start := -1
	mut i := 0
	for i < s.len {
		r, size := decode_rune(s, i)
		if is_whitespace(r) {
			if start >= 0 {
				out << s[start..i]
				start = -1
			}
		} else if start < 0 {
			start = i
		}
		i += size
	}
	if start >= 0 {
		out << s[start..]
	}
	return out
}

// splitn_whitespace is MiniJinja's whitespace split with a limit: the last
// piece keeps the rest of the string.
fn splitn_whitespace(s string, maxsplits int) []string {
	mut out := []string{}
	mut splits := 1
	mut skip_ws := true
	mut split_start := -1
	mut last_split_end := 0
	mut i := 0
	for i < s.len {
		r, size := decode_rune(s, i)
		if splits >= maxsplits && !skip_ws {
			i += size
			continue
		} else if is_whitespace(r) {
			if split_start >= 0 {
				out << s[split_start..i]
				split_start = -1
				last_split_end = i
				splits++
				skip_ws = true
			}
		} else {
			skip_ws = false
			if split_start < 0 {
				split_start = i
				last_split_end = i
			}
		}
		i += size
	}
	rest := s[last_split_end..]
	if rest.len > 0 {
		out << rest
	}
	return out
}

fn trim_matches(s string, chars []rune) string {
	mut runes := s.runes()
	mut start := 0
	mut end := runes.len
	for start < end && runes[start] in chars {
		start++
	}
	for end > start && runes[end - 1] in chars {
		end--
	}
	return runes[start..end].string()
}

fn filter_int(mut state State, args []Value) !Value {
	mut a := new_args(args, false)
	value := a.value()!
	a.done()!
	match value.repr {
		.undefined, .none_ {
			state.undefined_behavior().assert_value_not_undefined(value)!
			return from_i64(0)
		}
		.bool {
			return from_u64(if value.flag { u64(1) } else { u64(0) })
		}
		.u64, .i64, .u128, .i128 {
			return value
		}
		.f64 {
			return from_i128(f64_as_i128(value.f))
		}
		.string {
			s := value.s
			if i := parse_rust_i128(s) {
				return from_i128(i)
			}
			f := parse_rust_f64(s) or { return new_error(.invalid_operation, 'invalid float literal') }
			return from_i128(f64_as_i128(f))
		}
		.bytes, .object {
			return new_error(.invalid_operation, 'cannot convert ${value.kind()} to integer')
		}
		.invalid {
			return value.validate()
		}
	}
}

fn filter_float(mut state State, args []Value) !Value {
	mut a := new_args(args, false)
	value := a.value()!
	a.done()!
	match value.repr {
		.undefined, .none_ {
			state.undefined_behavior().assert_value_not_undefined(value)!
			return from_f64(0.0)
		}
		.bool {
			return from_f64(if value.flag { 1.0 } else { 0.0 })
		}
		.string {
			f := parse_rust_f64(value.s) or {
				return new_error(.invalid_operation, 'invalid float literal')
			}
			return from_f64(f)
		}
		.invalid {
			return value.validate()
		}
		else {
			f := value.as_f64(true) or {
				return new_error(.invalid_operation, 'cannot convert ${value.kind()} to float')
			}
			return from_f64(f)
		}
	}
}

// f64_as_i128 is Rust's saturating `f as i128`.
fn f64_as_i128(f f64) big.Integer {
	if math.is_nan(f) {
		return big.zero_int
	}
	if f >= 1.7014118346046923e38 {
		return i128_max
	}
	if f <= -1.7014118346046923e38 {
		return i128_min
	}
	return f64_trunc_to_big(math.trunc(f))
}

// parse_rust_i128 is str::parse::<i128>: an optional sign and digits.
fn parse_rust_i128(s string) ?big.Integer {
	mut t := s
	mut neg := false
	if t.starts_with('+') {
		t = t[1..]
	} else if t.starts_with('-') {
		t = t[1..]
		neg = true
	}
	if t.len == 0 {
		return none
	}
	for c in t.bytes() {
		if !c.is_digit() {
			return none
		}
	}
	mut v := parse_big(t)
	if neg {
		v = v.neg()
	}
	if !fits_i128(v) {
		return none
	}
	return v
}

// parse_rust_f64 is str::parse::<f64>: decimal floats with an optional
// sign, and inf, infinity and nan in any case.
fn parse_rust_f64(s string) ?f64 {
	mut t := s
	mut neg := false
	if t.starts_with('+') {
		t = t[1..]
	} else if t.starts_with('-') {
		t = t[1..]
		neg = true
	}
	lower := t.to_lower_ascii()
	if lower == 'inf' || lower == 'infinity' {
		return if neg { math.inf(-1) } else { math.inf(1) }
	}
	if lower == 'nan' {
		return math.nan()
	}
	mut i := 0
	mut digits := 0
	for i < t.len && t[i].is_digit() {
		i++
		digits++
	}
	if i < t.len && t[i] == `.` {
		i++
		for i < t.len && t[i].is_digit() {
			i++
			digits++
		}
	}
	if digits == 0 {
		return none
	}
	if i < t.len && (t[i] == `e` || t[i] == `E`) {
		i++
		if i < t.len && (t[i] == `+` || t[i] == `-`) {
			i++
		}
		mut exp_digits := 0
		for i < t.len && t[i].is_digit() {
			i++
			exp_digits++
		}
		if exp_digits == 0 {
			return none
		}
	}
	if i != t.len {
		return none
	}
	f := t.f64()
	return if neg { -f } else { f }
}

fn min_max(mut state State, args []Value, dir int) !Value {
	mut a := new_args(args, false)
	value := a.value()!
	a.done()!
	mut it := state.undefined_behavior().try_iter(value) or {
		return new_error(.invalid_operation, 'cannot convert value to list').with_source(err)
	}
	mut best := ?Value(none)
	for {
		item := it.next() or { break }
		if b := best {
			c := compare_values(item, b)
			// Rust's Iterator::min keeps the first of equal items and max
			// the last.
			if (dir < 0 && c < 0) || (dir > 0 && c >= 0) {
				best = item
			}
		} else {
			best = item
		}
	}
	return best or { undefined }
}

fn filter_sort(mut state State, args []Value) !Value {
	fold_unicode := state.env.unicode
	mut a := new_args(args, true)
	value := a.value()!
	a.done()!
	mut kwargs := a.kwargs
	mut it := state.undefined_behavior().try_iter(value) or {
		return new_error(.invalid_operation, 'cannot convert value to list').with_source(err)
	}
	mut items := it.collect()
	case_sensitive := kwargs.get_bool_or('case_sensitive', false)!
	reverse := kwargs.get_bool_or('reverse', false)!
	attr, has_attr := kwargs.get_str_opt('attribute')!
	if has_attr {
		mut keys := []string{}
		for key in attr.split(',') {
			if key.len > 0 {
				keys << trim(key)
			}
		}
		if keys.len > 1 {
			stable_sort(mut items, fn [keys, case_sensitive, reverse, fold_unicode] (x Value, y Value) int {
				ka := from_seq(keys.map(x.get_path_or_default(it, undefined)))
				kb := from_seq(keys.map(y.get_path_or_default(it, undefined)))
				return cmp_helper(ka, kb, case_sensitive, reverse, fold_unicode)
			})
		} else {
			key := if keys.len > 0 { keys[0] } else { attr }
			stable_sort(mut items, fn [key, case_sensitive, reverse, fold_unicode] (x Value, y Value) int {
				pa := x.get_path(key) or { return 0 }
				pb := y.get_path(key) or { return 0 }
				return cmp_helper(pa, pb, case_sensitive, reverse, fold_unicode)
			})
		}
	} else {
		stable_sort(mut items, fn [case_sensitive, reverse, fold_unicode] (x Value, y Value) int {
			return cmp_helper(x, y, case_sensitive, reverse, fold_unicode)
		})
	}
	kwargs.assert_all_used()!
	return from_seq(items)
}

fn filter_slice(mut state State, args []Value) !Value {
	mut a := new_args(args, false)
	value := a.value()!
	count := arg_usize(a.value()!)!
	fill_with := a.opt()
	a.done()!
	if count == 0 {
		return new_error(.invalid_operation, 'count cannot be 0')
	}
	mut it := state.undefined_behavior().try_iter(value)!
	items := it.collect()
	len := items.len
	items_per_slice := len / count
	slices_with_extra := len % count
	mut offset := 0
	mut rv := []Value{}
	for slice in 0 .. count {
		start := offset + slice * items_per_slice
		if slice < slices_with_extra {
			offset++
		}
		end := offset + (slice + 1) * items_per_slice
		mut tmp := items[start..end].clone()
		if filler := fill_with {
			if slice >= slices_with_extra {
				tmp << filler
			}
		}
		rv << from_seq(tmp)
	}
	return from_seq(rv)
}

fn filter_batch(mut state State, args []Value) !Value {
	mut a := new_args(args, false)
	value := a.value()!
	count := arg_usize(a.value()!)!
	fill_with := a.opt()
	a.done()!
	if count == 0 {
		return new_error(.invalid_operation, 'count cannot be 0')
	}
	mut rv := []Value{}
	mut tmp := []Value{}
	mut it := state.undefined_behavior().try_iter(value)!
	for {
		item := it.next() or { break }
		if tmp.len == count {
			rv << from_seq(tmp)
			tmp = []Value{}
		}
		tmp << item
	}
	if tmp.len > 0 {
		if filler := fill_with {
			for tmp.len < count {
				tmp << filler
			}
		}
		rv << from_seq(tmp)
	}
	return from_seq(rv)
}

fn filter_tojson(mut state State, args []Value) !Value {
	mut a := new_args(args, true)
	value := a.value()!
	indent_arg := a.opt()
	a.done()!
	mut kwargs := a.kwargs
	indent_v := if i := indent_arg { ?Value(i) } else { kwargs.get_opt('indent') }
	mut indent := -1
	if v := indent_v {
		if v.repr == .bool {
			indent = if v.flag { 2 } else { -1 }
		} else {
			indent = arg_usize(v)!
		}
	}
	kwargs.assert_all_used()!
	s := to_json(value, indent) or {
		return new_error(.invalid_operation, 'cannot serialize to JSON').with_source(err)
	}
	mut out := strings.new_builder(s.len)
	for c in s.bytes() {
		match c {
			`<` { out.write_string('\\u003c') }
			`>` { out.write_string('\\u003e') }
			`&` { out.write_string('\\u0026') }
			`'` { out.write_string('\\u0027') }
			else { out.write_u8(c) }
		}
	}
	return from_safe_string(out.str())
}

fn filter_indent(mut state State, args []Value) !Value {
	mut a := new_args(args, true)
	input := string_input_checked(state, a.value()!)!
	width_arg := a.opt()
	first_arg := a.opt()
	blank_arg := a.opt()
	a.done()!
	mut kwargs := a.kwargs
	width := if w := width_arg { arg_usize(w)! } else { kwargs.get_usize_or('width', 4)! }
	indent_first_line := if f := first_arg {
		arg_bool(f)!
	} else {
		kwargs.get_bool_or('first', false)!
	}
	indent_blank_lines := if b := blank_arg {
		arg_bool(b)!
	} else {
		kwargs.get_bool_or('blank', false)!
	}
	kwargs.assert_all_used()!
	text := strip_trailing_newline(input.s)
	indent_with := ' '.repeat(width)
	mut output := strings.new_builder(text.len + 16)
	parts := text.split('\n')
	mut start := 0
	if !indent_first_line {
		output.write_string(parts[0])
		output.write_u8(`\n`)
		start = 1
	}
	for line in parts[start..] {
		if line.len == 0 {
			if indent_blank_lines {
				output.write_string(indent_with)
			}
		} else {
			output.write_string(indent_with)
			output.write_string(line)
		}
		output.write_u8(`\n`)
	}
	result := output.str()
	return input.preserve_safety(strip_trailing_newline(result))
}

fn strip_trailing_newline(s string) string {
	mut t := s
	if t.ends_with('\n') {
		t = t[..t.len - 1]
	}
	if t.ends_with('\r') {
		t = t[..t.len - 1]
	}
	return t
}

// percent_encode encodes everything but letters, digits and / . - _ , as
// MiniJinja's urlencode set.
fn percent_encode(b []u8) string {
	mut out := strings.new_builder(b.len)
	for c in b {
		if c.is_letter() || c.is_digit() || c in [`/`, `.`, `-`, `_`] {
			out.write_u8(c)
		} else {
			out.write_string('%${c:02X}')
		}
	}
	return out.str()
}

fn filter_urlencode(mut state State, args []Value) !Value {
	mut a := new_args(args, false)
	value := a.value()!
	a.done()!
	if value.kind() == .map {
		mut parts := []string{}
		mut it := value.try_iter()!
		for {
			k := it.next() or { break }
			v := value.get_item(k)!
			if v.is_none() || v.is_undefined() {
				continue
			}
			parts << '${percent_encode(k.display().bytes())}=${percent_encode(v.display().bytes())}'
		}
		return from_str(parts.join('&'))
	}
	return from_str(match value.repr {
		.none_, .undefined { '' }
		.bytes { percent_encode(value.b) }
		.string { percent_encode(value.s.bytes()) }
		else { percent_encode(value.display().bytes()) }
	})
}

fn select_or_reject_args(mut state State, args []Value, invert bool, with_attr bool) !Value {
	mut a := new_args(args, false)
	value := a.value()!
	attr := if with_attr { ?string(value_to_cow_str(a.value()!)!) } else { ?string(none) }
	test_name := if t := a.opt() { ?string(value_to_cow_str(t)!) } else { ?string(none) }
	rest := a.rest()
	mut test := ?Value(none)
	if name := test_name {
		test = state.env.get_test(name) or { return error_of(.unknown_test) }
	}
	mut rv := []Value{}
	mut it := state.undefined_behavior().try_iter(value)!
	for {
		item := it.next() or { break }
		test_value := if at := attr { item.get_path(at)! } else { item }
		passed := if t := test {
			mut new_args := [test_value]
			new_args << rest
			t.call(mut state, new_args)!.is_true()
		} else {
			test_value.is_true()
		}
		if passed != invert {
			rv << item
		}
	}
	return from_seq(rv)
}

fn filter_map(mut state State, args []Value) !Value {
	mut a := new_args(args, false)
	value := a.value()!
	rest := a.rest()
	mut rv := []Value{}
	mut inner := new_args(rest, true)
	positional := inner.values
	mut kwargs := inner.kwargs
	if attr := kwargs.get_opt('attribute') {
		if positional.len > 0 {
			return error_of(.too_many_arguments)
		}
		default := if kwargs.has('default') { kwargs.get('default') or { undefined } } else { undefined }
		mut it := state.undefined_behavior().try_iter(value)!
		for {
			item := it.next() or { break }
			if s := map_attr_lookup(item, attr) {
				rv << if s.is_undefined() { default } else { s }
			} else {
				if !default.is_undefined() {
					rv << default
				} else {
					return err
				}
			}
		}
		kwargs.assert_all_used()!
		return from_seq(rv)
	}
	if positional.len == 0 {
		return new_error(.invalid_operation, 'filter name is required')
	}
	filter_name := positional[0].as_str() or {
		return new_error(.invalid_operation, 'filter name must be a string')
	}
	filter := state.env.get_filter(filter_name) or { return error_of(.unknown_filter) }
	mut it := state.undefined_behavior().try_iter(value)!
	for {
		item := it.next() or { break }
		mut new_args := [item]
		new_args << positional[1..]
		rv << filter.call(mut state, new_args)!
	}
	return from_seq(rv)
}

// GroupTuple is one group of groupby: its grouper and its items.
pub struct GroupTuple {
	ObjectBase
	grouper Value
	list    []Value
}

pub fn (g &GroupTuple) repr() ObjectRepr {
	return .seq
}

pub fn (g &GroupTuple) get_value(key Value) ?Value {
	mut which := -1
	if name := key.as_str() {
		which = match name {
			'grouper' { 0 }
			'list' { 1 }
			else { -1 }
		}
	} else if idx := key.as_usize() {
		which = idx
	}
	if which == 0 {
		return g.grouper
	}
	if which == 1 {
		items := g.list
		return make_iterable(fn [items] () ValueIter {
			return values_iter(items)
		}, items.len)
	}
	return none
}

pub fn (g &GroupTuple) enumerate() Enumerator {
	return enumerate_seq(2)
}

pub fn (g &GroupTuple) object_name() string {
	return 'GroupTuple'
}

fn filter_groupby(mut state State, args []Value) !Value {
	fold_unicode := state.env.unicode
	mut a := new_args(args, true)
	value := a.value()!
	attribute := if v := a.opt() { ?string(arg_str(v)!) } else { ?string(none) }
	a.done()!
	mut kwargs := a.kwargs
	default := kwargs.get_opt('default') or { undefined }
	case_sensitive := kwargs.get_bool_or('case_sensitive', false)!
	attr := attribute or {
		v := kwargs.get('attribute') or { return error_of(.missing_argument) }
		arg_str(v)!
	}
	mut it := value.try_iter()!
	mut items := it.collect()
	stable_sort(mut items, fn [attr, default, case_sensitive, fold_unicode] (x Value, y Value) int {
		return cmp_helper(x.get_path_or_default(attr, default), y.get_path_or_default(attr,
			default), case_sensitive, false, fold_unicode)
	})
	kwargs.assert_all_used()!
	mut rv := []Value{}
	mut grouper := ?Value(none)
	mut list := []Value{}
	for item in items {
		group_by := item.get_path_or_default(attr, default)
		if last := grouper {
			if cmp_helper(last, group_by, case_sensitive, false, fold_unicode) != 0 {
				rv << from_object(&GroupTuple{
					grouper: last
					list:    list
				})
				list = []Value{}
			}
		}
		grouper = group_by
		list << item
	}
	if list.len > 0 {
		rv << from_object(&GroupTuple{
			grouper: grouper or { undefined }
			list:    list
		})
	}
	return from_seq(rv)
}

fn filter_unique(mut state State, args []Value) !Value {
	mut a := new_args(args, true)
	values := a.value()!
	a.done()!
	mut kwargs := a.kwargs
	attr_name, has_attr := kwargs.get_str_opt('attribute')!
	attr := if has_attr { ?string(attr_name) } else { ?string(none) }
	case_sensitive := kwargs.get_bool_or('case_sensitive', false)!
	kwargs.assert_all_used()!
	mut rv := []Value{}
	mut seen := []Value{}
	mut it := state.undefined_behavior().try_iter(values)!
	for {
		item := it.next() or { break }
		cmp_value := if at := attr { item.get_path_or_default(at, undefined) } else { item }
		memo := if case_sensitive {
			cmp_value
		} else if s := cmp_value.as_str() {
			from_str(rust_to_lowercase(s))
		} else {
			cmp_value
		}
		mut found := false
		for s in seen {
			if compare_values(s, memo) == 0 {
				found = true
				break
			}
		}
		if !found {
			rv << item
			seen << memo
		}
	}
	return from_seq(rv)
}

fn filter_chain(mut state State, args []Value) !Value {
	mut a := new_args(args, false)
	first := a.value()!
	mut all := [first]
	all << a.rest()
	if all.all(it.kind() == .map) {
		return from_object(&MergeDict{
			values: all
		})
	}
	if all.all(it.kind() == .seq) {
		return from_object(&MergeSeqObject{
			values: all
		})
	}
	return make_iterable(fn [all] () ValueIter {
		mut items := []Value{}
		for v in all {
			if mut it := v.try_iter() {
				items << it.collect()
			} else {
				items << from_error(as_template_error(err))
			}
		}
		return values_iter(items)
	}, -1)
}

fn filter_zip(mut state State, args []Value) !Value {
	mut a := new_args(args, false)
	first := a.value()!
	mut all := [first]
	all << a.rest()
	mut known_len := ?int(none)
	for v in all {
		v.try_iter() or {
			return new_error(.invalid_operation, 'zip filter argument must be iterable, got ${v.kind()}')
		}
		if n := v.len() {
			known_len = if k := known_len { ?int(math.min(k, n)) } else { ?int(n) }
		} else {
			known_len = none
			break
		}
	}
	return make_iterable(fn [all] () ValueIter {
		mut iters := []ValueIter{}
		for v in all {
			iters << v.try_iter() or { return empty_iter() }
		}
		mut out := []Value{}
		if iters.len == 0 {
			return empty_iter()
		}
		outer: for {
			mut tuple := []Value{}
			for mut it in iters {
				v := it.next() or { break outer }
				tuple << v
			}
			out << from_seq(tuple)
		}
		return values_iter(out)
	}, known_len or { -1 })
}

// MergeDict is chained maps: a key of a later map wins.
pub struct MergeDict {
	ObjectBase
	values []Value
}

pub fn (m &MergeDict) get_value(key Value) ?Value {
	for i := m.values.len - 1; i >= 0; i-- {
		if v := m.values[i].get_item(key) {
			if !v.is_undefined() {
				return v
			}
		}
	}
	return none
}

pub fn (m &MergeDict) enumerate() Enumerator {
	mut keys := []Value{}
	for v in m.values {
		if v.kind() != .map {
			continue
		}
		mut it := v.try_iter() or { continue }
		for {
			k := it.next() or { break }
			if !keys.any(compare_values(it, k) == 0) {
				keys << k
			}
		}
	}
	stable_sort(mut keys, fn (x Value, y Value) int {
		return compare_values(x, y)
	})
	return enumerate_iter(values_iter(keys))
}

pub fn (m &MergeDict) object_name() string {
	return 'MergeDict'
}

// MergeSeqObject is chained sequences.
pub struct MergeSeqObject {
	ObjectBase
	values []Value
}

pub fn (m &MergeSeqObject) repr() ObjectRepr {
	return .seq
}

pub fn (m &MergeSeqObject) get_value(key Value) ?Value {
	idx := key.as_usize()?
	mut current := 0
	for v in m.values {
		l := v.len() or { 0 }
		if idx < current + l {
			return v.get_item(from_u64(u64(idx - current))) or { return none }
		}
		current += l
	}
	return none
}

pub fn (m &MergeSeqObject) enumerate() Enumerator {
	mut items := []Value{}
	for v in m.values {
		mut it := v.try_iter() or { continue }
		items << it.collect()
	}
	mut total := 0
	mut known := true
	for v in m.values {
		n := v.len() or {
			known = false
			break
		}
		total += n
	}
	mut it := values_iter(items)
	if !known {
		it.size = none
	} else {
		it.size = total
	}
	return enumerate_iter(it)
}

pub fn (m &MergeSeqObject) object_name() string {
	return '<iterator>'
}

pub fn (m &MergeSeqObject) render() ?string {
	if _ := object_len(m) {
		return none
	}
	return '<iterator>'
}

// rust_to_uppercase is str::to_uppercase for the cases templates meet:
// Unicode simple mapping, and ß becomes SS.
fn rust_to_uppercase(s string) string {
	mut out := strings.new_builder(s.len)
	for r in s.runes() {
		if r == `ß` {
			out.write_string('SS')
			continue
		}
		out.write_string(unicode.to_upper(r).str())
	}
	return out.str()
}

// rust_to_lowercase is str::to_lowercase: Unicode simple mapping, with a
// final sigma at the end of a word.
fn rust_to_lowercase(s string) string {
	runes := s.runes()
	mut out := strings.new_builder(s.len)
	for i, r in runes {
		if r == `Σ` {
			before := i > 0 && unicode.is_letter(runes[i - 1])
			after := i + 1 < runes.len && unicode.is_letter(runes[i + 1])
			out.write_string(if before && !after { 'ς' } else { 'σ' })
			continue
		}
		out.write_string(unicode.to_lower(r).str())
	}
	return out.str()
}

fn is_lowercase(r rune) bool {
	return unicode.is_lower(r)
}

fn is_uppercase(r rune) bool {
	return unicode.is_upper(r)
}

// is_ascii_punct is Rust's char::is_ascii_punctuation.
fn is_ascii_punct(r rune) bool {
	return (r >= `!` && r <= `/`) || (r >= `:` && r <= `@`) || (r >= `[` && r <= 0x60)
		|| (r >= `{` && r <= `~`)
}

fn map_attr_lookup(item Value, attr Value) !Value {
	if p := attr.as_str() {
		return item.get_path(p)!
	}
	return item.get_item(attr)!
}
