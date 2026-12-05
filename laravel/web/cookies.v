module web

import laravel.config
import laravel.cookie
import laravel.foundation

// read_cookies reads the request's Cookie headers, percent-unescaping each
// value, as the Go port's kernel does before the middleware runs.
pub fn (mut r Request) read_cookies() {
	r.cookie_list = parse_cookies(r)
	r.cookies_read = true
}

fn parse_cookies(r &Request) []cookie.Cookie {
	mut list := cookie.read_cookies(r.header.custom_values('Cookie'))
	for mut c in list {
		c.value = cookie.unescape(c.value)
	}
	return list
}

// cookies returns the incoming cookies, their values decoded, and
// decrypted on routes that run middleware.EncryptCookies.
pub fn (r &Request) cookies() []cookie.Cookie {
	if r.cookies_read {
		return r.cookie_list.clone()
	}
	return parse_cookies(r)
}

// cookie returns the incoming cookie of that name.
pub fn (r &Request) cookie(name string) ?cookie.Cookie {
	for c in r.cookies() {
		if c.name == name {
			return c
		}
	}
	return none
}

// cookie_value returns the decoded value of the incoming cookie of that
// name, or '' when there is none.
pub fn (r &Request) cookie_value(name string) string {
	c := r.cookie(name) or { return '' }
	return c.value
}

// set_cookies replaces the incoming cookies, as EncryptCookies does with
// the decrypted ones.
pub fn (mut r Request) set_cookies(cookies []cookie.Cookie) {
	r.cookie_list = cookies.clone()
	r.cookies_read = true
}

// sent_plain_cookie reports whether a test client sent the cookie of that
// name as plain text, which EncryptCookies leaves as it is. It is false
// outside tests.
pub fn (r &Request) sent_plain_cookie(name string) bool {
	return name in r.plain_cookies
}

// set_plain_cookies records the cookies a test client sends unencrypted.
pub fn (mut r Request) set_plain_cookies(names []string) {
	r.plain_cookies = names.clone()
}

// is_secure reports whether the request came over HTTPS.
pub fn (r &Request) is_secure() bool {
	return r.scheme == 'https'
}

fn session_config(r &Request) config.Session {
	app := foundation.app_from(r.ctx) or { return config.Session{} }
	return app.config.session
}

// finish_cookie returns a cookie as it is sent: with the session cookie's
// attributes where it has none of its own, and its value percent-encoded.
pub fn (r &Request) finish_cookie(c cookie.Cookie) cookie.Cookie {
	s := session_config(r)
	mut sent := c
	sent.value = cookie.escape(c.value)
	if sent.path == '' {
		sent.path = s.path
	}
	if sent.domain == '' {
		sent.domain = s.domain
	}
	if sent.same_site == .unset {
		sent.same_site = s.same_site
	}
	match s.secure {
		.always { sent.secure = true }
		.auto { sent.secure = sent.secure || r.is_secure() }
		.never {}
	}
	return sent
}

// browser_cookie_limit is the largest cookie browsers keep, in bytes.
pub const browser_cookie_limit = 4096

// ensure_browsers_keep fails when a cookie is too large for a browser to
// keep, which would lose it quietly. Outside debug and testing it reports
// the failure instead, so one large cookie doesn't take a page down.
pub fn (r &Request) ensure_browsers_keep(cookies []cookie.Cookie) ! {
	for c in cookies {
		// Escaping at most triples a value.
		if c.name.len + 1 + 3 * c.value.len <= browser_cookie_limit {
			continue
		}
		size := c.name.len + 1 + cookie.escape(c.value).len
		if size <= browser_cookie_limit {
			continue
		}
		err := error('web: the ${c.name} cookie is ${size} bytes, and browsers ignore cookies over ${browser_cookie_limit} bytes, so they won\'t keep it: store less in it, or, for the session cookie, choose another session driver')
		app := foundation.app_from(r.ctx) or { return err }
		if app.config.app.debug || app.config.app.env == config.testing {
			return err
		}
		report(r, err)
	}
}

// write_cookies adds a Set-Cookie header for each of the response's
// cookies, finished for the request.
pub fn (r &Request) write_cookies(mut res Response) {
	for c in res.cookies {
		line := r.finish_cookie(c).str()
		if line != '' {
			res.header.add_custom('Set-Cookie', line) or {}
		}
	}
}

// with_cookie attaches a cookie, in place of one of the same name, path
// and domain: web.text('Saved').with_cookie(cookie.forever('theme', 'dark')).
pub fn (r Response) with_cookie(c cookie.Cookie) Response {
	mut res := r
	res.cookies = res.cookies.filter(!(it.name == c.name && it.path == c.path
		&& it.domain == c.domain))
	res.cookies << c
	return res
}

// without_cookie attaches an expired cookie that tells the browser to
// remove the cookie of that name, at the session cookie's path and domain.
pub fn (r Response) without_cookie(name string) Response {
	return r.with_cookie(cookie.forget(name))
}
