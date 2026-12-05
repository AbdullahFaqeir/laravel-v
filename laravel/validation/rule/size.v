module rule

import math
import laravel.numeric as num
import laravel.validation

// numeric needs a finite number, or text that reads as one, for a text or
// Value field.
pub const numeric = Check{
	name:   'numeric'
	passes: fn (f validation.Field) bool {
		if _ := decimal_of(f) {
			return true
		}
		f.number() or { return false }
		return true
	}
}

// integer needs a whole number that fits in an i64 (a u64 for an unsigned
// field), or text that spells one without leading zeros: 42 and "-7"
// pass, "042" fails.
pub const integer = Check{
	name:   'integer'
	passes: fn (f validation.Field) bool {
		unsigned := f.is_unsigned()
		value := f.value
		match value {
			i64 {
				return !unsigned || value >= 0
			}
			u64 {
				return unsigned || value <= u64(max_i64)
			}
			validation.Enum {
				return !unsigned || value.number >= 0
			}
			num.Decimal {
				return decimal_is_integer(value, unsigned)
			}
			f32 {
				return is_float_integer(f, f64(value), unsigned)
			}
			f64 {
				return is_float_integer(f, value, unsigned)
			}
			string {
				return is_string_integer(value, unsigned)
			}
			else {
				return false
			}
		}
	}
}

fn decimal_is_integer(d num.Decimal, unsigned bool) bool {
	rat := validation.parse_rat(d.str()) or { return false }
	if !rat.is_int() {
		return false
	}
	return if unsigned { rat.fits_uint64() } else { rat.fits_int64() }
}

// boolean needs true, false, 1, 0, "1" or "0".
pub const boolean = Check{
	name:   'boolean'
	passes: fn (f validation.Field) bool {
		return f.value !is validation.Null && f.str() in ['true', 'false', '1', '0']
	}
}

// list needs a list, or an object whose keys count up from 0.
pub const list = Check{
	name:   'list'
	passes: fn (f validation.Field) bool {
		if !is_list(f) {
			return false
		}
		keys := keys_of(f) or { return false }
		for i, key in keys {
			if key != i.str() {
				return false
			}
		}
		return true
	}
}

// distinct needs each item, inside each, to differ from the others of its
// list or map, such as rule.field(&f.tags, rule.each(rule.distinct)).
pub const distinct = Check{
	name:   'distinct'
	passes: fn (f validation.Field) bool {
		return !f.repeated()
	}
}

// min needs a field's size to be at least n: characters of text, the value
// of a number, the items of a list or map or the kilobytes of an upload.
pub fn min[T](n T) Check {
	limit, ok, txt := exact_number(n)
	limit_f := f64(n)
	return sized('min', {
		'min': txt
	}, fn [limit_f] (size f64) bool {
		return size >= limit_f
	}, fn [limit, ok] (size validation.Rat) bool {
		return ok && size.cmp(limit) >= 0
	})
}

// max needs a field's size to be at most n: characters of text, the value
// of a number, the items of a list or map or the kilobytes of an upload.
pub fn max[T](n T) Check {
	limit, ok, txt := exact_number(n)
	limit_f := f64(n)
	return sized('max', {
		'max': txt
	}, fn [limit_f] (size f64) bool {
		return size <= limit_f
	}, fn [limit, ok] (size validation.Rat) bool {
		return ok && size.cmp(limit) <= 0
	})
}

// between needs a field's size between low and high, both included.
pub fn between[T](low T, high T) Check {
	low_rat, low_ok, low_text := exact_number(low)
	high_rat, high_ok, high_text := exact_number(high)
	low_f, high_f := f64(low), f64(high)
	return sized('between', {
		'min': low_text
		'max': high_text
	}, fn [low_f, high_f] (size f64) bool {
		return size >= low_f && size <= high_f
	}, fn [low_rat, low_ok, high_rat, high_ok] (size validation.Rat) bool {
		return low_ok && high_ok && size.cmp(low_rat) >= 0 && size.cmp(high_rat) <= 0
	})
}

// size needs a field's size to be exactly n.
pub fn size[T](n T) Check {
	want, ok, txt := exact_number(n)
	want_f := f64(n)
	return sized('size', {
		'size': txt
	}, fn [want_f] (size f64) bool {
		return size == want_f
	}, fn [want, ok] (size validation.Rat) bool {
		return ok && size.cmp(want) == 0
	})
}

