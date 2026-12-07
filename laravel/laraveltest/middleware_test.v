// The global middleware Laravel runs by default, as the Go port's
// middleware tests check them: security headers, trusted hosts, CORS,
// cache headers, and maintenance mode with the down and up commands.
module laraveltest

import os
import time
import laravel
import laravel.config
import laravel.maintenance
import laravel.middleware
import laravel.regexp
import laravel.routing
import laravel.web

fn text_route(s string) fn (mut r web.Request) web.Response {
	return fn [s] (mut _ web.Request) web.Response {
		return web.text(s)
	}
}

// mw_client is an application whose global middleware is only global,
// with the routes of routes and the environment env.
fn mw_client(env map[string]string, routes fn (mut route routing.Router, cfg &config.Config), global []web.Middleware) &Client {
	mut all := {
		'APP_ENV': 'testing'
	}
	for k, v in env {
		all[k] = v
	}
	return new(laravel.Options{
		root:       '/nonexistent-laravel-root'
		env:        all
		routes:     laravel.Routes{
			web: routes
		}
		middleware: fn [global] (mut m laravel.Middleware, _ &config.Config) {
			m.global = global.clone()
			m.web = []
		}
	})
}

fn test_security_headers_reach_every_response_and_keep_the_responses_own() {
	client := mw_client({}, fn (mut route routing.Router, _ &config.Config) {
		route.get('/', text_route('home'))
		route.get('/widget', fn (mut _ web.Request) web.Response {
			return web.text('widget').with_header('X-Frame-Options', 'ALLOWALL')
		})
		route.get('/missing', fn (mut _ web.Request) web.Response {
			return web.abort(404)
		})
	}, [web.Middleware(middleware.SecurityHeaders{})])

	for path in ['/', '/missing', '/nowhere'] {
		client.get(path).assert_header('X-Frame-Options', 'SAMEORIGIN').assert_header('X-Content-Type-Options',
			'nosniff')
	}
	client.get('/widget').assert_header('X-Frame-Options', 'ALLOWALL').assert_header('X-Content-Type-Options',
		'nosniff')
}

struct HostCase {
	trust  middleware.TrustHosts
	host   string
	status int
}

fn home_routes(mut route routing.Router, _ &config.Config) {
	route.get('/', text_route('home'))
}

fn test_only_trusted_hosts_are_answered() {
	shop := middleware.TrustHosts{
		hosts: ['shop.test', '*.Shop.test']
	}
	for c in [
		HostCase{middleware.TrustHosts{}, 'example.com', 200},
		HostCase{middleware.TrustHosts{}, 'EXAMPLE.com:8080', 200},
		HostCase{middleware.TrustHosts{}, 'app.example.com', 200},
		HostCase{middleware.TrustHosts{}, 'evil.test', 400},
		HostCase{middleware.TrustHosts{}, 'evilexample.com', 400},
		HostCase{shop, 'shop.test', 200},
		HostCase{shop, 'eu.shop.test', 200},
		HostCase{shop, 'example.com', 400},
		HostCase{middleware.TrustHosts{
			hosts: ['*.shop.test']
		}, 'shop.test', 400},
		HostCase{middleware.TrustHosts{
			hosts: ['*']
		}, 'evil.test', 200},
	] {
		client := mw_client({
			'APP_ENV': 'production'
			'APP_URL': 'https://example.com'
			'APP_KEY': 'base64:' + 'A'.repeat(43) + '='
		}, home_routes, [web.Middleware(c.trust)])
		res := client.get('http://${c.host}/')
		assert res.status() == c.status, '${c.trust.hosts} answered ${c.host} with ${res.status()}, want ${c.status}'
	}
}

fn test_an_untrusted_host_is_named() {
	client := mw_client({
		'APP_ENV': 'production'
		'APP_URL': 'https://example.com'
		'APP_KEY': 'base64:' + 'A'.repeat(43) + '='
	}, home_routes, [web.Middleware(middleware.TrustHosts{})])

	client.with_header('Accept', 'application/json').get('http://evil.test/').assert_status(400).assert_see("The host `evil.test` isn't trusted.")
}

fn test_hosts_are_not_checked_in_local_and_testing() {
	for env in ['local', 'testing'] {
		client := mw_client({
			'APP_ENV': env
			'APP_URL': 'https://example.com'
		}, home_routes, [web.Middleware(middleware.TrustHosts{})])
		client.get('http://evil.test/').assert_ok()
	}
}

fn api_routes(mut route routing.Router, _ &config.Config) {
	route.get('/api/users', text_route('users'))
	route.delete('/api/users/{user}', fn (mut _ web.Request) web.Response {
		return web.no_content()
	})
	route.get('/dashboard', text_route('dashboard'))
}

