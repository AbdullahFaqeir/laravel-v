module jinja

import math
import math.big

// The operators of templates, as MiniJinja's value::ops.

const max_repeated_string_len = 100_000_000

enum CoerceKind {
	i128
	f64
	str
}

struct Coerced {
	kind CoerceKind
	ia   big.Integer
	ib   big.Integer
	fa   f64
	fb   f64
	sa   string
	sb   string
}

// coerce brings two values to a common kind: both 128-bit integers, both
// floats or both strings; none when they have none.
fn coerce(a Value, b Value, lossy bool) ?Coerced {
	if a.repr == .u64 && b.repr == .u64 {
		return Coerced{
			kind: .i128
			ia:   big.integer_from_u64(a.u)
			ib:   big.integer_from_u64(b.u)
		}
	}
	if a.repr == .u128 && b.repr == .u128 {
		return Coerced{
			kind: .i128
			ia:   wrap_u128_to_i128(a.wide)
			ib:   wrap_u128_to_i128(b.wide)
		}
	}
	if a.repr == .string && b.repr == .string {
		return Coerced{
			kind: .str
			sa:   a.s
			sb:   b.s
		}
	}
	if a.repr == .i64 && b.repr == .i64 {
		return Coerced{
			kind: .i128
			ia:   big.integer_from_i64(a.i)
			ib:   big.integer_from_i64(b.i)
		}
	}
	if a.repr == .i128 && b.repr == .i128 {
		return Coerced{
			kind: .i128
			ia:   a.wide
			ib:   b.wide
		}
	}
	if a.repr == .f64 && b.repr == .f64 {
		return Coerced{
			kind: .f64
			fa:   a.f
			fb:   b.f
		}
	}
	if a.repr == .f64 {
		return Coerced{
			kind: .f64
			fa:   a.f
			fb:   b.as_f64(lossy)?
		}
	}
	if b.repr == .f64 {
		return Coerced{
			kind: .f64
			fa:   a.as_f64(lossy)?
			fb:   b.f
		}
	}
	return Coerced{
		kind: .i128
		ia:   a.to_i128()?
		ib:   b.to_i128()?
	}
}

fn impossible_op(op string, lhs Value, rhs Value) TemplateError {
	return new_error(.invalid_operation, 'tried to use ${op} operator on unsupported types ${lhs.kind()} and ${rhs.kind()}')
}

fn failed_op(op string, lhs Value, rhs Value) TemplateError {
	return new_error(.invalid_operation, 'unable to calculate ${lhs.display()} ${op} ${rhs.display()}')
}

fn checked(v big.Integer) ?big.Integer {
	if fits_i128(v) {
		return v
	}
	return none
}

fn is_seq_like(v Value) bool {
	k := v.kind()
	return k == .seq || k == .iterable
}

pub fn op_add(lhs Value, rhs Value) !Value {
	if is_seq_like(lhs) && is_seq_like(rhs) {
		return merge_seq_iterable([lhs, rhs])
	}
	c := coerce(lhs, rhs, true) or { return impossible_op('+', lhs, rhs) }
	match c.kind {
		.i128 {
			r := checked(c.ia + c.ib) or { return failed_op('+', lhs, rhs) }
			return int_as_value(r)
		}
		.f64 {
			return from_f64(c.fa + c.fb)
		}
		.str {
			return from_str(c.sa + c.sb)
		}
	}
}

pub fn op_sub(lhs Value, rhs Value) !Value {
	c := coerce(lhs, rhs, true) or { return impossible_op('-', lhs, rhs) }
	match c.kind {
		.i128 {
			r := checked(c.ia - c.ib) or { return failed_op('-', lhs, rhs) }
			return int_as_value(r)
		}
		.f64 {
			return from_f64(c.fa - c.fb)
		}
		.str {
			return impossible_op('-', lhs, rhs)
		}
	}
}

pub fn op_rem(lhs Value, rhs Value) !Value {
	c := coerce(lhs, rhs, true) or { return impossible_op('%', lhs, rhs) }
	match c.kind {
		.i128 {
			if big_is_zero(c.ib) || (c.ia == i128_min && c.ib == big.integer_from_int(-1)) {
				return failed_op('%', lhs, rhs)
			}
			_, r := euclid_div_rem(c.ia, c.ib)
			return int_as_value(r)
		}
		.f64 {
			return from_f64(math.fmod(c.fa, c.fb))
		}
		.str {
			return impossible_op('%', lhs, rhs)
		}
	}
}