// gt needs the field's size to be greater than the size of the field other
// points to. Both fields must be of the same Kind.
pub fn gt[F](other &F) Check {
	return compared('gt', other, fn (size f64, limit f64) bool {
		return size > limit
	})
}

// gte needs the field's size to be at least the size of the field other
// points to.
pub fn gte[F](other &F) Check {
	return compared('gte', other, fn (size f64, limit f64) bool {
		return size >= limit
	})
}

// lt needs the field's size to be less than the size of the field other
// points to.
pub fn lt[F](other &F) Check {
	return compared('lt', other, fn (size f64, limit f64) bool {
		return size < limit
	})
}

// lte needs the field's size to be at most the size of the field other
// points to.
pub fn lte[F](other &F) Check {
	return compared('lte', other, fn (size f64, limit f64) bool {
		return size <= limit
	})
}

// decimal needs a number with exactly places digits after its point as
// sent, so decimal(2) takes 9.99 and refuses 9.9 and 9.
pub fn decimal(places int) Check {
	return decimal_places(places.str(), places, places)
}

// decimal_between needs a number with between low and high digits after
// its point, both included.
pub fn decimal_between(low int, high int) Check {
	return decimal_places('${low}-${high}', low, high)
}

fn decimal_places(places string, low int, high int) Check {
	return Check{
		name:    'decimal'
		passes:  fn [low, high] (f validation.Field) bool {
			if _ := decimal_of(f) {
			} else {
				f.number() or { return false }
			}
			fraction := decimal_fraction(f.number_text()) or { return false }
			return fraction.len >= low && fraction.len <= high
		}
		replace: fixed({
			'decimal': places
		})
	}
}

// decimal_fraction matches ^[+-]?\d*\.?(\d*)$ and returns the digits after
// the point.
fn decimal_fraction(txt string) ?string {
	mut i := 0
	if i < txt.len && (txt[i] == `+` || txt[i] == `-`) {
		i++
	}
	for i < txt.len && txt[i] >= `0` && txt[i] <= `9` {
		i++
	}
	if i < txt.len && txt[i] == `.` {
		i++
	}
	start := i
	for i < txt.len && txt[i] >= `0` && txt[i] <= `9` {
		i++
	}
	if i != txt.len {
		return none
	}
	return txt[start..]
}

// multiple_of needs a number that is a whole multiple of n, worked out
// exactly, so 0.3 is a multiple of 0.1 and 9007199254740993 isn't a
// multiple of 2.
pub fn multiple_of[T](n T) Check {
	step, ok, txt := exact_number(n)
	return Check{
		name:    'multiple_of'
		passes:  fn [step, ok] (f validation.Field) bool {
			if !ok || step.sign() == 0 {
				return false
			}
			mut val := validation.Rat{}
			if dec := decimal_of(f) {
				val = validation.parse_rat(dec.str()) or { return false }
			} else if value := f.number() {
				val = exact(f, value) or { return false }
			} else {
				return false
			}
			return val.is_multiple_of(step)
		}
		replace: fixed({
			'value': txt
		})
	}
}

// contains needs a list or map field to hold every one of values.
//
// On a typed list, such as []int or []bool, values match the bound items,
// so "1" or "on" sent in a form match 1 or true. On a Value field, they
// match what the request sent.
pub fn contains[T](values ...T) Check {
	targets := scalar_targets(values)
	wanted := texts(values)
	return Check{
		name:    'contains'
		passes:  fn [targets] (f validation.Field) bool {
			if !is_list(f) {
				return false
			}
			items := f.items()
			for target in targets {
				mut found := false
				for item in items {
					if matches_scalar(item, target, false) {
						found = true
						break
					}
				}
				if !found {
					return false
				}
			}
			return true
		}
		replace: fixed({
			'values': joined(wanted)
		})
	}
}

