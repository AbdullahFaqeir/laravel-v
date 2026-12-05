module validation

import math

// parse_bool reads true or false from a bool, 0 or 1, or the text 1, true,
// on, yes, 0, false, off or no in any case.
pub fn parse_bool(value Value) ?bool {
	match value {
		bool {
			return value
		}
		f64 {
			if value == 0 || value == 1 {
				return value == 1
			}
		}
		f32 {
			if value == 0 || value == 1 {
				return value == 1
			}
		}
		i64 {
			if value == 0 || value == 1 {
				return value == 1
			}
		}
		u64 {
			if value == 0 || value == 1 {
				return value == 1
			}
		}
		string {
			match go_to_lower(value) {
				'1', 'true', 'on', 'yes' { return true }
				'0', 'false', 'off', 'no' { return false }
				else {}
			}
		}
		else {}
	}
	return none
}

// parse_int reads a whole number that fits in an i64: an integer, a whole
// float (from its spelling in number_text when it has one), or text with
// spaces around it.
pub fn parse_int(value Value, number_text string) ?i64 {
	match value {
		i64 {
			return value
		}
		u64 {
			if value <= u64(max_i64) {
				return i64(value)
			}
		}
		f32 {
			f := f64(value)
			if is_finite(f) && f == math.trunc(f) && f >= -9223372036854775808.0
				&& f < 9223372036854775807.0 {
				return i64(f)
			}
		}
		f64 {
			if number_text != '' {
				rat := parse_rat(number_text)?
				if !rat.is_int() {
					return none
				}
				return rat.int64()
			}
			if is_finite(value) && value == math.trunc(value) && value >= -9223372036854775808.0
				&& value < 9223372036854775807.0 {
				return i64(value)
			}
		}
		string {
			return atoi(trim_space(value))
		}
		else {}
	}
	return none
}

// UintResult is what parse_uint reads: the number, or that it was below
// zero.
pub struct UintResult {
pub:
	value    u64
	negative bool
	ok       bool
}

// parse_uint reads a whole number from 0 that fits in a u64, and tells a
// number below zero from one that isn't a whole number at all.
pub fn parse_uint(value Value, number_text string) UintResult {
	match value {
		u64 {
			return UintResult{
				value: value
				ok:    true
			}
		}
		i64 {
			if value < 0 {
				return UintResult{
					negative: true
				}
			}
			return UintResult{
				value: u64(value)
				ok:    true
			}
		}
		f32 {
			return uint_of_float(f64(value))
		}
		f64 {
			if number_text != '' {
				rat := parse_rat(number_text) or { return UintResult{} }
				if !rat.is_int() {
					return UintResult{}
				}
				if rat.sign() < 0 {
					return UintResult{
						negative: true
					}
				}
				n := rat.uint64() or { return UintResult{} }
				return UintResult{
					value: n
					ok:    true
				}
			}
			return uint_of_float(value)
		}
		string {
			mut trimmed := trim_space(value)
			if trimmed == '' {
				return UintResult{}
			}
			if trimmed[0] == `-` {
				rest := trimmed[1..]
				if rest.len == 0 || !all_digits(rest) {
					return UintResult{}
				}
				if rest.trim_left('0') == '' {
					return UintResult{
						ok: true
					}
				}
				return UintResult{
					negative: true
				}
			}
			if trimmed[0] == `+` {
				if trimmed.len < 2 || trimmed[1] < `0` || trimmed[1] > `9` {
					return UintResult{}
				}
				trimmed = trimmed[1..]
			}
			n := parse_u64(trimmed) or { return UintResult{} }
			return UintResult{
				value: n
				ok:    true
			}
		}
		else {}
	}
	return UintResult{}
}

fn uint_of_float(f f64) UintResult {
	if !is_finite(f) || f != math.trunc(f) {
		return UintResult{}
	}
	if f < 0 {
		return UintResult{
			negative: true
		}
	}
	if f >= 18446744073709551616.0 {
		return UintResult{}
	}
	return UintResult{
		value: u64(f)
		ok:    true
	}
}
