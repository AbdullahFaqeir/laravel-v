// Module cookie makes and encrypts HTTP cookies, as the Go port's cookie
// package: new, session, forever and forget mark cookies HttpOnly, and a
// response's cookie takes the session cookie's path, domain, Secure and
// SameSite when it doesn't set them. middleware.EncryptCookies encrypts
// what goes out with encrypt and decrypts what comes in with decrypt.
module cookie

import crypto.hmac
import crypto.sha1
import time
import laravel.crypt

// new returns an HttpOnly cookie that the browser keeps for lifetime. A
// lifetime of zero or less makes a session cookie, and one under a second
// is rounded up to a second.
pub fn new(name string, value string, lifetime time.Duration) Cookie {
	mut c := session(name, value)
	if lifetime > 0 {
		secs := int(i64(lifetime) / i64(time.second))
		c.max_age = if secs > 1 { secs } else { 1 }
	}
	return c
}

// session returns an HttpOnly cookie that lasts until the browser closes.
pub fn session(name string, value string) Cookie {
	return Cookie{
		name:      name
		value:     value
		http_only: true
	}
}

// forever returns an HttpOnly cookie that the browser keeps for 400 days,
// the longest browsers allow.
pub fn forever(name string, value string) Cookie {
	return new(name, value, 400 * 24 * time.hour)
}

// forget returns an expired cookie that tells the browser to remove the
// cookie of that name. Browsers remove a cookie only for the path and
// domain it was set with, so set them when the cookie had them.
pub fn forget(name string) Cookie {
	mut c := session(name, '')
	c.max_age = -1
	return c
}

// encrypt encrypts a cookie's value, after a prefix made from its name and
// the key, so that a value copied into another cookie doesn't decrypt.
pub fn encrypt(encrypter &crypt.Encrypter, name string, value string) string {
	return encrypter.encrypt_string(prefix(name, encrypter.keys()[0]) + value)
}

// decrypt decrypts a value encrypt made for the cookie of that name, or
// fails when it was changed, made for another cookie, or encrypted with a
// key the encrypter doesn't hold.
pub fn decrypt(encrypter &crypt.Encrypter, name string, value string) ?string {
	decrypted := encrypter.decrypt_string(value) or { return none }
	for key in encrypter.keys() {
		p := prefix(name, key)
		if decrypted.starts_with(p) {
			return decrypted[p.len..]
		}
	}
	return none
}

// prefix is Laravel's prefix of a cookie's value: the hex HMAC-SHA1 of the
// name and "v2", and a pipe.
fn prefix(name string, key []u8) string {
	return hmac.new(key, (name + 'v2').bytes(), sha1.sum, sha1.block_size).hex() + '|'
}

const upper_hex = '0123456789ABCDEF'

fn unreserved(c u8) bool {
	return (c >= `a` && c <= `z`) || (c >= `A` && c <= `Z`) || (c >= `0` && c <= `9`) || c == `-`
		|| c == `_` || c == `.` || c == `~`
}

// escape percent-encodes a value for the Set-Cookie header, as PHP's
// rawurlencode: every byte but letters, digits and -_.~ becomes %XX. The
// kernel escapes each cookie it sends.
pub fn escape(value string) string {
	if value.bytes().all(unreserved(it)) {
		return value
	}
	mut b := []u8{cap: value.len * 3}
	for c in value {
		if unreserved(c) {
			b << c
		} else {
			b << `%`
			b << upper_hex[c >> 4]
			b << upper_hex[c & 15]
		}
	}
	return b.bytestr()
}

// unescape reverses escape, as Go's url.PathUnescape: a value with a %
// that isn't followed by two hex digits comes back as it is, and a plus
// stays a plus.
pub fn unescape(value string) string {
	if !value.contains('%') {
		return value
	}
	mut b := []u8{cap: value.len}
	mut i := 0
	for i < value.len {
		if value[i] == `%` {
			if i + 2 >= value.len {
				return value
			}
			hi := unhex(value[i + 1]) or { return value }
			lo := unhex(value[i + 2]) or { return value }
			b << (hi << 4) | lo
			i += 3
			continue
		}
		b << value[i]
		i++
	}
	return b.bytestr()
}

fn unhex(c u8) ?u8 {
	return match true {
		c >= `0` && c <= `9` { c - `0` }
		c >= `a` && c <= `f` { c - `a` + 10 }
		c >= `A` && c <= `F` { c - `A` + 10 }
		else { none }
	}
}
