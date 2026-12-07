module middleware

import context
import laravel.cookie
import laravel.crypt
import laravel.web

// EncryptCookies encrypts the cookies a response sets and decrypts the ones
// a request sends, with the application's key, as Laravel does; the web
// group runs it. A cookie that doesn't decrypt is dropped. except names
// cookies that stay plain.
pub struct EncryptCookies {
pub:
	except []string
}

const encrypted_cookies_key = 'laravel.middleware.encrypt_cookies'

pub fn (m EncryptCookies) handle(mut r web.Request, next web.Next) web.Response {
	encrypter := crypt.from(r) or { return web.fail(err) }
	mut received := []cookie.Cookie{}
	for c in r.cookies() {
		mut kept := c
		if m.encrypts(c.name) && !r.sent_plain_cookie(c.name) {
			kept.value = cookie.decrypt(encrypter, c.name, c.value) or { continue }
		}
		received << kept
	}
	r.set_cookies(received)
	r.ctx = context.with_value(r.ctx, encrypted_cookies_key, context.Any(&m))
	mut res := next(mut r)
	for i, c in res.cookies {
		if !m.encrypts(c.name) {
			continue
		}
		mut encrypted := c
		encrypted.value = cookie.encrypt(encrypter, c.name, c.value)
		res.cookies[i] = encrypted
	}
	return res
}

// encrypts reports whether the middleware encrypts the cookie name.
pub fn (m EncryptCookies) encrypts(name string) bool {
	return name !in m.except
}

// encrypts_cookie reports whether the request's EncryptCookies encrypts the
// cookie of that name, and whether it runs at all.
pub fn encrypts_cookie(r &web.Request, name string) (bool, bool) {
	v := r.ctx.value(encrypted_cookies_key) or { return false, false }
	if v is &EncryptCookies {
		return v.encrypts(name), true
	}
	return false, false
}
