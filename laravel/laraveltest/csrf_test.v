// The Go port's middleware/csrf_test.go.
module laraveltest

import os
import time
import laravel
import laravel.config
import laravel.cookie
import laravel.middleware
import laravel.routing
import laravel.session
import laravel.web

const csrf_test_key = 'base64:AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE='

fn csrf_options(stack []web.Middleware, key string) laravel.Options {
	return laravel.Options{
		root:      os.temp_dir()
		// The stacks start sessions that the cookie keeps.
		env:       {
			'APP_ENV':        'testing'
			'APP_DEBUG':      'false'
			'SESSION_DRIVER': 'cookie'
		}
		configure:  fn [key] (mut cfg config.Config, mut _ config.Env) {
			cfg.app.key = key
		}
		// The routes bring their own stack in place of the web group's.
		middleware: fn (mut m laravel.Middleware, _ &config.Config) {
			m.web = []
		}
		routes:    laravel.Routes{
			web: fn [stack] (mut route routing.Router, _ &config.Config) {
				saved := fn (mut r web.Request) web.Response {
					return web.text('saved')
				}
				mut g := route.middleware(...stack)
				g.get('/profile', saved)
				g.post('/profile', saved)
				g.post('/webhooks/stripe', saved)
			}
		}
	}
}

// serve_csrf returns a client whose requests come from another site, so
// only a token lets them through.
fn serve_csrf(protect middleware.ValidateCSRFToken) &Client {
	c := new(csrf_options([web.Middleware(middleware.EncryptCookies{}), middleware.StartSession{},
		protect], csrf_test_key))
	return c.with_header('Sec-Fetch-Site', 'cross-site')
}

fn session_token(res TestResponse) string {
	mut s := res.request.session()
	return s.token()
}

fn test_requests_that_change_state_need_the_sessions_token() {
	c := serve_csrf(middleware.ValidateCSRFToken{})
	token := session_token(c.get('/profile').assert_ok())
	c.post('/profile', {}).assert_status(419).assert_see('Page Expired')
	c.post_json('/profile', map[string]string{}).assert_status(419).assert_see('CSRF token mismatch.')
	c.post('/profile', {
		'_token': 'wrong'
	}).assert_status(419)
	c.with_header('X-CSRF-TOKEN', token + 'x').post('/profile', {}).assert_status(419)
	c.post('/profile', {
		'_token': token
	}).assert_ok().assert_see('saved')
	c.post('/profile?_token=${token}', {}).assert_status(419)
	c.post_json('/profile', {
		'_token': token
	}).assert_ok()
	c.with_header('X-CSRF-TOKEN', token).post('/profile', {}).assert_ok()
}

fn test_the_token_cookie_is_readable_by_javascript_and_accepted_back_encrypted() {
	c := serve_csrf(middleware.ValidateCSRFToken{})
	res := c.get('/profile')
	token := session_token(res)
	sent := res.assert_cookie('XSRF-TOKEN', token).cookie('XSRF-TOKEN') or { panic('none') }
	assert !sent.http_only && sent.max_age == 120 * 60
	mut encrypted := ''
	for header in res.res.header.custom_values('Set-Cookie') {
		if parsed := cookie.parse_set_cookie(header) {
			if parsed.name == 'XSRF-TOKEN' {
				encrypted = cookie.unescape(parsed.value)
			}
		}
	}
	c.with_header('X-XSRF-TOKEN', encrypted).post('/profile', {}).assert_ok()
	c.with_header('X-XSRF-TOKEN', token).post('/profile', {}).assert_status(419)
}

fn test_a_plain_xsrf_cookie_is_accepted_when_unencrypted() {
	for name, stack in {
		'excepted from EncryptCookies': [web.Middleware(middleware.EncryptCookies{
			except: ['XSRF-TOKEN']
		}), middleware.StartSession{}, middleware.ValidateCSRFToken{}]
		'without EncryptCookies':       [web.Middleware(middleware.StartSession{
			store: session.Store(session.new_memory_store(time.hour))
		}), middleware.ValidateCSRFToken{}]
	} {
		c := new(csrf_options(stack, csrf_test_key)).with_header('Sec-Fetch-Site', 'cross-site')
		res := c.get('/profile').assert_ok()
		token := session_token(res)
		mut got := ''
		for header in res.res.header.custom_values('Set-Cookie') {
			if header.starts_with('XSRF-TOKEN=') {
				got = header['XSRF-TOKEN='.len..].all_before(';')
			}
		}
		assert got == token, '${name}: Set-Cookie XSRF-TOKEN = ${got}, want the plain token'
		c.with_header('X-XSRF-TOKEN', token).post('/profile', {}).assert_ok().assert_see('saved')
		c.with_header('X-XSRF-TOKEN', 'wrong').post('/profile', {}).assert_status(419)
	}
}

fn test_requests_the_browser_calls_same_origin_pass() {
	for site, cases in {
		'same-origin': [[0, 200]]
		'same-site':   [[0, 419], [1, 200]]
		'cross-site':  [[1, 419]]
		'none':        [[0, 419]]
	} {
		for case in cases {
			protect := middleware.ValidateCSRFToken{
				allow_same_site: case[0] == 1
			}
			status := serve_csrf(protect).with_header('Sec-Fetch-Site', site).post('/profile', {}).status()
			assert status == case[1], 'Sec-Fetch-Site: ${site} with ${protect} was a ${status}'
		}
	}
}

fn test_origin_only_ignores_tokens() {
	c := serve_csrf(middleware.ValidateCSRFToken{
		origin_only: true
	})
	res := c.get('/profile').assert_cookie_missing('XSRF-TOKEN')
	c.with_header('X-CSRF-TOKEN', session_token(res)).post('/profile', {}).assert_status(403).assert_see('Origin mismatch.')
	c.with_header('Sec-Fetch-Site', 'same-origin').post('/profile', {}).assert_ok()
}

fn test_excepted_paths_skip_the_check() {
	c := serve_csrf(middleware.ValidateCSRFToken{
		except: ['webhooks/*']
	})
	c.post('/webhooks/stripe', {}).assert_ok()
	c.post('/profile', {}).assert_status(419)
}

fn test_protect_needs_a_session() {
	c := new(csrf_options([web.Middleware(middleware.ValidateCSRFToken{})], csrf_test_key))
	c.get_json('/profile').assert_status(500).assert_see('Server Error')
}
