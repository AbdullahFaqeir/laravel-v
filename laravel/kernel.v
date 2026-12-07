module laravel

import crypto.rand
import net.urllib
import os
import time
import laravel.broadcast
import laravel.cache
import laravel.config
import laravel.db
import laravel.feature
import laravel.foundation
import laravel.head
import laravel.log
import laravel.view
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
	r.id = request_id(r.header_value(request_id_header))
	r.ctx = log.with_request_id(db.track_writes(a.base), r.id)
	mut span := a.start_request_span(mut r, started)
	a.proxies.apply(mut r)
	// The request's URLs start at the scheme and host it arrived at.
	r.ctx = foundation.with_url_root(r.ctx, r.root())
	if served := a.serving {
		r.ctx = with_host(r.ctx, served)
	}
	cloud_id := r.header_value('Cloud-Request-ID')
	if is_reasonable_id(cloud_id) {
		r.ctx = log.with_cloud_request_id(r.ctx, cloud_id)
	}
	socket := r.header_value(broadcast.socket_header)
	if socket != '' {
		r.ctx = broadcast.with_request_socket(r.ctx, socket)
	}
	for change in r.context_changes {
		r.ctx = change(r.ctx)
	}
	r.set_limits(web.Limits{
		...web.default_limits
		fields: a.app.config.server.max_input_vars
		files:  a.app.config.server.max_file_uploads
	})
	a.trim_trailing_slashes(mut r)
	r.ctx = foundation.with_unit(feature.fresh(cache.with_memos(r.ctx)))
	r.ctx = head.new_context(r.ctx, a.head, head.Page{
		name:  a.app.config.app.name
		root:  r.root()
		path:  r.raw_path
		query: r.raw_query
	})
	r.read_cookies()

	// Outside local development, the platform's access logs already record
	// each request.
	mut level := if a.app.config.app.env == config.local { log.level_info } else { log.level_debug }
	started_ctx := r.ctx
	mut res := if a.health != '' && r.path == a.health && r.method in ['GET', 'HEAD'] {
		level = log.level_debug
		web.html(healthy)
	} else if a.is_reload_stream(r) {
		// The stream stays open, so the server answers it itself; here it
		// answers with the boot event alone.
		level = log.level_debug
		reload_response()
	} else {
		web.respond(a.handler, mut r)
	}
	r.ensure_browsers_keep(res.cookies) or { res = web.render_error(r, err) }
	r.write_cookies(mut res)
	// A file response answers the request's range and conditional headers
	// once the middleware has seen it, as the Go port's server does when it
	// writes it.
	res.prepare(mut r)
	if res.header.get_custom(request_id_header) or { '' } == '' {
		res.header.set_custom(request_id_header, r.id) or {}
	}
	// The line is written with the context the request started with, so
	// it carries the request's ID but no value a middleware added.
	elapsed := time.since(started)
	a.logger.in_package('laravel/web').log(started_ctx, level, '${r.method} ${r.path} ${res.status}', log.attr('status',
		res.status), log.attr('duration_ms', f64(elapsed.microseconds()) / 1000))
	if mut s := span {
		end_request_span(mut s, r, res)
	}
	return res
}

// is_reload_stream reports whether a request is for the reload stream,
// which only debug mode answers.
fn (a &Application) is_reload_stream(r &web.Request) bool {
	return a.app.config.app.debug && r.method == 'GET' && r.path == view.reload_path
		&& a.health != view.reload_path
}

fn reload_response() web.Response {
	return web.Response{
		body: view.boot_event()
	}.with_header('Content-Type', 'text/event-stream').with_header('Cache-Control', 'no-cache')
}

// trim_trailing_slashes makes /users/ reach the route for /users. A
// directory in public/ keeps its slash, so its index.html is served.
//
// The slashes are trimmed from the path as it was sent, and the decoded
// path is decoded from that again, as the Go port does, so an encoded
// slash that ends a parameter, as in /users/a%2F/, stays part of it.
fn (a &Application) trim_trailing_slashes(mut r web.Request) {
	if r.raw_path.len <= 1 || !r.raw_path.ends_with('/') {
		return
	}
	if !r.path.contains('..') && os.is_dir(a.app.config.app.public_path(r.path.trim('/'))) {
		return
	}
	r.raw_path = r.raw_path.trim_right('/')
	if r.raw_path == '' {
		r.raw_path = '/'
	}
	r.path = urllib.path_unescape(r.raw_path) or { r.raw_path }
}

// is_reasonable_id reports whether an ID from a header is 1 to 128
// letters, digits and -_.: so that it can't forge a log line.
fn is_reasonable_id(id string) bool {
	return id.len >= 1 && id.len <= 128
		&& id.bytes().all(it.is_letter() || it.is_digit() || it in [`-`, `_`, `.`, `:`])
}

// request_id keeps the ID a load balancer gave the request, so one ID
// follows it through every service, and makes a new one otherwise. An ID
// with spaces or line breaks could forge a log line, so it isn't kept.
fn request_id(given string) string {
	if is_reasonable_id(given) {
		return given
	}
	// crypto.rand reads from the operating system, so worker threads don't
	// share a generator (V's default one isn't thread safe).
	bytes := rand.bytes(16) or { return time.now().unix_nano().hex() }
	return bytes.hex()
}

const healthy = '<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><title>Application up</title>\n<style>html{min-height:100%;background:linear-gradient(oklch(84.5% 0.143 164.978),#fff)}</style></head><body></body></html>'
