module laravel

import os
import rand
import time
import laravel.foundation
import laravel.routing
import laravel.web

// handle runs one request through the kernel: health route, global
// middleware, routing, route middleware, the handler, and error rendering.
// A panic anywhere becomes a 500; one failing request never stops the server.
pub fn (a &Application) handle(mut r web.Request) web.Response {
	started := time.now()
	mut bg := r.ctx
	r.ctx = foundation.with_app(bg, a.app)
	if r.id == '' {
		r.id = rand.hex(16)
	}
	if r.path.len > 1 && r.path.ends_with('/') {
		r.path = r.path.trim_right('/')
		if r.path == '' {
			r.path = '/'
		}
	}

	mut res := web.Response{}
	if a.health != '' && r.path == a.health && r.method in ['GET', 'HEAD'] {
		res = web.html(healthy)
	} else {
		res = guarded(a.dispatcher(), mut r)
	}
	if res.err != none {
		res = a.render_error(r, res)
	}
	if a.app.config.app.env != .testing {
		eprintln('${time.now().format_ss()} ${r.method} ${r.path} ${res.status} ${time.since(started)} [${r.id}]')
	}
	return res
}

// dispatcher is the innermost handler of the global middleware: it routes.
fn (a &Application) dispatcher() web.Handler {
	global := a.middleware.global
	router := a.router
	root := a.app.root
	return web.pipeline(global, fn [router, root] (mut r web.Request) web.Response {
		outcome, m, allowed := router.find(r.method, r.path)
		match outcome {
			.found {
				r.params = m.params.clone()
				r.route = m.route.name
				h := web.pipeline(m.route.middleware, m.route.handler)
				return guarded(h, mut r)
			}
			.method_not_allowed {
				return web.abort(405).with_header('Allow', allowed.join(', '))
			}
			.not_found {
				if r.method in ['GET', 'HEAD'] {
					if res := public_file(root, r.path) {
						return res
					}
				}
				if fb := router.fallback {
					h := web.pipeline(fb.middleware, fb.handler)
					return guarded(h, mut r)
				}
				return web.abort(404)
			}
		}
	})
}

// guarded runs h and turns a panic into a 500. recover() only works directly
// in a defer block, and a function that recovers returns its zero value, so
// the response is written through `out`.
fn guarded(h web.Handler, mut r web.Request) web.Response {
	mut out := web.Response{}
	call_guarded(h, mut r, mut out)
	return out
}

fn call_guarded(h web.Handler, mut r web.Request, mut out web.Response) {
	out = web.fail(PanicError{
		message: 'handler returned no response'
	})
	defer {
		if msg := recover() {
			out = web.fail(PanicError{
				message: msg
			})
		}
	}
	out = h(mut r)
}

pub struct PanicError {
	Error
pub:
	message string
}

pub fn (e PanicError) msg() string {
	return 'panic: ${e.message}'
}

// public_file serves a file from public/ when no route matches.
fn public_file(root string, path string) ?web.Response {
	if path == '/' || path.contains('..') || path.contains('\0') {
		return none
	}
	public := os.join_path(root, 'public')
	file := os.join_path(public, path.trim_left('/'))
	if !file.starts_with(public + os.path_separator) || !os.is_file(file) {
		return none
	}
	body := os.read_file(file) or { return none }
	return web.Response{
		body: body
	}.with_header('Content-Type', mime_type(file))
}

fn mime_type(file string) string {
	return match os.file_ext(file).to_lower() {
		'.html' { 'text/html; charset=utf-8' }
		'.css' { 'text/css; charset=utf-8' }
		'.js' { 'text/javascript; charset=utf-8' }
		'.json' { 'application/json' }
		'.svg' { 'image/svg+xml' }
		'.png' { 'image/png' }
		'.jpg', '.jpeg' { 'image/jpeg' }
		'.ico' { 'image/x-icon' }
		'.webp' { 'image/webp' }
		'.txt' { 'text/plain; charset=utf-8' }
		else { 'application/octet-stream' }
	}
}

// render_error turns a failed response into JSON for JSON clients and an
// error page for browsers. Outside debug mode a 500 never shows its cause.
fn (a &Application) render_error(r &web.Request, res web.Response) web.Response {
	err := res.err or { return res }
	debug := a.app.config.app.debug
	status := res.status
	if status >= 500 {
		eprintln('[${r.id}] ${r.method} ${r.path}: ${err.msg()}')
	}
	message := if status >= 500 && !debug { 'Server Error' } else { err.msg() }
	mut out := if r.expects_json() {
		mut body := '{"message":${json_string(message)}'
		if debug && status >= 500 {
			body += ',"error":${json_string(err.type_name())}'
		}
		web.Response{
			body: body + '}'
		}.with_header('Content-Type', 'application/json')
	} else {
		web.html(error_page(status, message))
	}
	out.status = status
	for key in res.header.keys() {
		for v in res.header.custom_values(key) {
			out.header.add_custom(key, v) or {}
		}
	}
	return out
}

fn json_string(s string) string {
	mut out := []u8{cap: s.len + 2}
	out << `"`
	for ch in s.bytes() {
		match ch {
			`"` { out << '\\"'.bytes() }
			`\\` { out << '\\\\'.bytes() }
			`\n` { out << '\\n'.bytes() }
			`\r` { out << '\\r'.bytes() }
			`\t` { out << '\\t'.bytes() }
			else {
				if ch < 0x20 {
					out << '\\u00${ch.hex()}'.bytes()
				} else {
					out << ch
				}
			}
		}
	}
	out << `"`
	return out.bytestr()
}

fn escape_html(s string) string {
	return s.replace_each(['&', '&amp;', '<', '&lt;', '>', '&gt;', '"', '&quot;', "'", '&#39;'])
}

fn error_page(status int, message string) string {
	reason := escape_html(web.status_text(status))
	msg := escape_html(message)
	return '<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>${status} ${reason}</title><style>body{margin:0;font-family:ui-sans-serif,system-ui,sans-serif}.center{display:flex;align-items:center;justify-content:center;min-height:100vh;gap:1rem;color:#4b5563}strong{font-size:1.125rem;padding-right:1rem;border-right:1px solid #d1d5db}</style></head><body><div class="laravel-error"><div class="center"><strong>${status}</strong><span>${msg}</span></div></div></body></html>'
}

const healthy = '<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><title>Application up</title></head><body><p>Application up</p></body></html>'

// MethodSpoofing lets an HTML form's POST act as PUT, PATCH or DELETE
// through a `_method` field or the X-HTTP-Method-Override header.
pub struct MethodSpoofing {}

pub fn (m MethodSpoofing) handle(mut r web.Request, next web.Next) web.Response {
	if r.method == 'POST' {
		mut wanted := r.header_value('X-HTTP-Method-Override')
		if wanted == '' && !r.is_json() {
			wanted = r.form()['_method'] or { '' }
		}
		wanted = wanted.to_upper()
		if wanted in ['PUT', 'PATCH', 'DELETE'] {
			r.method = wanted
		}
	}
	return next(mut r)
}

// routes lists the registered routes, for route:list.
pub fn (a &Application) routes() []&routing.Route {
	return a.router.routes
}
