module rule

import time
import laravel.date as civil
import laravel.numeric as num
import laravel.validation

// text needs the field's value to be text, for a Value field.
pub const text = Check{
	name:   'string'
	passes: fn (f validation.Field) bool {
		string_value(f.value) or { return false }
		return true
	}
}

// alpha needs text made of Unicode letters and marks only.
pub const alpha = matching('alpha', fn (r rune) bool {
	return validation.is_letter(r) || validation.is_mark(r)
})

// alpha_num needs text made of Unicode letters, marks and numbers only.
pub const alpha_num = matching('alpha_num', fn (r rune) bool {
	return validation.is_letter(r) || validation.is_mark(r) || validation.is_number(r)
})

// alpha_dash needs text made of Unicode letters, marks, numbers, dashes and
// underscores only.
pub const alpha_dash = matching('alpha_dash', fn (r rune) bool {
	return validation.is_letter(r) || validation.is_mark(r) || validation.is_number(r)
		|| r == `_` || r == `-`
})

// ascii needs text made of 7-bit ASCII characters only.
pub const ascii = Check{
	name:   'ascii'
	passes: fn (f validation.Field) bool {
		value := string_value(f.value) or { return false }
		for c in value {
			if c >= 0x80 {
				return false
			}
		}
		return true
	}
}

// lowercase needs text that is its own lowercase form.
pub const lowercase = Check{
	name:   'lowercase'
	passes: fn (f validation.Field) bool {
		value := string_value(f.value) or { return false }
		return validation.go_to_lower(value) == value
	}
}

// uppercase needs text that is its own uppercase form.
pub const uppercase = Check{
	name:   'uppercase'
	passes: fn (f validation.Field) bool {
		value := string_value(f.value) or { return false }
		return validation.go_to_upper(value) == value
	}
}

// confirmed needs the field to match the field named after it with
// _confirmation, such as password_confirmation for password.
pub const confirmed = Check{
	name:   'confirmed'
	passes: fn (f validation.Field) bool {
		return equal_fields(f, f.confirmation())
	}
}

// one_of needs the field to equal one of values; every item of a list or
// map field must.
//
// Enum values work as they are: they compare by name. All the values must
// be of one type.
pub fn one_of[T](values ...T) Check {
	allowed := scalar_targets(values)
	return Check{
		name:   'in'
		passes: fn [allowed] (f validation.Field) bool {
			return !f.empty() && every_item(f, fn [allowed] (item validation.Field) bool {
				return chosen(allowed, item)
			})
		}
	}
}

// not_one_of needs the field to equal none of values; no item of a list or
// map field may.
pub fn not_one_of[T](values ...T) Check {
	forbidden := scalar_targets(values)
	return Check{
		name:   'not_in'
		passes: fn [forbidden] (f validation.Field) bool {
			return every_item(f, fn [forbidden] (item validation.Field) bool {
				return !chosen(forbidden, item)
			})
		}
	}
}

// same needs the field to equal the field other points to.
pub fn same[F](other &F) Check {
	ptr, typ, type_name := other_ref(other)
	return Check{
		name:        'same'
		other_ptr:   ptr
		other_typ:   typ
		other_name:  type_name
		passes_ref:  fn (f validation.Field, other_path string) bool {
			return equal_fields(f, f.other(other_path))
		}
		replace_ref: other_label_ref
	}
}

// different needs the field to differ from the field other points to, and
// passes when that one is missing.
pub fn different[F](other &F) Check {
	ptr, typ, type_name := other_ref(other)
	return Check{
		name:        'different'
		other_ptr:   ptr
		other_typ:   typ
		other_name:  type_name
		passes_ref:  fn (f validation.Field, other_path string) bool {
			o := f.other(other_path)
			return !o.present || !equal_fields(f, o)
		}
		replace_ref: other_label_ref
	}
}

// starts_with needs text that begins with one of prefixes.
pub fn starts_with(prefixes ...string) Check {
	return affix('starts_with', prefixes, fn (s string, a string) bool {
		return s.starts_with(a)
	}, true)
}