// doesnt_contain needs a list or map field to hold none of values.
pub fn doesnt_contain[T](values ...T) Check {
	targets := scalar_targets(values)
	forbidden := texts(values)
	return Check{
		name:    'doesnt_contain'
		passes:  fn [targets] (f validation.Field) bool {
			if !is_list(f) {
				return false
			}
			items := f.items()
			for target in targets {
				for item in items {
					if matches_scalar(item, target, false) {
						return false
					}
				}
			}
			return true
		}
		replace: fixed({
			'values': joined(forbidden)
		})
	}
}

// allowed_keys needs every key of a map or object field to be one of keys,
// such as keeping a settings payload to known options:
//
//	rule.field(&f.preferences, rule.allowed_keys('theme', 'locale'))
//
// A message of your own can name the keys refused with :unexpected.
pub fn allowed_keys(keys ...string) Check {
	return Check{
		name:    'allowed_keys'
		passes:  fn [keys] (f validation.Field) bool {
			submitted := keys_of(f) or { return false }
			for key in submitted {
				if key !in keys {
					return false
				}
			}
			return true
		}
		replace: fn [keys] (f validation.Field) map[string]string {
			submitted := keys_of(f) or { []string{} }
			unexpected := submitted.filter(it !in keys)
			return {
				'values':     joined(keys)
				'unexpected': joined(unexpected)
			}
		}
	}
}

// required_keys needs a map or object field to hold every one of keys. It
// doesn't need the field itself, so add required when it must be there.
pub fn required_keys(keys ...string) Check {
	return Check{
		name:    'required_keys'
		passes:  fn [keys] (f validation.Field) bool {
			submitted := keys_of(f) or { return false }
			for key in keys {
				if key !in submitted {
					return false
				}
			}
			return true
		}
		replace: fixed({
			'values': joined(keys)
		})
	}
}

// keys_of returns the keys of a map or object field, or a list's indexes.
fn keys_of(f validation.Field) ?[]string {
	if !is_list(f) {
		return none
	}
	mut keys := []string{}
	for item in f.items() {
		if !item.present {
			continue
		}
		keys << item.path.all_after_first(f.path + '.')
	}
	return keys
}

fn decimal_of(f validation.Field) ?num.Decimal {
	if bound := f.bound() {
		if bound is num.Decimal {
			return bound
		}
		return none
	}
	if f.value is num.Decimal {
		return f.value
	}
	return none
}

fn is_float_integer(f validation.Field, v f64, unsigned bool) bool {
	if v != v || v - v != 0 {
		return false
	}
	txt := f.number_text()
	if txt != '' {
		rat := validation.parse_rat(txt) or { return false }
		if !rat.is_int() {
			return false
		}
		if unsigned {
			return rat.fits_uint64()
		}
		return rat.fits_int64()
	}
	if v != math.trunc(v) {
		return false
	}
	if unsigned {
		return v >= 0 && v < 18446744073709551616.0
	}
	return v >= -9223372036854775808.0 && v < 9223372036854775807.0
}

fn is_string_integer(value string, unsigned bool) bool {
	txt := validation.trim_space(value)
	if txt == '' {
		return false
	}
	mut digits := txt
	if digits[0] == `+` || digits[0] == `-` {
		digits = digits[1..]
	}
	if digits == '' || (digits != '0' && digits[0] == `0`) {
		return false
	}
	if unsigned {
		if txt[0] == `-` {
			return digits == '0'
		}
		validation.parse_u64(digits) or { return false }
		return true
	}
	validation.atoi(txt) or { return false }
	return true
}

fn sized(name string, replace map[string]string, cmp_float fn (f64) bool, cmp_rat fn (validation.Rat) bool) Check {
	return Check{
		name:    name
		passes:  fn [cmp_float, cmp_rat] (f validation.Field) bool {
			if dec := decimal_of(f) {
				val := validation.parse_rat(dec.str()) or { return false }
				return cmp_rat(val)
			}
			size := f.size() or { return false }
			if f.kind() == .number {
				val := exact(f, size) or { return false }
				return cmp_rat(val)
			}
			return cmp_float(size)
		}
		replace: fixed(replace)
	}
}

