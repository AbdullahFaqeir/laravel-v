module kernel

import net.http
import lv.web
import lv.routing

// Kernel is the http.Handler: it builds a web.Request, runs global
// middleware and the router, and turns any panic into a 500.
pub struct Kernel {
pub mut:
	router &routing.Router
	global []web.Middleware
	health string
}

pub fn (mut k Kernel) handle(req http.Request) http.Response {
	path := req.url.all_before('?')
	mut r := web.Request{
		method: req.method.str()
		path:   if path.len > 1 { path.trim_right('/') } else { path }
		header: req.header
		body:   req.data
	}
	res := k.run(mut r)
	mut out := http.new_response(
		status: http.status_from_int(res.status)
		body:   res.body
		header: res.header
	)
	return out
}

pub fn (mut k Kernel) run(mut r web.Request) web.Response {
	if k.health != '' && r.path == k.health {
		return web.text('ok')
	}
	router := k.router
	return safe(web.pipeline(k.global, fn [router] (mut r web.Request) web.Response {
		return router.dispatch(mut r)
	}), mut r)
}

// safe calls h and recovers a panic into a 500, so one bad request never
// takes the server down. recover() only works directly in a defer block,
// and a function that recovers returns its result type's zero value, so the
// result is written through `out`.
fn safe(h web.Handler, mut r web.Request) web.Response {
	mut out := web.Response{
		status: 500
		body:   'Server Error'
	}
	call(h, mut r, mut out)
	return out
}

fn call(h web.Handler, mut r web.Request, mut out web.Response) {
	defer {
		if msg := recover() {
			eprintln('[500] ${r.method} ${r.path}: ${msg}')
		}
	}
	out = h(mut r)
}
