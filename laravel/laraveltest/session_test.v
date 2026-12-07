// The Go port's middleware/session_test.go.
module laraveltest

import os
import time
import laravel
import laravel.config
import laravel.middleware
import laravel.routing
import laravel.session
import laravel.web

const session_test_key = 'base64:AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE='

struct CartBody {
	items string
}

fn cart_options(stack []web.Middleware, env map[string]string) laravel.Options {
	// The stacks keep sessions in the cookie unless the test names a
	// driver.
	mut all := {
		'APP_KEY':        session_test_key
		'APP_ENV':        'testing'
		'SESSION_DRIVER': 'cookie'
	}
	for k, v in env {
		all[k] = v
	}
	return laravel.Options{
		root:   os.temp_dir()
		env:    all
		routes: laravel.Routes{
			api: fn [stack] (mut route routing.Router, _ &config.Config) {
				mut g := route.middleware(...stack)
				g.post('/cart', fn (mut r web.Request) web.Response {
					body := r.bind[CartBody]() or { return web.fail(err) }
					mut s := r.session()
					session.put(mut s, 'cart.items', body.items)
					return web.redirect('/cart').with('status', 'Saved.')
				})
				g.get('/cart', fn (mut r web.Request) web.Response {
					mut s := r.session()
					items := session.value[string](mut s, 'cart.items') or { '' }
					status := session.value[string](mut s, 'status') or { '' }
					if r.query_value('keep') != '' {
						s.reflash()
					}
					return web.text('items=${items} status=${status}')
				})
				g.post('/login', fn (mut r web.Request) web.Response {
					mut s := r.session()
					s.regenerate()
					return web.no_content()
				})
				g.get('/previous', fn (mut r web.Request) web.Response {
					mut s := r.session()
					return web.text(s.previous_url())
				})
				g.post('/register', fn (mut r web.Request) web.Response {
					return web.redirect('/register').with_input()
				})
				g.get('/register', fn (mut r web.Request) web.Response {
					mut s := r.session()
					mut parts := []string{}
					for key in ['email', 'password', 'password_confirmation', 'current_password'] {
						v := s.old_input(key) or {
							parts << '${key}=none'
							continue
						}
						parts << '${key}=${v.str()}'
					}
					return web.text(parts.join(' '))
				})
			}
		}
	}
}

fn test_sessions_last_across_requests_on_every_driver() {
	dir := os.join_path(os.temp_dir(), 'sessions_${os.getpid()}')
	defer {
		os.rmdir_all(dir) or {}
	}
	drivers := {
		'cookie': ?session.Store(none)
		'memory': ?session.Store(session.new_memory_store(time.hour))
		'file':   ?session.Store(session.new_file_store(dir, time.hour))
	}
	for name, store in drivers {
		c := new(cart_options([web.Middleware(middleware.EncryptCookies{}), middleware.StartSession{
			store: store
		}], {})).without_redirects()
		first := c.post('/api/cart', {
			'items': '3'
		}).assert_redirect('/cart')
		_ = first
		c.get('/api/cart?keep=1').assert_see('items=3 status=Saved.')
		c.get('/api/cart').assert_see('items=3 status=Saved.')
		c.get('/api/cart').assert_see('items=3 status=').assert_dont_see('Saved.')
		previous := c.get('/api/previous').body()
		assert previous.ends_with('/api/cart'), '${name}: the previous URL is ${previous}'
	}
}

fn test_the_session_cookie_follows_the_session_config() {
	c := new(cart_options([web.Middleware(middleware.EncryptCookies{}), middleware.StartSession{}], {
		'SESSION_COOKIE':    'shop_session'
		'SESSION_LIFETIME':  '30'
		'SESSION_DOMAIN':    'example.com'
		'SESSION_SAME_SITE': 'strict'
	}))
	sent := c.get('/api/cart').cookie('shop_session') or { panic('the response doesn\'t set shop_session') }
	assert sent.max_age == 1800 && sent.path == '/' && sent.domain == 'example.com' && sent.http_only
		&& sent.same_site == .strict && !sent.secure, 'the session cookie is ${sent}'
	on_close := new(cart_options([web.Middleware(middleware.EncryptCookies{}), middleware.StartSession{}], {
		'SESSION_EXPIRE_ON_CLOSE': 'true'
	}))
	assert (on_close.get('/api/cart').cookie('laravel_session') or { panic('none') }).max_age == 0
}

