module laraveltest

import x.json2
import laravel.cookie
import laravel.crypt
import laravel.middleware
import laravel.session

// with_session starts a session holding data, keeps its cookie in the
// client's jar, and returns c. Keys may be dot paths, as session.put
// takes them:
//
//	client.with_session({'coupon': json2.Any('WELCOME10')}).post('/orders', {}).assert_session_missing('coupon')
//
// Every client made from the same new shares the jar, so they send this
// session until a response replaces it. The application's web middleware
// has to start sessions with a store (the memory driver tests use), not
// the cookie driver.
pub fn (c &Client) with_session(data map[string]json2.Any) &Client {
	mut found := false
	mut store := ?session.Store(none)
	mut encrypt_cookies := ?middleware.EncryptCookies(none)
	for mw in c.app.web_middleware {
		if mw is middleware.StartSession {
			found = true
			store = mw.store
		} else if mw is middleware.EncryptCookies {
			encrypt_cookies = mw
		}
	}
	if !found {
		panic('laraveltest: with_session needs the StartSession middleware, which the web middleware group starts with')
	}
	mut kept := store or {
		panic('laraveltest: with_session needs a session store, but SESSION_DRIVER is cookie: test with the memory driver, which laraveltest sets')
	}
	mut s := session.new('', '')
	for key, value in data {
		s.put_any(key, value)
	}
	ctx := c.context()
	encrypter := crypt.from(ctx) or { panic(err.msg()) }
	cfg := c.app.app.config.session
	mut payload := s.encode()
	if cfg.encrypt {
		payload = encrypter.encrypt_string(payload)
	}
	id := s.id()
	kept.write(ctx, id, payload, session.Write{}) or { panic(err.msg()) }
	mut value := id
	if ec := encrypt_cookies {
		if ec.encrypts(cfg.cookie) {
			value = cookie.encrypt(encrypter, cfg.cookie, value)
		}
	}
	c.set_cookie(cfg.cookie, value)
	return c
}