// ends_with needs text that ends with one of suffixes.
pub fn ends_with(suffixes ...string) Check {
	return affix('ends_with', suffixes, fn (s string, a string) bool {
		return s.ends_with(a)
	}, true)
}

// doesnt_start_with needs text that begins with none of prefixes.
pub fn doesnt_start_with(prefixes ...string) Check {
	return affix('doesnt_start_with', prefixes, fn (s string, a string) bool {
		return s.starts_with(a)
	}, false)
}

// doesnt_end_with needs text that ends with none of suffixes.
pub fn doesnt_end_with(suffixes ...string) Check {
	return affix('doesnt_end_with', suffixes, fn (s string, a string) bool {
		return s.ends_with(a)
	}, false)
}

// digits needs exactly n ASCII digits, such as a PIN.
pub fn digits(n int) Check {
	return digit_count('digits', {
		'digits': n.str()
	}, fn [n] (count int) bool {
		return count == n
	})
}

// digits_between needs between low and high ASCII digits, both included.
pub fn digits_between(low int, high int) Check {
	return digit_count('digits_between', {
		'min': low.str()
		'max': high.str()
	}, fn [low, high] (count int) bool {
		return count >= low && count <= high
	})
}

// min_digits needs at least n ASCII digits.
pub fn min_digits(n int) Check {
	return digit_count('min_digits', {
		'min': n.str()
	}, fn [n] (count int) bool {
		return count >= n
	})
}

// max_digits needs at most n ASCII digits.
pub fn max_digits(n int) Check {
	return digit_count('max_digits', {
		'max': n.str()
	}, fn [n] (count int) bool {
		return count <= n
	})
}

fn matching(name string, allowed fn (rune) bool) Check {
	return Check{
		name:   name
		passes: fn [allowed] (f validation.Field) bool {
			value := text_of(f) or { return false }
			if value == '' {
				return false
			}
			for r in validation.runes_of(value) {
				if !allowed(r) {
					return false
				}
			}
			return true
		}
	}
}

fn affix(name string, affixes []string, has fn (string, string) bool, want bool) Check {
	return Check{
		name:    name
		passes:  fn [affixes, has, want] (f validation.Field) bool {
			value := text_of(f) or { return false }
			mut any := false
			for a in affixes {
				if a != '' && has(value, a) {
					any = true
					break
				}
			}
			return any == want
		}
		replace: fixed({
			'values': affixes.join(', ')
		})
	}
}

fn digit_count(name string, replace map[string]string, count fn (int) bool) Check {
	return Check{
		name:    name
		passes:  fn [count] (f validation.Field) bool {
			value := text_of(f) or { return false }
			return value != '' && validation.all_digits(value) && count(value.len)
		}
		replace: fixed(replace)
	}
}

// string_value returns a value's text when it is text.
fn string_value(value validation.Value) ?string {
	if value is string {
		return value
	}
	return none
}

// text_of returns a field's text: its text, or a number as sent.
fn text_of(f validation.Field) ?string {
	return match f.value {
		string, f64, f32, i64, u64, num.Decimal, validation.Enum { f.number_text() }
		else { none }
	}
}

struct ScalarTarget {
	text      string
	rat       validation.Rat
	has_rat   bool
	is_string bool
	is_bool   bool
	bool_val  bool
	invalid   bool
}