pub fn op_mul(lhs Value, rhs Value) !Value {
	mut str_side := ?string(none)
	mut n_side := Value{}
	if s := lhs.as_str() {
		str_side = s
		n_side = rhs
	} else if s := rhs.as_str() {
		str_side = s
		n_side = lhs
	}
	if s := str_side {
		n := n_side.as_usize() or {
			return new_error(.invalid_operation, 'strings can only be multiplied with integers')
		}
		if n > 0 && s.len > max_repeated_string_len / n {
			return new_error(.invalid_operation, 'repeated string is too large')
		}
		return from_str(s.repeat(n))
	}
	mut seq := ?Object(none)
	mut times := Value{}
	if o := lhs.as_object() {
		seq = o
		times = rhs
	} else if o := rhs.as_object() {
		seq = o
		times = lhs
	}
	if o := seq {
		if o.repr() == .iterable || o.repr() == .seq {
			return repeat_iterable(times, o)
		}
	}
	c := coerce(lhs, rhs, true) or { return impossible_op('*', lhs, rhs) }
	match c.kind {
		.i128 {
			r := checked(c.ia * c.ib) or { return failed_op('*', lhs, rhs) }
			return int_as_value(r)
		}
		.f64 {
			return from_f64(c.fa * c.fb)
		}
		.str {
			return impossible_op('*', lhs, rhs)
		}
	}
}

fn repeat_iterable(n_value Value, seq Object) !Value {
	n := n_value.as_usize() or {
		return new_error(.invalid_operation, 'sequences and iterables can only be multiplied with integers')
	}
	l := object_len(seq) or {
		return new_error(.invalid_operation, 'cannot repeat unsized iterables')
	}
	return make_iterable(fn [seq, n] () ValueIter {
		mut items := []Value{}
		for _ in 0 .. n {
			mut it := object_try_iter(seq) or { break }
			items << it.collect()
		}
		return values_iter(items)
	}, l * n)
}

pub fn op_div(lhs Value, rhs Value) !Value {
	a := lhs.as_f64(true) or { return impossible_op('/', lhs, rhs) }
	b := rhs.as_f64(true) or { return impossible_op('/', lhs, rhs) }
	return from_f64(a / b)
}

pub fn op_int_div(lhs Value, rhs Value) !Value {
	c := coerce(lhs, rhs, true) or { return impossible_op('//', lhs, rhs) }
	match c.kind {
		.i128 {
			if big_is_zero(c.ib) || (c.ia == i128_min && c.ib == big.integer_from_int(-1)) {
				return failed_op('//', lhs, rhs)
			}
			q, _ := euclid_div_rem(c.ia, c.ib)
			return int_as_value(q)
		}
		.f64 {
			return from_f64(f64_div_euclid(c.fa, c.fb))
		}
		.str {
			return impossible_op('//', lhs, rhs)
		}
	}
}

// f64_div_euclid is Rust's f64::div_euclid.
fn f64_div_euclid(a f64, b f64) f64 {
	q := math.trunc(a / b)
	if math.fmod(a, b) < 0.0 {
		return if b > 0.0 { q - 1.0 } else { q + 1.0 }
	}
	return q
}

pub fn op_pow(lhs Value, rhs Value) !Value {
	c := coerce(lhs, rhs, true) or { return impossible_op('**', lhs, rhs) }
	match c.kind {
		.i128 {
			if c.ib.signum < 0 || c.ib > big.integer_from_u64(0xffffffff) {
				return failed_op('**', lhs, rhs)
			}
			exp := big_to_u64(c.ib)
			mut result := big.one_int
			if big_is_zero(c.ia) {
				result = if exp == 0 { big.one_int } else { big.zero_int }
			} else if c.ia == big.one_int {
				result = big.one_int
			} else if c.ia == big.integer_from_int(-1) {
				result = if exp % 2 == 0 { big.one_int } else { big.integer_from_int(-1) }
			} else {
				// |a| >= 2 leaves the i128 range within 128 steps.
				for _ in 0 .. exp {
					result = result * c.ia
					if !fits_i128(result) {
						return failed_op('**', lhs, rhs)
					}
				}
			}
			return int_as_value(result)
		}
		.f64 {
			return from_f64(math.pow(c.fa, c.fb))
		}
		.str {
			return impossible_op('**', lhs, rhs)
		}
	}
}

const min_i128_as_pos_u128 = big.integer_from_string('170141183460469231731687303715884105728') or {
	panic(err)
}

