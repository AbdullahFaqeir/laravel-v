module laravel

import crypto.rand
import os
import time
import laravel.config
import laravel.db
import laravel.web

pub const request_id_header = 'X-Request-Id'

// handle runs one request through the kernel: the health route, the
// global middleware, the router, and the route's middleware and handler.
// A failure or a panic at any layer becomes an error response, so one bad
// request never stops the server.
pub fn (a &Application) handle(mut r web.Request) web.Response {
	started := time.now()
	// The request remembers the connections it writes to, so its later
	// reads see those writes while read replicas catch up.
	r.ctx = db.track_writes(a.base)
	r.id = request_id(r.header_value(request_id_header))
	r.set_limits(web.Limits{
		...web.default_limits
		fields: a.app.config.server.max_input_vars
		files:  a.app.config.server.max_file_uploads
	})
	a.trim_trailing_slashes(mut r)

	mut res := if a.health != '' && r.path == a.health && r.method in ['GET', 'HEAD'] {
		web.html(healthy)
	} else {
		web.respond(a.handler, mut r)
	}
	if res.header.get_custom(request_id_header) or { '' } == '' {
		res.header.set_custom(request_id_header, r.id) or {}
	}
	// Outside local development, the platform's access logs already record
	// each request.
	if a.app.config.app.env == config.local {
		eprintln('${time.now().format_ss()} ${r.method} ${r.path} ${res.status} ${time.since(started)}')
	}
	return res
}

// trim_trailing_slashes makes /users/ reach the route for /users. A
// directory in public/ keeps its slash, so its index.html is served.
fn (a &Application) trim_trailing_slashes(mut r web.Request) {
	if r.raw_path.len <= 1 || !r.raw_path.ends_with('/') {
		return
	}
	if !r.path.contains('..') && os.is_dir(os.join_path(a.app.root, 'public', r.path.trim('/'))) {
		return
	}
	r.raw_path = r.raw_path.trim_right('/')
	if r.raw_path == '' {
		r.raw_path = '/'
	}
	r.path = r.path.trim_right('/')
	if r.path == '' {
		r.path = '/'
	}
}

// request_id keeps the ID a load balancer gave the request, so one ID
// follows it through every service, and makes a new one otherwise. An ID
// with spaces or line breaks could forge a log line, so it isn't kept.
fn request_id(given string) string {
	if given.len >= 1 && given.len <= 128
		&& given.bytes().all(it.is_letter() || it.is_digit() || it in [`-`, `_`, `.`, `:`]) {
		return given
	}
	// crypto.rand reads from the operating system, so worker threads don't
	// share a generator (V's default one isn't thread safe).
	bytes := rand.bytes(16) or { return time.now().unix_nano().hex() }
	return bytes.hex()
}

const healthy = '<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><title>Application up</title></head><body><p>Application up</p></body></html>'