// preflight sends the request a browser makes before method reaches path
// from origin, with the request headers headers.
fn preflight(client &Client, origin string, method string, path string, headers string) TestResponse {
	mut sent := {
		'Origin':                        origin
		'Access-Control-Request-Method': method
	}
	if headers != '' {
		sent['Access-Control-Request-Headers'] = headers
	}
	return client.request('OPTIONS', path, headers: sent)
}

fn cors_client(cors middleware.HandleCORS) &Client {
	return mw_client({}, api_routes, [web.Middleware(cors)])
}

fn test_every_origin_may_call_the_api_by_default() {
	client := cors_client(middleware.HandleCORS{})
	spa := client.with_header('Origin', 'https://spa.test')

	spa.get('/api/users').assert_ok().assert_see('users').assert_header('Access-Control-Allow-Origin',
		'*')
	spa.get('/dashboard').assert_ok().assert_header_missing('Access-Control-Allow-Origin')
	client.get('/api/users').assert_ok().assert_header_missing('Access-Control-Allow-Origin')
}

fn test_a_preflight_is_answered_without_a_route() {
	client := cors_client(middleware.HandleCORS{
		max_age: time.hour
	})

	preflight(client, 'https://spa.test', 'DELETE', '/api/users/7', 'x-xsrf-token, content-type').assert_no_content().assert_header('Access-Control-Allow-Origin',
		'*').assert_header('Access-Control-Allow-Methods', 'DELETE').assert_header('Access-Control-Allow-Headers',
		'x-xsrf-token, content-type').assert_header('Access-Control-Max-Age', '3600')
	preflight(client, 'https://spa.test', 'GET', '/dashboard', '').assert_header_missing('Access-Control-Allow-Origin')
}

fn test_only_the_allowed_origins_methods_and_headers_pass() {
	client := cors_client(middleware.HandleCORS{
		allowed_origins: ['https://spa.test', 'https://*.example.com']
		allowed_methods: ['GET']
		allowed_headers: ['Content-Type']
		exposed_headers: ['X-Total']
	})

	client.with_header('Origin', 'https://spa.test').get('/api/users').assert_header('Access-Control-Allow-Origin',
		'https://spa.test').assert_header('Access-Control-Expose-Headers', 'X-Total')
	client.with_header('Origin', 'https://eu.example.com').get('/api/users').assert_header('Access-Control-Allow-Origin',
		'https://eu.example.com')
	client.with_header('Origin', 'https://evil.test').get('/api/users').assert_header_missing('Access-Control-Allow-Origin')

	preflight(client, 'https://spa.test', 'GET', '/api/users', 'content-type').assert_header('Access-Control-Allow-Origin',
		'https://spa.test')
	preflight(client, 'https://spa.test', 'DELETE', '/api/users/7', '').assert_header_missing('Access-Control-Allow-Origin')
	preflight(client, 'https://spa.test', 'GET', '/api/users', 'x-secret').assert_header_missing('Access-Control-Allow-Origin')
}

fn test_origins_may_match_a_pattern() {
	client := cors_client(middleware.HandleCORS{
		allowed_origins:         ['https://app.example.com']
		allowed_origin_patterns: [
			regexp.must_compile(r'^https://pr-\d+\.preview\.example\.com$'),
		]
		allow_credentials:       true
	})

	for origin in ['https://app.example.com', 'https://pr-42.preview.example.com'] {
		client.with_header('Origin', origin).get('/api/users').assert_header('Access-Control-Allow-Origin',
			origin).assert_header('Access-Control-Allow-Credentials', 'true')
		preflight(client, origin, 'DELETE', '/api/users/7', '').assert_header('Access-Control-Allow-Origin',
			origin)
	}
	for origin in ['https://pr-x.preview.example.com', 'https://pr-42.preview.example.com.evil.test',
		'https://evil.test'] {
		client.with_header('Origin', origin).get('/api/users').assert_header_missing('Access-Control-Allow-Origin')
	}
}

fn test_credentials_name_the_origin() {
	client := cors_client(middleware.HandleCORS{
		allow_credentials: true
	})

	client.with_header('Origin', 'https://spa.test').get('/api/users').assert_header('Access-Control-Allow-Origin',
		'https://spa.test').assert_header('Access-Control-Allow-Credentials', 'true')
}

