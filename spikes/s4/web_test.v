module main

import net.http
import time
import lv.web
import lv.routing
import lv.kernel
import lv.server
import fasthttp
import net

struct RequireToken {
	token string
}

fn (m RequireToken) handle(mut r web.Request, next web.Next) web.Response {
	if r.header.get_custom('X-Token') or { '' } != m.token {
		return web.abort(403)
	}
	r.values['user'] = 'taylor'
	return next(mut r)
}

fn show_post(mut r web.Request) web.Response {
	id := r.param_int('post') or { return web.fail(err) }
	return web.json_response({
		'id': id
	})
}

fn whoami(mut r web.Request) web.Response {
	return web.text(r.values['user'] or { 'guest' })
}

fn boom(mut r web.Request) web.Response {
	items := [1, 2]
	return web.text(items[r.path.len].str())
}

fn build() (&routing.Router, kernel.Kernel) {
	mut rt := &routing.Router{}
	rt.get('/posts/:post', show_post).named('posts.show')
	rt.group([web.Middleware(RequireToken{'secret'})], fn (mut rt routing.Router) {
		rt.get('/me', whoami)
	})
	rt.get('/boom', boom)
	trailer := web.MiddlewareFunc{
		f: fn (mut r web.Request, next web.Next) web.Response {
			return next(mut r).with_header('X-Robots-Tag', 'noindex')
		}
	}
	k := kernel.Kernel{
		router: rt
		global: [web.Middleware(trailer)]
		health: '/up'
	}
	return rt, k
}

fn req(method string, path string) web.Request {
	return web.Request{
		method: method
		path:   path
	}
}

fn test_routing_params_404_405_and_urls() ! {
	rt, mut k := build()
	mut r := req('GET', '/posts/7')
	res := k.run(mut r)
	assert res.status == 200
	assert res.body == '{"id":7}'
	assert res.header.get_custom('X-Robots-Tag')? == 'noindex'

	mut bad := req('GET', '/posts/hello')
	assert k.run(mut bad).status == 404

	mut wrong := req('POST', '/posts/7')
	w := k.run(mut wrong)
	assert w.status == 405
	assert w.header.get_custom('Allow')? == 'GET'

	mut none_ := req('GET', '/nope')
	assert k.run(mut none_).status == 404

	assert rt.url('posts.show', {
		'post': '7'
	})! == '/posts/7'
	assert rt.check() == []
}

fn test_group_middleware_and_values() {
	_, mut k := build()
	mut anon := req('GET', '/me')
	assert k.run(mut anon).status == 403
	mut authed := req('GET', '/me')
	authed.header.add_custom('X-Token', 'secret')!
	res := k.run(mut authed)
	assert res.status == 200 && res.body == 'taylor'
}

fn test_panic_becomes_500_and_kernel_survives() {
	_, mut k := build()
	mut r := req('GET', '/boom')
	assert k.run(mut r).status == 500
	mut again := req('GET', '/posts/1')
	assert k.run(mut again).status == 200
}

fn test_duplicate_routes_are_reported() {
	mut rt := &routing.Router{}
	rt.get('/a/:x', whoami).named('a')
	rt.get('/a/:y', whoami).named('a')
	assert rt.check() == ['two routes answer GET /a/:y', 'route name "a" is used twice']
}

fn test_real_server_handles_concurrent_requests_and_idle_connections() ! {
	_, k := build()
	kp := &k
	mut s := server.new(kp, '127.0.0.1', 18431)!
	t := spawn fn (mut s fasthttp.Server) {
		s.run() or { eprintln(err) }
	}(mut s)
	h := s.handle()
	h.wait_till_running()!
	defer {
		h.shutdown(timeout: 2 * time.second) or {}
		t.wait()
	}
	assert http.get('http://127.0.0.1:18431/up')!.body == 'ok'

	// Idle connections must not starve the server (they did on net.http).
	mut idle := []&net.TcpConn{}
	for _ in 0 .. 8 {
		idle << net.dial_tcp('127.0.0.1:18431')!
	}
	defer {
		for mut c in idle {
			c.close() or {}
		}
	}
	sw := time.now()
	assert http.get('http://127.0.0.1:18431/posts/1')!.status_code == 200
	assert time.since(sw) < time.second

	// 32 requests at once from separate threads, a quarter of them panicking.
	mut threads := []thread int{}
	for i in 0 .. 32 {
		path := if i % 4 == 0 { '/boom' } else { '/posts/${i}' }
		threads << spawn fn (path string) int {
			res := http.get('http://127.0.0.1:18431${path}') or { return -1 }
			return res.status_code
		}(path)
	}
	codes := threads.wait()
	assert codes.filter(it == 200).len == 24
	assert codes.filter(it == 500).len == 8
	assert http.get('http://127.0.0.1:18431/posts/5')!.status_code == 200
}
