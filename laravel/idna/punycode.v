module idna

// Punycode, RFC 3492, as golang.org/x/net/idna writes and reads it.

const puny_base = 36
const puny_damp = 700
const puny_initial_bias = 72
const puny_initial_n = 128
const puny_skew = 38
const puny_tmax = 26
const puny_tmin = 1
const max_i32 = i64(2147483647)

fn puny_error(s string) IError {
	return LabelError{
		label: s
		code:  'P4'
	}
}

// decode reads the Punycode of a label, after its xn-- prefix.
fn decode(encoded string) !string {
	if encoded == '' {
		return ''
	}
	mut pos := 1 + (encoded.last_index('-') or { -1 })
	if pos == 1 {
		return puny_error(encoded)
	}
	if pos == encoded.len {
		return encoded[..encoded.len - 1]
	}
	mut output := []rune{cap: encoded.len}
	if pos != 0 {
		output << runes_of(encoded[..pos - 1])
	}
	mut i := i32(0)
	mut n := i32(puny_initial_n)
	mut bias := i32(puny_initial_bias)
	for pos < encoded.len {
		old_i := i
		mut w := i32(1)
		mut k := i32(puny_base)
		for {
			if pos == encoded.len {
				return puny_error(encoded)
			}
			digit := decode_digit(encoded[pos]) or { return puny_error(encoded) }
			pos++
			i = madd(i, digit, w) or { return puny_error(encoded) }
			mut t := k - bias
			if k <= bias {
				t = puny_tmin
			} else if k >= bias + puny_tmax {
				t = puny_tmax
			}
			if digit < t {
				break
			}
			w = madd(0, w, puny_base - t) or { return puny_error(encoded) }
			k += puny_base
		}
		if output.len >= 1024 {
			return puny_error(encoded)
		}
		x := i32(output.len + 1)
		bias = adapt(i - old_i, x, old_i == 0)
		n += i / x
		i %= x
		if n < 0 || n > 0x10FFFF {
			return puny_error(encoded)
		}
		output.insert(int(i), rune(n))
		i++
	}
	mut b := []string{cap: output.len}
	for r in output {
		b << encode_rune(r)
	}
	return b.join('')
}

// encode writes a label as prefix and its Punycode.
fn encode(prefix string, s string) !string {
	mut output := []u8{cap: prefix.len + 1 + 2 * s.len}
	output << prefix.bytes()
	mut delta := i32(0)
	mut n := i32(puny_initial_n)
	mut bias := i32(puny_initial_bias)
	mut b := i32(0)
	mut remaining := i32(0)
	runes := runes_of(s)
	for r in runes {
		if r == 0xFFFD {
			return LabelError{
				label: s
				code:  'A3'
			}
		}
		if r < 0x80 {
			b++
			output << u8(r)
		} else {
			remaining++
		}
	}
	mut h := b
	if b > 0 {
		output << `-`
	}
	for remaining != 0 {
		mut m := i32(0x7fffffff)
		for r in runes {
			if m > i32(r) && i32(r) >= n {
				m = i32(r)
			}
		}
		delta = madd(delta, m - n, h + 1) or { return puny_error(s) }
		n = m
		for r in runes {
			if i32(r) < n {
				delta++
				if delta < 0 {
					return puny_error(s)
				}
				continue
			}
			if i32(r) > n {
				continue
			}
			mut q := delta
			mut k := i32(puny_base)
			for {
				mut t := k - bias
				if k <= bias {
					t = puny_tmin
				} else if k >= bias + puny_tmax {
					t = puny_tmax
				}
				if q < t {
					break
				}
				output << encode_digit(t + (q - t) % (puny_base - t))
				q = (q - t) / (puny_base - t)
				k += puny_base
			}
			output << encode_digit(q)
			bias = adapt(delta, h + 1, h == b)
			delta = 0
			h++
			remaining--
		}
		delta++
		n++
	}
	return output.bytestr()
}

fn madd(a i32, b i32, c i32) ?i32 {
	p := i64(b) * i64(c)
	if p > max_i32 - i64(a) {
		return none
	}
	return a + i32(p)
}

fn decode_digit(x u8) ?i32 {
	if x >= `0` && x <= `9` {
		return i32(x) - (i32(`0`) - 26)
	}
	if x >= `A` && x <= `Z` {
		return i32(x - `A`)
	}
	if x >= `a` && x <= `z` {
		return i32(x - `a`)
	}
	return none
}

fn encode_digit(digit i32) u8 {
	if digit >= 0 && digit < 26 {
		return u8(digit + `a`)
	}
	if digit >= 26 && digit < 36 {
		return u8(digit + (i32(`0`) - 26))
	}
	panic('idna: internal error in punycode encoding')
}

fn adapt(delta_in i32, num_points i32, first_time bool) i32 {
	mut delta := delta_in
	if first_time {
		delta /= puny_damp
	} else {
		delta /= 2
	}
	delta += delta / num_points
	mut k := i32(0)
	for delta > ((puny_base - puny_tmin) * puny_tmax) / 2 {
		delta /= puny_base - puny_tmin
		k += puny_base
	}
	return k + (puny_base - puny_tmin + 1) * delta / (delta + puny_skew)
}