// exact_number returns a limit as an exact number and as text.
fn exact_number[T](n T) (validation.Rat, bool, string) {
	$if T is $int {
		$if T is u64 {
			return validation.rat_from_uint(n), true, n.str()
		} $else $if T is u32 {
			return validation.rat_from_uint(u64(n)), true, n.str()
		} $else {
			return validation.rat_from_int(i64(n)), true, i64(n).str()
		}
	} $else $if T is $float {
		bits := int(sizeof(T)) * 8
		txt := validation.format_float(f64(n), `f`, bits)
		rat := validation.parse_rat(validation.format_float(f64(n), `g`, bits)) or {
			return validation.Rat{}, false, txt
		}
		return rat, true, txt
	} $else {
		$compile_error('rule: a size limit must be a number')
	}
	return validation.Rat{}, false, ''
}

fn compared[F](name string, other &F, passes fn (f64, f64) bool) Check {
	ptr, typ, type_name := other_ref(other)
	return Check{
		name:        name
		other_ptr:   ptr
		other_typ:   typ
		other_name:  type_name
		passes_ref:  fn [passes] (f validation.Field, other_path string) bool {
			o := f.other(other_path)
			if o.kind() != f.kind() {
				return false
			}
			if f.kind() == .number {
				da := decimal_of(f)
				db := decimal_of(o)
				if da != none && db != none {
					return passes(f64((da or { num.Decimal{} }).cmp(db or { num.Decimal{} })),
						0)
				}
				mut a := ?validation.Rat(none)
				mut b := ?validation.Rat(none)
				if d := da {
					a = validation.parse_rat(d.str())
				} else if size := f.number() {
					a = exact(f, size)
				}
				if d := db {
					b = validation.parse_rat(d.str())
				} else if limit := o.number() {
					b = exact(o, limit)
				}
				ra := a or { return false }
				rb := b or { return false }
				return passes(f64(ra.cmp(rb)), 0)
			}
			size := f.size() or { return false }
			limit := o.size() or { return false }
			return passes(size, limit)
		}
		replace_ref: fn (f validation.Field, other_path string) map[string]string {
			o := f.other(other_path)
			if dec := decimal_of(o) {
				txt := validation.trim_space(o.number_text())
				return {
					'value': if txt != '' { txt } else { dec.str() }
				}
			}
			if limit := o.size() {
				// A number reads as the request sent it, such as 1e3.
				if o.kind() == .number {
					return {
						'value': validation.trim_space(o.number_text())
					}
				}
				return {
					'value': format(limit)
				}
			}
			return {
				'value': o.label()
			}
		}
	}
}

// exact reads a field's number as an exact fraction. A bound float field
// uses the float it holds, so input that rounds to a limit, such as
// 0.99999999999999999 into an f64, can't slip past lt, gt, max, min,
// between or size.
fn exact(f validation.Field, number f64) ?validation.Rat {
	if bound := f.bound() {
		match bound {
			num.Decimal {
				return validation.parse_rat(bound.str())
			}
			f32 {
				if !is_finite(f64(bound)) {
					return none
				}
				return validation.parse_rat(validation.format_float(f64(bound), `g`, 32))
			}
			f64 {
				if !is_finite(bound) {
					return none
				}
				return validation.parse_rat(validation.format_float(bound, `g`, 64))
			}
			i64 {
				return validation.rat_from_int(bound)
			}
			u64 {
				return validation.rat_from_uint(bound)
			}
			validation.Enum {
				return validation.rat_from_int(bound.number)
			}
			else {}
		}
	}
	value := f.value
	match value {
		i64 {
			return validation.rat_from_int(value)
		}
		u64 {
			return validation.rat_from_uint(value)
		}
		num.Decimal {
			return validation.parse_rat(value.str())
		}
		f32 {
			if !is_finite(f64(value)) {
				return none
			}
			return validation.parse_rat(validation.format_float(f64(value), `g`, 32))
		}
		string, f64 {
			return validation.parse_rat(f.number_text())
		}
		else {}
	}
	if !is_finite(number) {
		return none
	}
	return validation.parse_rat(validation.format_float(number, `g`, 64))
}

fn is_finite(f f64) bool {
	return f == f && f - f == 0
}

// format writes a size as Go's strconv.FormatFloat(n, 'f', -1, 64) does.
fn format(n f64) string {
	return validation.format_float(n, `f`, 64)
}

// is_list reports whether the field holds a list or a map.
fn is_list(f validation.Field) bool {
	return f.value is []validation.Value || f.value is map[string]validation.Value
}