fn scalar_targets[T](values []T) []ScalarTarget {
	mut out := []ScalarTarget{cap: values.len}
	for value in values {
		$if T is string {
			out << ScalarTarget{
				text:      value
				is_string: true
			}
		} $else $if T is bool {
			out << ScalarTarget{
				text:     if value { 'true' } else { 'false' }
				is_bool:  true
				bool_val: value
			}
		} $else $if T is $enum {
			out << ScalarTarget{
				text: enum_name(value)
			}
		} $else $if T is $int {
			$if T is u64 {
				out << ScalarTarget{
					text:    value.str()
					rat:     validation.rat_from_uint(value)
					has_rat: true
				}
			} $else {
				out << ScalarTarget{
					text:    i64(value).str()
					rat:     validation.rat_from_int(i64(value))
					has_rat: true
				}
			}
		} $else $if T is $float {
			bits := int(sizeof(T)) * 8
			rat := validation.parse_rat(validation.format_float(f64(value), `g`, bits))
			out << ScalarTarget{
				text:    validation.format_float(f64(value), `f`, bits)
				rat:     rat or { validation.Rat{} }
				has_rat: rat != none
			}
		} $else {
			$compile_error('rule: values must be text, booleans, numbers or enum values')
		}
	}
	return out
}

fn enum_name[T](value T) string {
	$for v in T.values {
		if i64(v.value) == i64(value) {
			return v.name
		}
	}
	return i64(value).str()
}

// texts returns values as a request sends them.
fn texts[T](values []T) []string {
	mut out := []string{cap: values.len}
	for target in scalar_targets(values) {
		out << target.text
	}
	return out
}

fn matches_bound_scalar(bound validation.Value, f validation.Field, target ScalarTarget, allow_checkbox bool) (bool, bool) {
	match bound {
		num.Decimal {
			if fr := validation.parse_rat(bound.str()) {
				if target.has_rat {
					return fr.cmp(target.rat) == 0, true
				}
				if tr := validation.parse_rat(target.text) {
					return fr.cmp(tr) == 0, true
				}
			}
			return bound.str() == target.text, true
		}
		time.Time {
			if parsed := validation.parse_timestamp(target.text) {
				return validation.compare_times(bound, parsed) == 0, true
			}
			return f.str() == target.text, true
		}
		civil.Date, validation.Enum {
			return bound.text() == target.text, true
		}
		bool {
			if target.is_bool {
				return bound == target.bool_val, true
			}
			if target.text == (if bound { 'true' } else { 'false' }) {
				return true, true
			}
			return allow_checkbox && target.text == (if bound { '1' } else { '' }), true
		}
		string {
			return bound == target.text, true
		}
		i64, u64, f32, f64 {
			if br := bound_rat(bound) {
				if target.has_rat {
					return br.cmp(target.rat) == 0, true
				}
				if tr := validation.parse_rat(target.text) {
					return br.cmp(tr) == 0, true
				}
			}
			return bound.text() == target.text, true
		}
		else {
			return false, false
		}
	}
}

// matches_scalar reports whether a field's value matches target: a bound
// value of a fixed type by what it holds, a Value field as sent.
fn matches_scalar(f validation.Field, target ScalarTarget, allow_checkbox bool) bool {
	if target.invalid || f.value is validation.Null || is_list(f) {
		return false
	}
	if bound := f.bound() {
		matched, handled := matches_bound_scalar(bound, f, target, allow_checkbox)
		if handled {
			return matched
		}
	} else if f.value is time.Time || f.value is civil.Date || f.value is num.Decimal {
		matched, handled := matches_bound_scalar(f.value, f, target, allow_checkbox)
		if handled {
			return matched
		}
	}
	if !allow_checkbox {
		if target.is_string {
			match f.value {
				f64, f32, i64, u64, num.Decimal, validation.Enum { return false }
				else {}
			}
		}
		return f.str() == target.text
	}
	value := f.value
	if value is bool {
		if target.text == (if value { '1' } else { '' }) {
			return true
		}
	}
	return f.str() == target.text
}

// equal_fields compares two fields for same, different and confirmed:
// numbers exactly, times as instants, other values by what they hold.
fn equal_fields(a validation.Field, b validation.Field) bool {
	if !a.present || !b.present {
		return !a.present && !b.present
	}
	if a.value is validation.Null || b.value is validation.Null {
		return a.value is validation.Null && b.value is validation.Null
	}
	if ra := field_numeric_rat(a) {
		if rb := field_numeric_rat(b) {
			return ra.cmp(rb) == 0
		}
	}
	av := a.bound() or { a.value }
	bv := b.bound() or { b.value }
	return equal_values(av, bv)
}