fn test_a_cookie_session_needs_encrypted_cookies() {
	debug := {
		'APP_DEBUG': 'true'
	}
	new(cart_options([web.Middleware(middleware.StartSession{})], debug)).get('/api/cart').assert_status(500).assert_see('requires the EncryptCookies middleware')
	new(cart_options([web.Middleware(middleware.EncryptCookies{
		except: ['laravel_session']
	}), middleware.StartSession{}], debug)).get('/api/cart').assert_status(500).assert_see('remove it from EncryptCookies.except')
	new(cart_options([web.Middleware(middleware.StartSession{
		store: session.Store(session.new_memory_store(time.hour))
	})], debug)).get('/api/cart').assert_ok()
}

fn test_a_start_session_without_a_store_needs_the_cookie_driver() {
	new(cart_options([web.Middleware(middleware.EncryptCookies{}), middleware.StartSession{}], {
		'APP_DEBUG':      'true'
		'SESSION_DRIVER': 'file'
	})).get('/api/cart').assert_status(500).assert_see('SESSION_DRIVER is')
}

fn test_regenerating_removes_the_old_session_from_the_store() {
	mut store := session.new_memory_store(time.hour)
	c := new(cart_options([web.Middleware(middleware.StartSession{
		store: session.Store(store)
	})], {}))
	before := (c.post('/api/cart', {
		'items': '3'
	}).cookie('laravel_session') or { panic('none') }).value
	after := (c.request('POST', '/api/login').cookie('laravel_session') or { panic('none') }).value
	assert before != after, 'the session kept its ID'
	assert store.read(c.app.context(), before)! == '', 'the old session is still stored'
	c.get('/api/cart').assert_see('items=3')
}

fn test_a_stored_session_can_be_encrypted() {
	mut store := session.new_memory_store(time.hour)
	c := new(cart_options([web.Middleware(middleware.StartSession{
		store: session.Store(store)
	})], {
		'SESSION_ENCRYPT': 'true'
	}))
	id := (c.post('/api/cart', {
		'items': 'secret'
	}).cookie('laravel_session') or { panic('none') }).value
	stored := store.read(c.app.context(), id)!
	assert stored != '' && !stored.contains('secret'), 'the stored session is ${stored}'
	c.get('/api/cart').assert_see('items=secret')
	// One that doesn't decrypt starts empty.
	store.write(c.app.context(), id, 'encrypted with a key the application no longer has',
		existing: true
	)!
	c.get('/api/cart').assert_ok().assert_see('items= ')
}

fn test_a_visitor_cannot_choose_their_session_id() {
	c := new(cart_options([web.Middleware(middleware.StartSession{
		store: session.Store(session.new_memory_store(time.hour))
	})], {}))
	id := (c.with_cookie('laravel_session', '../../etc/passwd').get('/api/cart').cookie('laravel_session') or {
		panic('none')
	}).value
	assert session.valid_id(id), 'the session\'s ID is ${id}'
}

fn test_the_previous_url_is_the_last_page_loaded() {
	c := new(cart_options([web.Middleware(middleware.EncryptCookies{}), middleware.StartSession{}], {}))
	c.get('/api/cart?page=2')
	c.get('/api/cart?page=3', headers: {
		'X-Requested-With': 'XMLHttpRequest'
	})
	c.request('POST', '/api/login')
	previous := c.get('/api/previous').body()
	assert previous.ends_with('/api/cart?page=2'), previous
}

fn test_a_session_too_large_for_a_cookie_fails() {
	large := {
		'items': 'x'.repeat(4000)
	}
	new(cart_options([web.Middleware(middleware.EncryptCookies{}), middleware.StartSession{}], {})).post('/api/cart',
		large).assert_status(500)
	new(cart_options([web.Middleware(middleware.EncryptCookies{}), middleware.StartSession{}], {
		'APP_ENV':   'production'
		'APP_DEBUG': 'false'
	})).with_header('Host', 'localhost').post('/api/cart', large).assert_redirect('/cart')
}

fn test_old_input_never_keeps_passwords() {
	c := new(cart_options([web.Middleware(middleware.EncryptCookies{}), middleware.StartSession{}], {})).without_redirects()
	c.post('/api/register', {
		'email':                 'taylor@example.com'
		'password':              'secret'
		'password_confirmation': 'secret'
		'current_password':      'older'
	}).assert_redirect('/register')
	c.get('/api/register').assert_see('email=taylor@example.com password=none password_confirmation=none current_password=none')
}
