// The Go port's routing tests of domains, resources, singletons, timeouts,
// handlers that read the body themselves, and the static directory.
module routing

import os
import time
import laravel.web

// say answers with text and the path values named.
fn say(text string, params ...string) web.Handler {
	return fn [text, params] (mut r web.Request) web.Response {
		mut said := text
		for name in params {
			said += ' ' + name + '=' + r.path_value(name)
		}
		return web.text(said)
	}
}

fn send_to(t &Table, method string, host string, target string) web.Response {
	mut r := web.new_request(method, target)
	if host != '' {
		r.header.add_custom('Host', host) or {}
	}
	return web.respond(fn [t] (mut r web.Request) web.Response {
		return t.dispatch(mut r)
	}, mut r)
}

fn test_domains_route_by_host() {
	mut route := new_router()
	route.domain('{account}.example.com').group(fn (mut route Router) {
		route.get('/', say('account', 'account'))
		route.get('/users/{user}', say('account user', 'account', 'user')).name('accounts.users.show')
	})
	mut admin := route.domain('admin.example.com')
	admin.get('/', say('admin'))
	route.get('/', say('home'))
	route.get('/about', say('about'))
	mut t := route.table()
	assert t.compile() == []

	assert send_to(t, 'GET', 'admin.example.com', '/').body == 'admin'
	assert send_to(t, 'GET', 'Acme.Example.com:8080', '/').body == 'account account=acme'
	assert send_to(t, 'GET', 'acme.example.com', '/users/7').body == 'account user account=acme user=7'
	assert send_to(t, 'GET', 'example.com', '/').body == 'home'
	assert send_to(t, 'GET', 'acme.example.com', '/about').body == 'about'
	assert send_to(t, 'GET', 'a.b.example.com', '/users/7').status == 404
	assert (t.lookup('accounts.users.show') or { '' }) == '/users/{user}'
	assert t.lookup_domain('accounts.users.show') == '{account}.example.com'
}

fn test_a_domain_and_its_routes_are_checked() {
	mut route := new_router()
	mut bad := route.domain('https://example.com')
	bad.get('/', say('x'))
	mut clash := route.domain('{user}.example.com')
	clash.get('/users/{user}', say('y'))
	// The same path on two domains is no conflict.
	mut one := route.domain('one.example.com')
	one.get('/same', say('one'))
	mut two := route.domain('two.example.com')
	two.get('/same', say('two'))
	mut t := route.table()
	problems := t.compile()
	assert problems.len == 2, '${problems}'
	assert problems[0].contains('the domain "https://example.com" must be host labels or {parameters}, without a scheme or a port')
	assert problems[1].contains('the parameter "user" is in both the domain and the path')
}

fn test_resources_register_the_conventional_routes() {
	mut router := new_router()
	router.resource('blog-posts', Resource{
		index:   say('index')
		create:  say('create')
		store:   say('store')
		show:    say('show', 'blog_post')
		edit:    say('edit', 'blog_post')
		update:  say('update', 'blog_post')
		destroy: say('destroy', 'blog_post')
	})
	router.resource('people', show: say('show', 'person'))
	router.resource('news', show: say('show', 'news'))
	router.resource('statuses', show: say('show', 'status'))
	router.resource('categories', show: say('show', 'slug'), parameter: 'slug')
	mut admin := router.prefix('/admin').name('admin.')
	admin.resource('people', index: say('admin people'))
	mut reports := admin.name('reports.')
	reports.get('/reports', say('reports')).name('index')
	router.singleton('/profile/', Singleton{
		create:  say('create profile')
		store:   say('store profile')
		show:    say('show profile')
		edit:    say('edit profile')
		update:  say('update profile')
		destroy: say('destroy profile')
	})
	mut users := router.prefix('/users/{user}').name('users.')
	users.singleton('avatar', show: say('avatar', 'user'))

	mut got := []string{}
	mut t := router.table()
	for route in t.routes {
		info := route.info()
		got << info.methods.join('|') + ' ' + info.uri + ' ' + info.name
	}
	assert got == [
		'GET|HEAD /blog-posts blog-posts.index',
		'GET|HEAD /blog-posts/create blog-posts.create',
		'POST /blog-posts blog-posts.store',
		'GET|HEAD /blog-posts/{blog_post} blog-posts.show',
		'GET|HEAD /blog-posts/{blog_post}/edit blog-posts.edit',
		'PUT|PATCH /blog-posts/{blog_post} blog-posts.update',
		'DELETE /blog-posts/{blog_post} blog-posts.destroy',
		'GET|HEAD /people/{person} people.show',
		'GET|HEAD /news/{news} news.show',
		'GET|HEAD /statuses/{status} statuses.show',
		'GET|HEAD /categories/{slug} categories.show',
		'GET|HEAD /admin/people admin.people.index',
		'GET|HEAD /admin/reports admin.reports.index',
		'GET|HEAD /profile/create profile.create',
		'POST /profile profile.store',
		'GET|HEAD /profile profile.show',
		'GET|HEAD /profile/edit profile.edit',
		'PUT|PATCH /profile profile.update',
		'DELETE /profile profile.destroy',
		'GET|HEAD /users/{user}/avatar users.avatar.show',
	]
	assert t.compile() == []
	assert send_to(t, 'GET', '', '/blog-posts/create').body == 'create'
	assert send_to(t, 'PATCH', '', '/blog-posts/7').body == 'update blog_post=7'
	assert send_to(t, 'DELETE', '', '/blog-posts/7').body == 'destroy blog_post=7'
	assert send_to(t, 'GET', '', '/admin/people').body == 'admin people'
	assert send_to(t, 'PUT', '', '/profile').body == 'update profile'
	assert send_to(t, 'GET', '', '/profile/edit').body == 'edit profile'
	assert send_to(t, 'GET', '', '/users/7/avatar').body == 'avatar user=7'
}

