module jinja

import math.big

// MiniJinja keeps integers as i64 or u64, and as i128 or u128 when they
// grow past those. V has no 128-bit integers, so they are math.big
// integers kept within the 128-bit ranges, and the arithmetic checks those
// ranges as Rust's checked_* methods do.

const i128_max = big.integer_from_string('170141183460469231731687303715884105727') or {
	panic(err)
}
const i128_min = big.integer_from_string('-170141183460469231731687303715884105728') or {
	panic(err)
}
const two_pow_128 = big.integer_from_string('340282366920938463463374607431768211456') or {
	panic(err)
}
const i64_max_big = big.integer_from_i64(max_i64)
const i64_min_big = big.integer_from_i64(min_i64)
const u64_max_big = big.integer_from_u64(max_u64)

fn fits_i128(v big.Integer) bool {
	return v >= i128_min && v <= i128_max
}

fn fits_u128(v big.Integer) bool {
	return v.signum >= 0 && v <= u128_max
}

fn fits_i64(v big.Integer) bool {
	return v >= i64_min_big && v <= i64_max_big
}

fn fits_u64(v big.Integer) bool {
	return v.signum >= 0 && v <= u64_max_big
}

fn big_to_i64(v big.Integer) i64 {
	return v.str().i64()
}

fn big_to_u64(v big.Integer) u64 {
	return v.str().u64()
}

fn big_to_f64(v big.Integer) f64 {
	// Through the decimal text, which strconv rounds correctly.
	return v.str().f64()
}

// wrap_u128_to_i128 is Rust's `u128 as i128`.
fn wrap_u128_to_i128(v big.Integer) big.Integer {
	if v > i128_max {
		return v - two_pow_128
	}
	return v
}

// euclid_div_rem returns Rust's div_euclid and rem_euclid of a and b
// (b != 0).
fn euclid_div_rem(a big.Integer, b big.Integer) (big.Integer, big.Integer) {
	// big's div_mod truncates toward zero for the magnitude; build the
	// truncated quotient and remainder, then adjust.
	q_abs, r_abs := a.abs().div_mod(b.abs())
	mut q := if (a.signum < 0) != (b.signum < 0) { q_abs.neg() } else { q_abs }
	mut r := if a.signum < 0 { r_abs.neg() } else { r_abs }
	if r.signum < 0 {
		if b.signum > 0 {
			q = q - big.one_int
			r = r + b
		} else {
			q = q + big.one_int
			r = r - b
		}
	}
	return q, r
}

// f64_to_i128 is Rust's saturating `f as i128` for a finite value.
fn f64_trunc_to_big(f f64) big.Integer {
	text := f64_display(f).all_before('.')
	return big.integer_from_string(text) or { big.zero_int }
}

fn parse_big(digits string) big.Integer {
	return big.integer_from_string(digits) or { big.zero_int }
}

fn big_is_zero(v big.Integer) bool {
	return v.signum == 0
}
