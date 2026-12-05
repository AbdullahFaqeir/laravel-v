module mimetype

import encoding.binary

// Scanning helpers, after mimetype's internal/scan package. A scanner is
// a []u8 that each call moves forward, as Go's scan.Bytes is.

// advance moves b forward n bytes, and reports whether it had them.
fn advance(mut b []u8, n int) bool {
	if n < 0 || b.len < n {
		return false
	}
	b = b[n..]
	return true
}

// trim_lws trims whitespace from the start of b.
fn trim_lws(mut b []u8) {
	mut first := 0
	for first < b.len && byte_is_ws(b[first]) {
		first++
	}
	b = b[first..]
}

// first_non_ws returns the first byte of b that isn't whitespace, or 0.
fn first_non_ws(b []u8) u8 {
	for c in b {
		if !byte_is_ws(c) {
			return c
		}
	}
	return 0
}

// peek returns the first byte of b, or 0 when b is empty.
fn peek(b []u8) u8 {
	return if b.len > 0 { b[0] } else { u8(0) }
}

// pop removes and returns the first byte of b, or 0 when b is empty.
fn pop(mut b []u8) u8 {
	if b.len > 0 {
		ret := b[0]
		b = b[1..]
		return ret
	}
	return 0
}

// pop_until moves b up to, and not past, the first byte in stop_at, or to
// its end, and returns the bytes it moved over.
fn pop_until(mut b []u8, stop_at []u8) []u8 {
	if b.len == 0 {
		return []u8{}
	}
	mut i := index_any(b, stop_at)
	if i == -1 {
		i = b.len
	}
	prefix := unsafe { b[..i] }
	b = b[i..]
	return prefix
}

// read_slice is pop_until of one byte, with that byte.
fn read_slice(mut b []u8, stop_at u8) []u8 {
	if b.len == 0 {
		return []u8{}
	}
	mut i := index_byte(b, stop_at)
	if i == -1 {
		i = b.len
	} else {
		i++
	}
	prefix := unsafe { b[..i] }
	b = b[i..]
	return prefix
}

// line returns the first line of b and moves b past it and one newline.
fn line(mut b []u8) []u8 {
	mut l := pop_until(mut b, [u8(`\n`)])
	if l.len > 0 && l[l.len - 1] == `\r` {
		l = l[..l.len - 1]
	}
	advance(mut b, 1)
	return l
}

fn read_u16(mut b []u8) ?u16 {
	if b.len < 2 {
		return none
	}
	v := binary.little_endian_u16(b)
	b = b[2..]
	return v
}

fn read_u32(mut b []u8) ?u32 {
	if b.len < 4 {
		return none
	}
	v := binary.little_endian_u32(b)
	b = b[4..]
	return v
}

fn read_u32be(mut b []u8) ?u32 {
	if b.len < 4 {
		return none
	}
	v := binary.big_endian_u32(b)
	b = b[4..]
	return v
}

// The flags of search and match.
const compact_ws = 1
// ignore_case matches a lower case letter of the pattern with lower case,
// and an upper case one with both cases.
const ignore_case = 2
// full_word needs the input to go on with whitespace after the match.
const full_word = 4

// search finds pattern p in b, and returns where it starts and how many
// bytes of b it took, or -1.
fn search(b []u8, p []u8, flags int) (int, int) {
	lb, lp := b.len, p.len
	if lp == 0 {
		return 0, 0
	}
	if lb == 0 {
		return -1, 0
	}
	if flags == 0 {
		i := index(b, p)
		if i == -1 {
			return -1, 0
		}
		return i, lp
	}
	for i in 0 .. lb {
		if lb - i < lp {
			return -1, 0
		}
		l := match_bytes(b[i..], p, flags)
		if l != -1 {
			return i, l
		}
	}
	return -1, 0
}

// match_bytes returns how many bytes of b pattern p took, or -1 when it
// doesn't match.
fn match_bytes(given []u8, pattern []u8, flags int) int {
	mut b := unsafe { given }
	mut p := unsafe { pattern }
	l := b.len
	if p.len == 0 {
		return 0
	}
	if l == 0 {
		return -1
	}
	if flags == 0 || flags == full_word {
		if !has_prefix(b, p) {
			return -1
		}
		b = b[p.len..]
		p = p[p.len..]
	} else {
		for b.len > 0 {
			if p.len == 0 {
				break
			}
			if flags & ignore_case > 0 && is_upper(p[0]) {
				if upper(b[0]) != p[0] {
					return -1
				}
				b, p = b[1..], p[1..]
			} else if flags & compact_ws > 0 && byte_is_ws(p[0]) {
				p = p[1..]
				if !byte_is_ws(b[0]) {
					return -1
				}
				b = b[1..]
				if p.len > 0 && !byte_is_ws(p[0]) {
					trim_lws(mut b)
				}
			} else {
				if b[0] != p[0] {
					return -1
				}
				b, p = b[1..], p[1..]
			}
		}
	}
	if p.len > 0 {
		return -1
	}
	if flags & full_word > 0 {
		if b.len > 0 && !byte_is_ws(b[0]) {
			return -1
		}
	}
	return l - b.len
}

fn is_upper(c u8) bool {
	return c >= `A` && c <= `Z`
}