fn field_numeric_rat(f validation.Field) ?validation.Rat {
	if bound := f.bound() {
		return numeric_rat(bound)
	}
	value := f.value
	if value is f64 {
		if !is_finite(value) {
			return none
		}
		txt := f.number_text()
		if txt != '' {
			if rat := validation.parse_rat(txt) {
				return rat
			}
		}
		return validation.parse_rat(validation.format_float(value, `g`, 64))
	}
	return numeric_rat(value)
}

fn numeric_rat(v validation.Value) ?validation.Rat {
	match v {
		num.Decimal { return validation.parse_rat(v.str()) }
		validation.Enum { return none }
		else { return bound_rat(v) }
	}
}

fn bound_rat(v validation.Value) ?validation.Rat {
	match v {
		i64 {
			return validation.rat_from_int(v)
		}
		u64 {
			return validation.rat_from_uint(v)
		}
		f32 {
			return validation.parse_rat(validation.format_float(f64(v), `g`, 32))
		}
		f64 {
			return validation.parse_rat(validation.format_float(v, `g`, 64))
		}
		else {
			return none
		}
	}
}

fn equal_values(a validation.Value, b validation.Value) bool {
	if a is validation.Null || b is validation.Null {
		return a is validation.Null && b is validation.Null
	}
	if a is time.Time {
		if b is time.Time {
			return validation.compare_times(a, b) == 0
		}
		if b is string {
			if parsed := validation.parse_timestamp(b) {
				return validation.compare_times(a, parsed) == 0
			}
		}
	}
	if b is time.Time && a is string {
		if parsed := validation.parse_timestamp(a) {
			return validation.compare_times(b, parsed) == 0
		}
	}
	if a is num.Decimal && b is num.Decimal {
		return a.equal(b)
	}
	if ra := numeric_rat(a) {
		if rb := numeric_rat(b) {
			return ra.cmp(rb) == 0
		}
		return false
	}
	if _ := numeric_rat(b) {
		return false
	}
	// Values that read as text, such as dates and enums, compare by it.
	if a is civil.Date || a is validation.Enum {
		if b is string || b is civil.Date || b is validation.Enum {
			return a.text() == b.text()
		}
	}
	if b is civil.Date || b is validation.Enum {
		if a is string {
			return a == b.text()
		}
	}
	match a {
		bool {
			return b is bool && a == b
		}
		string {
			return b is string && a == b
		}
		[]validation.Value {
			if b !is []validation.Value {
				return false
			}
			bl := b as []validation.Value
			if a.len != bl.len {
				return false
			}
			for i in 0 .. a.len {
				if !equal_values(a[i], bl[i]) {
					return false
				}
			}
			return true
		}
		map[string]validation.Value {
			if b !is map[string]validation.Value {
				return false
			}
			bm := b as map[string]validation.Value
			if a.len != bm.len {
				return false
			}
			for k, item in a {
				other := bm[k] or { return false }
				if !equal_values(item, other) {
					return false
				}
			}
			return true
		}
		validation.Object {
			if b !is validation.Object {
				return false
			}
			bo := b as validation.Object
			if a.shape != bo.shape {
				return false
			}
			ka := validation.canonical_key(a) or { return false }
			kb := validation.canonical_key(b) or { return false }
			return ka == kb
		}
		else {
			return a.text() == b.text() && a.type_name() == b.type_name()
		}
	}
}

// chosen reports whether a field matches one of values.
fn chosen(values []ScalarTarget, f validation.Field) bool {
	for target in values {
		if matches_scalar(f, target, true) {
			return true
		}
	}
	return false
}

fn every_item(f validation.Field, passes fn (validation.Field) bool) bool {
	if is_list(f) {
		for item in f.items() {
			if !passes(item) {
				return false
			}
		}
		return true
	}
	return passes(f)
}