pub fn op_neg(v Value) !Value {
	if v.kind() != .number {
		return error_of(.invalid_operation)
	}
	if v.repr == .f64 {
		return from_f64(-v.f)
	}
	if v.repr == .u128 && v.wide == min_i128_as_pos_u128 {
		return from_u128(min_i128_as_pos_u128)
	}
	x := v.to_i128() or { return error_of(.invalid_operation) }
	r := checked(x.neg()) or { return new_error(.invalid_operation, 'overflow') }
	return int_as_value(r)
}

pub fn string_concat(left Value, right Value) Value {
	return from_str(left.display() + right.display())
}

// op_contains is `value in container`.
pub fn op_contains(container Value, value Value) !Value {
	if container.is_undefined() {
		return from_bool(false)
	}
	if s := container.as_str() {
		needle := value.as_str() or { value.display() }
		return from_bool(s.contains(needle))
	}
	if container.repr == .object {
		o := container.obj or { return from_bool(false) }
		return from_bool(match o.repr() {
			.plain {
				false
			}
			.map {
				if _ := o.get_value(value) { true } else { false }
			}
			.seq, .iterable {
				mut found := false
				if mut it := object_try_iter(o) {
					for {
						item := it.next() or { break }
						if values_equal(item, value) {
							found = true
							break
						}
					}
				}
				found
			}
		})
	}
	return new_error(.invalid_operation, 'cannot perform a containment check on this value')
}

// merge_seq_iterable joins sequences and iterables lazily, as MiniJinja's
// MergeSeq.
fn merge_seq_iterable(values []Value) Value {
	mut total := 0
	for v in values {
		n := v.len() or {
			total = -1
			break
		}
		total += n
	}
	return make_iterable(fn [values] () ValueIter {
		mut items := []Value{}
		for v in values {
			mut it := v.try_iter() or { continue }
			items << it.collect()
		}
		return values_iter(items)
	}, total)
}

// get_offset_and_len is MiniJinja's slice helper for a positive step.
fn get_offset_and_len(start ?i64, stop ?i64, end fn () int) (int, int) {
	s := start or { 0 }
	stop_neg := if x := stop { x < 0 } else { true }
	if s < 0 || stop_neg {
		e := end()
		st := if s < 0 { int(math.max(0, i64(e) + s)) } else { int(s) }
		sp := if x := stop {
			if x < 0 { int(math.max(0, i64(e) + x)) } else { int(x) }
		} else {
			e
		}
		return st, if sp > st { sp - st } else { 0 }
	}
	sp := int(stop or { 0 })
	return int(s), if sp > int(s) { sp - int(s) } else { 0 }
}

// range_step_backwards lists the indexes of a slice with a negative step.
fn range_step_backwards(start ?i64, stop ?i64, step int, end int) []int {
	st := if s := start {
		if s >= i64(end) {
			sat_sub(end, 1)
		} else if s >= 0 {
			int(s)
		} else {
			int(math.max(i64(end) + s, 0))
		}
	} else {
		sat_sub(end, 1)
	}
	sp := if s := stop {
		if s < 0 { int(math.max(i64(end) + s, 0)) } else { int(s) }
	} else {
		0
	}
	length := if sp == 0 { (st + step) / step } else { (st - sp + step - 1) / step }
	mut out := []int{}
	if sp > st {
		return out
	}
	mut i := st
	for out.len < length && i >= sp {
		out << i
		i -= step
	}
	return out
}

fn sat_sub(a int, b int) int {
	return if a > b { a - b } else { 0 }
}