fn test_other_paths_can_be_opened() {
	client := cors_client(middleware.HandleCORS{
		paths: ['dashboard']
	})
	spa := client.with_header('Origin', 'https://spa.test')

	spa.get('/dashboard').assert_header('Access-Control-Allow-Origin', '*')
	spa.get('/api/users').assert_header_missing('Access-Control-Allow-Origin')
}

fn test_a_route_error_still_carries_the_headers() {
	client := cors_client(middleware.HandleCORS{})

	client.with_header('Origin', 'https://spa.test').get('/api/missing').assert_not_found().assert_header('Access-Control-Allow-Origin',
		'*')
}

fn test_the_handlers_headers_are_kept_with_the_cors_headers() {
	client := mw_client({}, fn (mut route routing.Router, _ &config.Config) {
		route.get('/api/users', fn (mut _ web.Request) web.Response {
			return web.text('users').with_header('Vary', 'Accept').with_header('Access-Control-Allow-Origin',
				'https://own.test')
		})
	}, [web.Middleware(middleware.HandleCORS{})])

	res := client.with_header('Origin', 'https://spa.test').get('/api/users').assert_ok().assert_see('users')
	assert res.res.header.custom_values('Vary') == ['Origin', 'Accept']
	res.assert_header('Access-Control-Allow-Origin', 'https://own.test')
}

struct CacheCase {
	cache middleware.CacheHeaders
	want  string
}

fn test_cache_control_is_built_from_the_settings() {
	for c in [
		CacheCase{middleware.CacheHeaders{
			public:  true
			max_age: time.hour
		}, 'public, max-age=3600'},
		CacheCase{middleware.CacheHeaders{
			public:          true
			private:         true
			must_revalidate: true
		}, 'private, must-revalidate'},
		CacheCase{middleware.CacheHeaders{
			no_cache: true
			no_store: true
		}, 'no-cache, no-store'},
		CacheCase{middleware.CacheHeaders{
			public:         true
			max_age:        time.minute
			shared_max_age: 10 * time.minute
			immutable:      true
		}, 'public, max-age=60, s-maxage=600, immutable'},
	] {
		cache := c.cache
		client := mw_client({}, fn [cache] (mut route routing.Router, _ &config.Config) {
			route.get('/pricing', text_route('plans')).middleware(cache)
		}, [])
		client.get('/pricing').assert_ok().assert_header('Cache-Control', c.want)
	}
}

fn test_only_successful_reads_are_cached() {
	client := mw_client({}, fn (mut route routing.Router, _ &config.Config) {
		route.middleware(middleware.CacheHeaders{ public: true, max_age: time.hour, etag: true }).group(fn (mut route routing.Router) {
			route.get('/pricing', text_route('plans'))
			route.post('/pricing', text_route('saved'))
			route.get('/missing', fn (mut _ web.Request) web.Response {
				return web.abort(404)
			})
			route.get('/moved', fn (mut _ web.Request) web.Response {
				return web.redirect('/pricing')
			})
			route.get('/private', fn (mut _ web.Request) web.Response {
				return web.text('account').with_header('Cache-Control', 'private')
			})
		})
	}, []).without_redirects()

	client.head('/pricing').assert_header('Cache-Control', 'public, max-age=3600')
	client.post('/pricing', {}).assert_ok().assert_header_missing('Cache-Control').assert_header_missing('ETag')
	client.get('/missing').assert_not_found().assert_header_missing('Cache-Control')
	client.get('/moved').assert_redirect('/pricing').assert_header_missing('Cache-Control').assert_header_missing('ETag')
	client.get('/private').assert_header('Cache-Control', 'private')
}

@[heap]
struct Plans {
mut:
	body string = 'plans'
}

