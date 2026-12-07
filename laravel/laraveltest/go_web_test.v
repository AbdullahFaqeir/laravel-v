// Tests ported from the Go port's web_test.go that the other files here
// check only in part: trailing slashes, cookies, path patterns, exact JSON
// integers, numbers that aren't finite, and the cap on nested keys.
module laraveltest

import os
import laravel
import laravel.config
import laravel.routing
import laravel.web

fn echo_routes(mut route routing.Router, _ &config.Config) {
	route.get('/', fn (mut r web.Request) web.Response {
		return web.text(r.path)
	})
	route.get('/users', fn (mut r web.Request) web.Response {
		return web.text(r.path)
	})
	route.get('/users/{id}', fn (mut r web.Request) web.Response {
		return web.text(r.raw_path)
	})
	route.get('/cookies', fn (mut r web.Request) web.Response {
		theme := r.cookie('theme') or { return web.abort(400) }
		missing := if _ := r.cookie('nope') { 'found' } else { 'missing' }
		return web.text('${theme.value} ${r.cookies().len} ${missing}')
	})
	route.post('/numbers', fn (mut r web.Request) web.Response {
		got := r.bind[Numbers]() or { return web.fail(err) }
		return web.json(got)
	})
	route.post('/finite', fn (mut r web.Request) web.Response {
		got := r.bind[Prices]() or { return web.fail(err) }
		return web.json(got)
	})
	route.post('/nested', fn (mut r web.Request) web.Response {
		fields := r.fields()
		return web.text(nested_keys(fields))
	})
}

fn nested_keys[T](fields map[string]T) string {
	mut names := fields.keys()
	names.sort()
	return names.join(',')
}

struct Numbers {
	id    i64
	ids   []i64
	price f64
	big   f64
}

struct Prices {
	price f64
	rate  f64
	tax   f32
}

fn echo_app(root string) laravel.Options {
	return laravel.Options{
		root:   root
		routes: laravel.Routes{
			web: echo_routes
			api: echo_routes
		}
		env:    {
			'APP_ENV': 'testing'
		}
	}
}

fn test_trailing_slashes_are_trimmed_except_on_public_directories() {
	root := os.join_path(os.temp_dir(), 'lv_slash_${os.getpid()}')
	os.mkdir_all(os.join_path(root, 'public', 'docs'))!
	defer {
		os.rmdir_all(root) or {}
	}
	c := new(echo_app(root))
	for path, want in {
		'/users/':      '/users'
		'/users//':     '/users'
		'/':            '/'
		'/users/a%2F/': '/users/a%2F'
	} {
		got := c.get(path).body()
		assert got == want, '${path} was routed as ${got}, want ${want}'
	}
	// A directory of public/ keeps its slash, and answers 404 without an
	// index.html rather than being routed as /docs.
	res := c.get('/docs/')
	assert res.body() != '/docs'
}

fn test_cookies_arrive_unescaped() {
	c := new(echo_app('/nonexistent-laravel-root'))
	c.request('GET', '/api/cookies', headers: {
		'Cookie': 'theme=dark%3B%20mode; locale=fr'
	}).assert_ok().assert_see('dark; mode 2 missing')
}

fn test_path_patterns() {
	r := web.new_request('GET', '/admin/users/7/edit')
	for pattern, want in {
		'admin/users/7/edit':       true
		'/admin/*/':                true
		'admin/*/edit':             true
		'*/7/*':                    true
		'admin*users*edit':         true
		'*':                        true
		'admin/*/show':             false
		'public/*':                 false
		'admin/users':              false
		'*edit/edit':               false
		'admin/users*users/7/edit': false
		'*/7/*/7/*':                false
	} {
		assert r.path_is(pattern) == want, 'path_is(${pattern})'
	}
}

fn test_json_integers_past_2_to_53_stay_exact() {
	c := new(echo_app('/nonexistent-laravel-root'))
	res := c.request('POST', '/api/numbers',
		headers: {
			'Content-Type': 'application/json'
		}
		body:    '{"id": 9007199254740993, "ids": [-9007199254740993, 9007199254740992], "price": 9.5, "big": 1e30}'
	).assert_ok()
	assert res.json[Numbers]() == Numbers{
		id:    9007199254740993
		ids:   [i64(-9007199254740993), 9007199254740992]
		price: 9.5
		big:   1e30
	}
}

fn test_bind_rejects_numbers_that_arent_finite() {
	c := new(echo_app('/nonexistent-laravel-root'))
	c.post_json('/api/finite', {
		'price': 'NaN'
		'rate':  '-Infinity'
		'tax':   '1e300'
	}).assert_status(422).assert_see('"errors":{"price":["The price field must be a number."],"rate":["The rate field must be a number."],"tax":["The tax field must be a number."]}')
}

fn test_deeply_nested_bracket_keys_are_dropped() {
	c := new(echo_app('/nonexistent-laravel-root'))
	allowed := 'ok' + '[a]'.repeat(64)
	deep := 'deep' + '[a]'.repeat(65)
	empty_deep := 'empty' + '[]'.repeat(65)
	c.post('/api/nested', {
		allowed:    '1'
		deep:       '1'
		empty_deep: '1'
		'name':     'Taylor'
	}).assert_ok().assert_see('name,ok')
	// web_test.v and validate_test.v check the query string and multipart
	// uploads, which share the cap.
}
