// Module pcg ports the PCG generator of Go's math/rand/v2 and the methods
// of its Rand that the factories use, so a seed gives the same values in
// V as in the Go port.
module pcg

import math.bits

// Pcg is Go's PCG: a 128-bit linear congruential generator with the DXSM
// output function.
pub struct Pcg {
mut:
	hi u64
	lo u64
}

// new_pcg returns a generator seeded with two numbers, as Go's NewPCG.
pub fn new_pcg(seed1 u64, seed2 u64) Pcg {
	return Pcg{
		hi: seed1
		lo: seed2
	}
}

fn (mut p Pcg) next() (u64, u64) {
	mul_hi := u64(2549297995355413924)
	mul_lo := u64(4865540595714422341)
	inc_hi := u64(6364136223846793005)
	inc_lo := u64(1442695040888963407)
	mut hi, mut lo := bits.mul_64(p.lo, mul_lo)
	hi += p.hi * mul_lo + p.lo * mul_hi
	lo2, c := bits.add_64(lo, inc_lo, 0)
	hi2, _ := bits.add_64(hi, inc_hi, c)
	p.lo = lo2
	p.hi = hi2
	return hi2, lo2
}

// u64 returns a random 64-bit number.
pub fn (mut p Pcg) u64() u64 {
	mut hi, lo := p.next()
	cheap_mul := u64(0xda942042e4dd58b5)
	hi ^= hi >> 32
	hi *= cheap_mul
	hi ^= hi >> 48
	hi *= (lo | 1)
	return hi
}

// Rand draws numbers from a Pcg as Go's Rand does.
pub struct Rand {
mut:
	src Pcg
}

// new returns a Rand over a generator.
pub fn new(src Pcg) Rand {
	return Rand{
		src: src
	}
}

// u64 returns a random 64-bit number.
pub fn (mut r Rand) u64() u64 {
	return r.src.u64()
}

// u64n returns a number in [0, n). It panics when n is 0.
pub fn (mut r Rand) u64n(n u64) u64 {
	if n == 0 {
		panic('invalid argument to u64n')
	}
	return r.uint64n(n)
}

fn (mut r Rand) uint64n(n u64) u64 {
	if n & (n - 1) == 0 {
		return r.u64() & (n - 1)
	}
	mut hi, mut lo := bits.mul_64(r.u64(), n)
	if lo < n {
		thresh := (-n) % n
		for lo < thresh {
			hi, lo = bits.mul_64(r.u64(), n)
		}
	}
	return hi
}

// intn returns a number in [0, n). It panics when n isn't positive.
pub fn (mut r Rand) intn(n int) int {
	if n <= 0 {
		panic('invalid argument to intn')
	}
	return int(r.uint64n(u64(n)))
}

// i64n returns a number in [0, n). It panics when n isn't positive.
pub fn (mut r Rand) i64n(n i64) i64 {
	if n <= 0 {
		panic('invalid argument to i64n')
	}
	return i64(r.uint64n(u64(n)))
}

// f64 returns a number in [0.0, 1.0).
pub fn (mut r Rand) f64() f64 {
	return f64(r.u64() << 11 >> 11) / f64(u64(1) << 53)
}