// slice is `value[start:stop:step]`.
pub fn op_slice(value Value, start_v Value, stop_v Value, step_v Value) !Value {
	start := if start_v.is_none() {
		?i64(none)
	} else {
		?i64(start_v.as_i64() or { return unsupported_conversion(start_v.kind(), 'i64') })
	}
	stop := if stop_v.is_none() {
		?i64(none)
	} else {
		?i64(stop_v.as_i64() or { return unsupported_conversion(stop_v.kind(), 'i64') })
	}
	step := if step_v.is_none() {
		i64(1)
	} else {
		step_v.as_i64() or { return unsupported_conversion(step_v.kind(), 'i64') }
	}
	if step == 0 {
		return new_error(.invalid_operation, 'cannot slice by step size of 0')
	}
	match value.repr {
		.string {
			runes := value.s.runes()
			if step > 0 {
				off, l := get_offset_and_len(start, stop, fn [runes] () int {
					return runes.len
				})
				mut out := []rune{}
				end := math.min(off + l, runes.len)
				mut i := off
				for i < end {
					out << runes[i]
					i += int(step)
				}
				return from_str(out.string())
			}
			idxs := range_step_backwards(start, stop, int(-step), runes.len)
			return from_str(idxs.map(runes[it]).string())
		}
		.bytes {
			b := value.b
			if step > 0 {
				off, l := get_offset_and_len(start, stop, fn [b] () int {
					return b.len
				})
				mut out := []u8{}
				end := math.min(off + l, b.len)
				mut i := off
				for i < end {
					out << b[i]
					i += int(step)
				}
				return from_bytes(out)
			}
			idxs := range_step_backwards(start, stop, int(-step), b.len)
			return from_bytes(idxs.map(b[it]))
		}
		.undefined, .none_ {
			return from_seq([]Value{})
		}
		.object {
			o := value.obj or { return error_of(.invalid_operation) }
			if o.repr() == .seq || o.repr() == .iterable {
				if step > 0 {
					l := object_len(o) or { 0 }
					off, count := get_offset_and_len(start, stop, fn [l] () int {
						return l
					})
					st := int(step)
					return make_iterable(fn [o, off, count, st] () ValueIter {
						mut it := object_try_iter(o) or { return empty_iter() }
						mut items := []Value{}
						mut i := 0
						for {
							v := it.next() or { break }
							if i >= off + count {
								break
							}
							if i >= off && (i - off) % st == 0 {
								items << v
							}
							i++
						}
						return values_iter(items)
					}, -1)
				}
				st := int(-step)
				return make_iterable(fn [o, start, stop, st] () ValueIter {
					mut it := object_try_iter(o) or { return empty_iter() }
					all := it.collect()
					idxs := range_step_backwards(start, stop, st, all.len)
					return values_iter(idxs.map(all[it]))
				}, -1)
			}
		}
		else {}
	}
	return new_error(.invalid_operation, 'value of type ${value.kind()} cannot be sliced')
}

fn unsupported_conversion(kind ValueKind, target string) TemplateError {
	return new_error(.invalid_operation, 'cannot convert ${kind} to ${target}')
}

// values_equal is `==` on values.
pub fn values_equal(a Value, b Value) bool {
	if a.repr == .none_ && b.repr == .none_ {
		return true
	}
	if a.repr == .undefined && b.repr == .undefined {
		return true
	}
	if a.repr == .string && b.repr == .string {
		return a.s == b.s
	}
	if a.repr == .bytes && b.repr == .bytes {
		return a.b == b.b
	}
	if c := coerce(a, b, false) {
		return match c.kind {
			.f64 { c.fa == c.fb }
			.i128 { c.ia == c.ib }
			.str { c.sa == c.sb }
		}
	}
	oa := a.as_object() or { return false }
	ob := b.as_object() or { return false }
	if same_object(oa, ob) {
		return true
	}
	if oa.type_idx() == ob.type_idx() {
		if rv := oa.custom_cmp(ob) {
			return rv == 0
		}
	}
	ra := oa.repr()
	rb := ob.repr()
	if ra == .map && rb == .map {
		la := object_len(oa)
		lb := object_len(ob)
		if x := la {
			if y := lb {
				if x != y {
					return false
				}
			}
		}
		pairs := object_try_iter_pairs(oa) or { return false }
		for p in pairs {
			other := ob.get_value(p.key) or { return false }
			if !values_equal(other, p.value) {
				return false
			}
		}
		if _ := la {
			if _ := lb {
				return true
			}
		}
		mut it := object_try_iter(ob) or { return pairs.len == 0 }
		return pairs.len == it.collect().len
	}
	if (ra == .seq || ra == .iterable) && (rb == .seq || rb == .iterable) {
		mut ia := object_try_iter(oa) or { return false }
		mut ib := object_try_iter(ob) or { return false }
		for {
			x := ia.next()
			y := ib.next()
			if x == none && y == none {
				return true
			}
			xv := x or { return false }
			yv := y or { return false }
			if !values_equal(xv, yv) {
				return false
			}
		}
	}
	if ra == .plain && rb == .plain {
		return object_render(oa) == object_render(ob)
	}
	return false
}

fn same_object(a Object, b Object) bool {
	// An interface value starts with the pointer to its object.
	pa := unsafe { *(&voidptr(&a)) }
	pb := unsafe { *(&voidptr(&b)) }
	return pa == pb
}

fn cmp_ints(a int, b int) int {
	return if a < b {
		-1
	} else if a > b {
		1
	} else {
		0
	}
}

fn cmp_strings(a string, b string) int {
	return if a < b {
		-1
	} else if a > b {
		1
	} else {
		0
	}
}

