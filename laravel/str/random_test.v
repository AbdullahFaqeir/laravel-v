module str

import time

// These are the Go port's random_test.go tests.

const hex_digits = '0123456789abcdef'

fn test_random_uses_every_letter_and_digit() {
	s := random(4000)
	assert s.len == 4000
	for c in 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789' {
		assert s.contains_u8(c), '${rune(c)} is missing'
	}
	assert s.trim('abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789') == ''
	assert random(0) == ''
	assert random(-3) == ''
}

fn test_password_has_each_kind_of_character() {
	for _ in 0 .. 50 {
		p := password(3)
		assert p.len == 3
		assert p.contains_any('abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ'), p
		assert p.contains_any('0123456789'), p
		assert p.contains_any(r'~!#$%^&*()-_.,<>?/\{}[]|:;'), p
	}
	assert password(0) == ''
	assert password(32).len == 32
}

// is_uuid reports whether text is a UUID of a version, in lower case.
fn is_uuid(text string, version u8) bool {
	if text.len != 36 {
		return false
	}
	for i, c in text {
		if i in [8, 13, 18, 23] {
			if c != `-` {
				return false
			}
		} else if !hex_digits.contains_u8(c) {
			return false
		}
	}
	return text[14] == version && text[19] in [`8`, `9`, `a`, `b`]
}

fn hex_milliseconds(h string) i64 {
	mut ms := u64(0)
	for c in h {
		ms = ms << 4 | u64(hex_digits.index_u8(c))
	}
	return i64(ms)
}

fn test_uuids() {
	first := uuid()
	second := uuid()
	assert is_uuid(first, `4`), first
	assert first != second

	before := time.now().unix_milli()
	id := uuid7()
	assert is_uuid(id, `7`), id
	ms := hex_milliseconds(id.replace('-', '')[..12])
	assert ms >= before && ms <= time.now().unix_milli(), '${id} holds ${ms} ms'
	time.sleep(2 * time.millisecond)
	later := uuid7()
	assert later > id
}

fn test_ulid() {
	before := time.now().unix_milli()
	id := ulid()
	assert id.len == 26
	assert id[0] >= `0` && id[0] <= `7`, id
	for c in id {
		assert crockford.contains_u8(c), id
	}
	mut bits := u64(0)
	for c in id[..10] {
		bits = bits << 5 | u64(crockford.index_u8(c))
	}
	ms := i64(bits)
	assert ms >= before && ms <= time.now().unix_milli(), '${id} holds ${ms} ms'
	time.sleep(2 * time.millisecond)
	later := ulid()
	assert later > id
}