fn test_an_etag_answers_a_repeated_read_with_a_304() {
	mut plans := &Plans{}
	client := mw_client({}, fn [mut plans] (mut route routing.Router, _ &config.Config) {
		route.get('/pricing', fn [mut plans] (mut _ web.Request) web.Response {
			return web.text(plans.body)
		}).middleware(middleware.CacheHeaders{ etag: true })
		route.get('/large', text_route('a'.repeat(1 << 20 + 1))).middleware(middleware.CacheHeaders{
			etag: true
		})
		route.get('/plain', text_route('plans')).middleware(middleware.CacheHeaders{ public: true })
		route.get('/versioned', fn (mut _ web.Request) web.Response {
			return web.text('plans').with_header('ETag', 'W/"v7"')
		}).middleware(middleware.CacheHeaders{ etag: true })
	}, [])

	etag := client.get('/pricing').assert_ok().assert_see('plans').header('ETag')
	assert etag.len == 34 && etag[0] == `"` && etag[33] == `"`, 'the ETag is ${etag}'

	for sent in [etag, 'W/' + etag, '"other", ' + etag, '*'] {
		res := client.with_header('If-None-Match', sent).get('/pricing')
		res.assert_status(304).assert_header('ETag', etag).assert_header_missing('Content-Type')
		assert res.body() == '', 'If-None-Match: ${sent} got a body with its 304'
	}
	client.with_header('If-None-Match', '"other"').get('/pricing').assert_ok().assert_see('plans')

	plans.body = 'new plans'
	changed := client.with_header('If-None-Match', etag).get('/pricing').assert_ok().assert_see('new plans')
	assert changed.header('ETag') != etag, 'a changed body kept its ETag'

	client.get('/large').assert_ok().assert_header_missing('ETag')
	client.get('/plain').assert_ok().assert_header_missing('ETag')

	for sent in ['W/"v7"', '"v7"'] {
		client.with_header('If-None-Match', sent).get('/versioned').assert_status(304).assert_header('ETag',
			'W/"v7"')
	}
	client.with_header('If-None-Match', '"v6"').get('/versioned').assert_ok().assert_see('plans')
}

fn users_routes(mut route routing.Router, _ &config.Config) {
	route.get('/users/{user}', text_route('a user'))
	route.get('/status', text_route('status'))
}

// down_client is an application in a directory of its own, with
// Laravel's middleware and the health route /up.
fn down_client(dir string, views map[string]string) &Client {
	return new(laravel.Options{
		root:   dir
		env:    {
			'APP_ENV': 'testing'
			'APP_URL': 'http://localhost'
		}
		views:  views
		routes: laravel.Routes{
			web:    users_routes
			health: '/up'
		}
	})
}

fn temp_root(name string) string {
	dir := os.join_path(os.temp_dir(), 'laraveltest_${name}_${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir) or { panic(err) }
	return dir
}

fn test_down_answers_every_request_with_a_503_until_up() {
	dir := temp_root('down')
	defer {
		os.rmdir_all(dir) or {}
	}
	client := down_client(dir, {})

	client.get('/users/1').assert_ok()
	assert !laravel.is_down_for_maintenance(client.context())

	client.command('down --retry=60 --refresh=15 --secret=let-me-in').assert_successful().assert_error_output_contains('http://localhost/let-me-in')
	assert laravel.is_down_for_maintenance(client.context())

	client.get('/users/1').assert_status(503).assert_header('Retry-After', '60').assert_header('Refresh',
		'15')
	client.get('/up').assert_ok()

	visitor := client.new_browser()
	visitor.get('/let-me-in').assert_redirect('/').assert_cookie_present(maintenance.cookie_name)
	visitor.get('/users/1').assert_ok()
	client.new_browser().with_cookie(maintenance.cookie_name, 'forged').get('/users/1').assert_status(503)

	client.command('down').assert_successful().assert_error_output_contains('already down')

	client.command('up').assert_successful()
	client.get('/users/1').assert_ok()
	client.command('up').assert_successful().assert_error_output_contains('already up')
}

fn test_down_redirects_and_renders_a_view() {
	dir := temp_root('render')
	defer {
		os.rmdir_all(dir) or {}
	}
	client := down_client(dir, {
		'maintenance.html': '<h1>Back in {{ retry_after }} seconds</h1>'
	})

	client.command('down --render=maintenance --retry=30 --status=500').assert_successful()
	client.get('/anything').assert_status(500).assert_see('Back in 30 seconds')

	client.command('up').assert_successful()
	client.command('down --redirect=/status').assert_successful()
	client.get('/anything').assert_redirect('/status')
	client.get('/status').assert_status(503)

	client.command('up').assert_successful()
	client.command('down --render=missing').assert_failed().assert_error_output_contains("view `missing` isn't defined")
}

fn test_a_down_file_from_laravel_classic_puts_the_application_down() {
	dir := temp_root('classic')
	defer {
		os.rmdir_all(dir) or {}
	}
	client := new(laravel.Options{
		root:   dir
		env:    {
			'APP_ENV': 'testing'
		}
		routes: laravel.Routes{
			web: users_routes
			api: fn (mut route routing.Router, _ &config.Config) {
				route.get('/orders', text_route('orders'))
			}
		}
	})
	path := os.join_path(dir, 'storage', 'framework', 'down')
	os.mkdir_all(os.dir(path)) or { panic(err) }
	os.write_file(path, '{"except":["users/*"],"redirect":null,"retry":null,"refresh":null,"secret":null,"status":503,"template":null}') or {
		panic(err)
	}

	client.get('/users/1').assert_ok()
	client.get('/api/orders').assert_status(503)
}