fn upper(c u8) u8 {
	if c >= `a` && c <= `z` {
		return c - (`a` - `A`)
	}
	return c
}

fn byte_is_ws(c u8) bool {
	return c == `\t` || c == `\n` || c == 0x0c || c == `\r` || c == ` `
}

const ascii_spaces = [u8(` `), `\r`, `\n`, 0x0c, `\t`]
// The bytes functions of Go's standard library that the detectors use.

fn has_prefix(b []u8, p []u8) bool {
	if b.len < p.len {
		return false
	}
	for i in 0 .. p.len {
		if b[i] != p[i] {
			return false
		}
	}
	return true
}

fn eq_bytes(a []u8, b []u8) bool {
	if a.len != b.len {
		return false
	}
	for i in 0 .. a.len {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

fn index_byte(b []u8, c u8) int {
	for i, x in b {
		if x == c {
			return i
		}
	}
	return -1
}

fn index_any(b []u8, chars []u8) int {
	for i, x in b {
		if x in chars {
			return i
		}
	}
	return -1
}

fn index(b []u8, p []u8) int {
	if p.len == 0 {
		return 0
	}
	if p.len > b.len {
		return -1
	}
	for i := 0; i <= b.len - p.len; i++ {
		if b[i] == p[0] && has_prefix(b[i..], p) {
			return i
		}
	}
	return -1
}

fn contains(b []u8, p []u8) bool {
	return index(b, p) != -1
}

// trim_space trims whitespace from both ends of b, as Go's
// bytes.TrimSpace does: ASCII whitespace, and Unicode's in UTF-8.
fn trim_space(b []u8) []u8 {
	mut start := 0
	for start < b.len {
		r, size := decode_rune(b[start..])
		if !is_unicode_space(r) {
			break
		}
		start += size
	}
	mut end := b.len
	for end > start {
		r, size := decode_last_rune(b[start..end])
		if !is_unicode_space(r) {
			break
		}
		end -= size
	}
	return b[start..end]
}

// is_unicode_space is Go's unicode.IsSpace.
fn is_unicode_space(r rune) bool {
	if r <= 0xff {
		return r in [`\t`, `\n`, 0x0b, 0x0c, `\r`, ` `, 0x85, 0xa0]
	}
	return r == 0x1680 || (r >= 0x2000 && r <= 0x200a) || r == 0x2028 || r == 0x2029
		|| r == 0x202f || r == 0x205f || r == 0x3000
}

const rune_error = rune(0xfffd)

// decode_rune decodes the first UTF-8 rune of b as Go's utf8.DecodeRune
// does: an invalid encoding is rune_error with a size of 1, and an empty
// b is rune_error with a size of 0.
fn decode_rune(b []u8) (rune, int) {
	if b.len == 0 {
		return rune_error, 0
	}
	c0 := b[0]
	if c0 < 0x80 {
		return rune(c0), 1
	}
	mut size := 0
	mut min := rune(0)
	mut r := rune(0)
	if c0 >= 0xc2 && c0 <= 0xdf {
		size, min, r = 2, 0x80, rune(c0 & 0x1f)
	} else if c0 >= 0xe0 && c0 <= 0xef {
		size, min, r = 3, 0x800, rune(c0 & 0x0f)
	} else if c0 >= 0xf0 && c0 <= 0xf4 {
		size, min, r = 4, 0x10000, rune(c0 & 0x07)
	} else {
		return rune_error, 1
	}
	if b.len < size {
		// A truncated sequence is an error of one byte, but only when
		// the bytes it has are valid continuations, as Go checks byte by
		// byte; either way the size is 1.
		return rune_error, 1
	}
	for i in 1 .. size {
		c := b[i]
		mut lo, mut hi := u8(0x80), u8(0xbf)
		if i == 1 {
			if c0 == 0xe0 {
				lo = 0xa0
			} else if c0 == 0xed {
				hi = 0x9f
			} else if c0 == 0xf0 {
				lo = 0x90
			} else if c0 == 0xf4 {
				hi = 0x8f
			}
		}
		if c < lo || c > hi {
			return rune_error, 1
		}
		r = rune(u32(r) << 6) | rune(c & 0x3f)
	}
	if r < min {
		return rune_error, 1
	}
	return r, size
}

// decode_last_rune decodes the last UTF-8 rune of b as Go's
// utf8.DecodeLastRune does.
fn decode_last_rune(b []u8) (rune, int) {
	end := b.len
	if end == 0 {
		return rune_error, 0
	}
	if b[end - 1] < 0x80 {
		return rune(b[end - 1]), 1
	}
	lim := if end - 4 > 0 { end - 4 } else { 0 }
	mut start := end - 2
	for start >= lim {
		if b[start] & 0xc0 != 0x80 {
			break
		}
		start--
	}
	if start < 0 {
		start = 0
	}
	r, size := decode_rune(b[start..end])
	if start + size != end {
		return rune_error, 1
	}
	return r, size
}

fn to_lower_ascii(b []u8) []u8 {
	mut out := []u8{len: b.len}
	for i, c in b {
		out[i] = if c >= `A` && c <= `Z` { c + 32 } else { c }
	}
	return out
}
