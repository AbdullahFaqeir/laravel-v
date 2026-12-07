// The Go port's middleware/cookies_test.go.
module laraveltest

import os
import laravel
import laravel.config
import laravel.cookie
import laravel.middleware
import laravel.routing
import laravel.web

const cookie_key = 'base64:AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE='

fn theme_options(except []string, env map[string]string) laravel.Options {
	mut all := {
		'APP_KEY': cookie_key
	}
	for k, v in env {
		all[k] = v
	}
	return laravel.Options{
		root:   os.temp_dir()
		env:    all
		routes: laravel.Routes{
			api: fn [except] (mut route routing.Router, _ &config.Config) {
				mut g := route.middleware(web.Middleware(middleware.EncryptCookies{
					except: except
				}))
				g.post('/theme', fn (mut r web.Request) web.Response {
					return web.no_content().with_cookie(cookie.forever('theme', 'dark; mode')).with_cookie(cookie.session('locale',
						'fr'))
				})
				g.get('/theme', fn (mut r web.Request) web.Response {
					c := r.cookie('theme') or { return web.text('none') }
					return web.text(c.value)
				})
				g.post('/preferences', fn (mut r web.Request) web.Response {
					return web.no_content().with_cookie(cookie.session('preferences', 'x'.repeat(3000)))
				})
			}
		}
	}
}

// sent returns a cookie's value as the response's header carries it.
fn sent(res TestResponse, name string) string {
	for header in res.res.header.custom_values('Set-Cookie') {
		if header.starts_with(name + '=') {
			return header[name.len + 1..].all_before(';')
		}
	}
	return ''
}

fn test_cookies_are_encrypted_on_the_way_out_and_decrypted_on_the_way_in() {
	c := new(theme_options(['locale'], {}))
	res := c.request('POST', '/api/theme').assert_cookie('theme', 'dark; mode').assert_cookie('locale',
		'fr')
	theme := sent(res, 'theme')
	assert !theme.contains('dark') && theme.len >= 100, 'the theme cookie was sent as ${theme}, want it encrypted'
	assert sent(res, 'locale') == 'fr'
	c.get('/api/theme').assert_see('dark; mode')
}

fn test_cookies_that_do_not_decrypt_are_dropped() {
	c := new(theme_options([], {}))
	res := c.request('POST', '/api/theme')
	for name, value in {
		'plain text':             'light'
		'another cookie\'s value': sent(res, 'locale')
		'a changed value':        'x' + sent(res, 'theme')
	} {
		got := c.new_browser().get('/api/theme', headers: {
			'Cookie': 'theme=${value}'
		}).body()
		assert got == 'none', '${name} was read as ${got}, want it dropped'
	}
}

fn test_a_test_clients_plain_cookies_are_read_as_sent() {
	c := new(theme_options([], {}))
	c.with_cookie('theme', 'light; mode').get('/api/theme').assert_see('light; mode')
}

fn test_encrypting_cookies_needs_an_application_key() {
	// A test makes a key when the application sets none, so the key is
	// taken away after the environment is read.
	c := new(laravel.Options{
		...theme_options([], {})
		configure: fn (mut cfg config.Config, mut _ config.Env) {
			cfg.app.key = ''
		}
	})
	c.get('/api/theme').assert_status(500)
}

fn test_an_encrypted_cookie_too_large_for_browsers_fails() {
	debug := new(theme_options([], {
		'APP_DEBUG': 'true'
	}))
	debug.request('POST', '/api/preferences').assert_status(500).assert_see('the preferences cookie is')
	production := new(theme_options([], {
		'APP_ENV':   'production'
		'APP_DEBUG': 'false'
	}))
	// A browser sends the Host, which TrustHosts checks outside testing.
	production.with_header('Host', 'localhost').request('POST', '/api/preferences').assert_status(204)
}

fn test_response_cookies_take_the_session_cookies_attributes() {
	c := new(theme_options(['locale'], {
		'SESSION_PATH':          '/app'
		'SESSION_DOMAIN':        '.orders.test'
		'SESSION_SECURE_COOKIE': 'true'
		'SESSION_SAME_SITE':     'strict'
	}))
	res := c.request('POST', '/api/theme')
	lines := res.res.header.custom_values('Set-Cookie').filter(it.starts_with('locale='))
	assert lines == ['locale=fr; Path=/app; Domain=orders.test; HttpOnly; Secure; SameSite=Strict']
}
