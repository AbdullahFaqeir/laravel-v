module str

import crypto.rand
import encoding.binary
import encoding.hex
import time

const ascii_letters = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ'
const ascii_digits = '0123456789'
const ascii_symbols = r'~!#$%^&*()-_.,<>?/\{}[]|:;'

// random_bytes reads from the system's secure random source. A system
// that can't give random bytes can't make a token safely, so it stops
// the program, as Go's crypto/rand does.
fn random_bytes(n int) []u8 {
	return rand.bytes(n) or { panic('str: the system gave no random bytes: ${err.msg()}') }
}

// random returns n random ASCII letters and digits from the system's
// secure random source, for tokens and secrets:
//
//	token := str.random(40)
//
// It returns an empty string when n is zero or less.
pub fn random(n int) string {
	alphabet := ascii_letters + ascii_digits
	mut b := []u8{len: if n > 0 { n } else { 0 }}
	for i in 0 .. b.len {
		b[i] = alphabet[below(alphabet.len)]
	}
	return b.bytestr()
}

// password returns a random password of n ASCII letters, digits and
// symbols. With 3 characters or more it has at least one of each kind.
pub fn password(n int) string {
	mut pools := [ascii_letters, ascii_digits, ascii_symbols]
	shuffle_strings(mut pools)
	size := if n > 0 { n } else { 0 }
	mut b := []u8{cap: size}
	for i in 0 .. (if size < pools.len { size } else { pools.len }) {
		pool := pools[i]
		b << pool[below(pool.len)]
	}
	all := ascii_letters + ascii_digits + ascii_symbols
	for b.len < n {
		b << all[below(all.len)]
	}
	shuffle_bytes(mut b)
	return b.bytestr()
}

// uuid returns a random version 4 UUID, such as
// "1b9d6bcd-bbfd-4b2d-9b5d-ab8dfbbd4bed".
pub fn uuid() string {
	mut b := random_bytes(16)
	b[6] = b[6] & 0x0f | 0x40
	b[8] = b[8] & 0x3f | 0x80
	return format_uuid(b)
}

// uuid7 returns a version 7 UUID: the time in milliseconds, then random
// bits. They sort by the millisecond they were made in, which suits a
// primary key; those of one millisecond sort in a random order.
pub fn uuid7() string {
	mut b := []u8{len: 6}
	b << random_bytes(10)
	put_milliseconds(mut b)
	b[6] = b[6] & 0x0f | 0x70
	b[8] = b[8] & 0x3f | 0x80
	return format_uuid(b)
}

fn format_uuid(b []u8) string {
	h := hex.encode(b)
	return h[..8] + '-' + h[8..12] + '-' + h[12..16] + '-' + h[16..20] + '-' + h[20..]
}

// crockford is the base 32 alphabet of ULIDs, which has no I, L, O or U.
const crockford = '0123456789ABCDEFGHJKMNPQRSTVWXYZ'

// ulid returns a ULID, 26 characters such as "01ARZ3NDEKTSV4RRFFQ69G5FAV":
// the time in milliseconds, then random bits. They sort by the
// millisecond they were made in, as text and as bytes; those of one
// millisecond sort in a random order.
pub fn ulid() string {
	mut b := []u8{len: 6}
	b << random_bytes(10)
	put_milliseconds(mut b)
	mut hi := binary.big_endian_u64(b[..8])
	mut lo := binary.big_endian_u64(b[8..])
	mut id := []u8{len: 26}
	for i := 25; i >= 0; i-- {
		id[i] = crockford[int(lo & 31)]
		lo = lo >> 5 | hi << 59
		hi >>= 5
	}
	return id.bytestr()
}

// put_milliseconds writes the Unix time in milliseconds to b's first 6
// bytes.
fn put_milliseconds(mut b []u8) {
	mut ms := []u8{len: 8}
	binary.big_endian_put_u64(mut ms, u64(time.now().unix_milli()))
	for i in 0 .. 6 {
		b[i] = ms[i + 2]
	}
}

// below returns a random number from 0 to n-1, each as likely as the
// others.
fn below(n int) int {
	bound := u64(n)
	limit := (u64(0) - bound) % bound
	for {
		r := binary.big_endian_u64(random_bytes(8))
		if r >= limit {
			return int(r % bound)
		}
	}
	return 0
}

// shuffle_bytes puts bytes in a random order.
fn shuffle_bytes(mut items []u8) {
	for i := items.len - 1; i > 0; i-- {
		j := below(i + 1)
		held := items[i]
		items[i] = items[j]
		items[j] = held
	}
}

// shuffle_strings puts strings in a random order.
fn shuffle_strings(mut items []string) {
	for i := items.len - 1; i > 0; i-- {
		j := below(i + 1)
		held := items[i]
		items[i] = items[j]
		items[j] = held
	}
}