// wait answers after 50 ms, or at once when the request's context ends.
fn wait(mut r web.Request) web.Response {
	done := r.done()
	select {
		_ := <-done {
			return web.text('too late')
		}
		50 * time.millisecond {
			return web.text('done')
		}
	}
	return web.text('done')
}

fn test_a_route_that_takes_too_long_is_a_503() {
	mut router := new_router()
	mut quick := router.timeout(time.millisecond)
	quick.get('/quick', wait)
	quick.get('/patient', wait).timeout(time.minute)
	quick.get('/unbounded', wait).timeout(0)
	router.get('/default', wait)
	mut t := router.table()
	assert t.compile() == []

	res := send_to(t, 'GET', '', '/quick')
	assert res.status == 503
	failure := res.cause() or { panic('the 503 has no cause') }
	assert failure.msg() == 'Service Unavailable: routing: GET /quick took longer than 1ms to answer', failure.msg()
	assert send_to(t, 'GET', '', '/patient').body == 'done'
	assert send_to(t, 'GET', '', '/unbounded').body == 'done'
	assert send_to(t, 'GET', '', '/default').body == 'done'
}

struct SlowGate {
	stopped chan bool
}

fn (s SlowGate) handle(mut r web.Request, next web.Next) web.Response {
	done := r.done()
	_ := <-done
	s.stopped <- r.err() !is none
	return next(mut r)
}

fn test_a_timeout_covers_the_routes_middleware() {
	stopped := chan bool{cap: 1}
	mut router := new_router()
	mut slow := router.middleware(SlowGate{stopped}).timeout(time.millisecond)
	slow.get('/', say('home'))
	mut t := router.table()
	assert t.compile() == []
	assert send_to(t, 'GET', '', '/').status == 503
	assert <-stopped, "the request's context wasn't canceled at the deadline"
}

fn test_a_handler_for_one_method_reads_the_body_itself() {
	mut router := new_router()
	router.handle('POST /webhooks/stripe', fn (mut r web.Request) web.Response {
		return web.text('event ' + r.body)
	})
	mut outer := router.middleware(Marker{'outer'})
	outer.handle('/metrics', fn (mut r web.Request) web.Response {
		return web.text('metrics ' + r.body).with_status(202)
	})
	mut t := router.table()
	assert t.compile() == []
	mut r := web.new_request('POST', '/webhooks/stripe')
	r.header.add_custom('Content-Type', 'application/json') or {}
	r.body = '{"type":'
	res := web.respond(fn [t] (mut r web.Request) web.Response {
		return t.dispatch(mut r)
	}, mut r)
	assert res.status == 200 && res.body == 'event {"type":'
	assert send_to(t, 'GET', '', '/webhooks/stripe').status == 405
	metrics := send_to(t, 'POST', '', '/metrics')
	assert metrics.status == 202 && (metrics.header.get_custom('X-Marked') or { '' }) == 'outer'
	info := t.routes[0].info()
	assert info.uri == '/webhooks/stripe' && info.methods == ['POST']
}

fn test_static_files_are_served_after_routes_and_before_the_fallback() {
	public := os.join_path(os.temp_dir(), 'routing_static_${os.getpid()}')
	os.mkdir_all(os.join_path(public, 'build'))!
	defer {
		os.rmdir_all(public) or {}
	}
	os.write_file(os.join_path(public, 'robots.txt'), 'robots file')!
	os.write_file(os.join_path(public, 'build', 'app.css'), 'body{}')!
	mut router := new_router()
	router.static(public)
	router.get('/robots.txt', say('robots route'))
	router.fallback(say('fallback'))
	mut t := router.table()
	assert t.compile() == []
	assert send_to(t, 'GET', '', '/robots.txt').body == 'robots route'
	assert send_to(t, 'GET', '', '/build/app.css').status == 200
	assert send_to(t, 'GET', '', '/build').body == 'fallback'
	assert send_to(t, 'POST', '', '/build/app.css').body == 'fallback'
}

struct Marker {
	label string
}

fn (m Marker) handle(mut r web.Request, next web.Next) web.Response {
	return next(mut r).with_header('X-Marked', m.label)
}