fn cmp_big(a big.Integer, b big.Integer) int {
	return if a < b {
		-1
	} else if a == b {
		0
	} else {
		1
	}
}

// cmp_f64 is MiniJinja's float order: equal floats are equal, and
// otherwise Rust's total_cmp.
fn cmp_f64(a f64, b f64) int {
	if a == b {
		return 0
	}
	mut l := i64(math.f64_bits(a))
	mut r := i64(math.f64_bits(b))
	l ^= i64(u64(l >> 63) >> 1)
	r ^= i64(u64(r >> 63) >> 1)
	return if l < r {
		-1
	} else if l > r {
		1
	} else {
		0
	}
}

// compare_values is the order of values, as MiniJinja's Ord: by kind
// first, then within the kind.
pub fn compare_values(a Value, b Value) int {
	ka := int(a.kind())
	kb := int(b.kind())
	if ka != kb {
		return cmp_ints(ka, kb)
	}
	if a.repr == .none_ && b.repr == .none_ {
		return 0
	}
	if a.repr == .undefined && b.repr == .undefined {
		return 0
	}
	if a.repr == .string && b.repr == .string {
		return cmp_strings(a.s, b.s)
	}
	if a.repr == .bytes && b.repr == .bytes {
		return cmp_strings(a.b.bytestr(), b.b.bytestr())
	}
	if a.repr == .u128 && b.repr == .u128 {
		return cmp_big(a.wide, b.wide)
	}
	if c := coerce(a, b, false) {
		return match c.kind {
			.f64 { cmp_f64(c.fa, c.fb) }
			.i128 { cmp_big(c.ia, c.ib) }
			.str { cmp_strings(c.sa, c.sb) }
		}
	}
	if a.is_number() && b.is_number() {
		return cmp_numbers(a, b)
	}
	oa := a.as_object() or { return 0 }
	ob := b.as_object() or { return 0 }
	if same_object(oa, ob) {
		return 0
	}
	if oa.type_idx() == ob.type_idx() {
		if rv := oa.custom_cmp(ob) {
			return rv
		}
	}
	ra := oa.repr()
	rb := ob.repr()
	if ra == .map && rb == .map {
		pa := object_try_iter_pairs(oa) or { []Pair{} }
		pb := object_try_iter_pairs(ob) or { []Pair{} }
		for i in 0 .. math.min(pa.len, pb.len) {
			mut c := compare_values(pa[i].key, pb[i].key)
			if c == 0 {
				c = compare_values(pa[i].value, pb[i].value)
			}
			if c != 0 {
				return c
			}
		}
		return cmp_ints(pa.len, pb.len)
	}
	if (ra == .seq || ra == .iterable) && (rb == .seq || rb == .iterable) {
		mut ia := object_try_iter(oa) or { return 0 }
		mut ib := object_try_iter(ob) or { return 0 }
		for {
			x := ia.next()
			y := ib.next()
			if x == none && y == none {
				return 0
			}
			xv := x or { return -1 }
			yv := y or { return 1 }
			c := compare_values(xv, yv)
			if c != 0 {
				return c
			}
		}
	}
	if ra == .plain && rb == .plain {
		return cmp_strings(object_render(oa), object_render(ob))
	}
	return 0
}

// cmp_numbers orders numbers that coerce can't bring to one kind, such
// as a u128 beyond the i128 range and an f64.
fn cmp_numbers(a Value, b Value) int {
	if a.repr == .f64 || b.repr == .f64 {
		if a.repr == .f64 && b.repr == .f64 {
			return cmp_f64(a.f, b.f)
		}
		if a.repr == .f64 {
			return cmp_f64_big(a.f, number_big(b))
		}
		return -cmp_f64_big(b.f, number_big(a))
	}
	return cmp_big(number_big(a), number_big(b))
}

fn number_big(v Value) big.Integer {
	return match v.repr {
		.u64 { big.integer_from_u64(v.u) }
		.i64 { big.integer_from_i64(v.i) }
		else { v.wide }
	}
}

fn cmp_f64_big(f f64, b big.Integer) int {
	c := cmp_f64(f, big_to_f64(b))
	if c == 0 && !math.is_inf(f, 0) && !math.is_nan(f) {
		t := f64_trunc_to_big(math.trunc(f))
		ci := cmp_big(t, b)
		if ci != 0 {
			return ci
		}
		return if f > math.trunc(f) {
			1
		} else if f < math.trunc(f) {
			-1
		} else {
			0
		}
	}
	return c
}
