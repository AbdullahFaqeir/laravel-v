module web

import net.http
import json2

pub struct Request {
pub mut:
	method string
	path   string
	params map[string]string
	header http.Header
	body   string
	values map[string]string // per-request values set by middleware
}

pub fn (r &Request) param(name string) string {
	return r.params[name] or { '' }
}

pub fn (r &Request) param_int(name string) !i64 {
	s := r.params[name] or { return error('missing route parameter ${name}') }
	if s == '' || !s.bytes().all(it.is_digit()) {
		return HttpError{
			status: 404
		}
	}
	return s.i64()
}

pub struct Response {
pub mut:
	status  int = 200
	header  http.Header
	body    string
}

pub fn (r Response) with_header(key string, value string) Response {
	mut c := r
	c.header.set_custom(key, value) or {}
	return c
}

pub fn text(s string) Response {
	return Response{
		body: s
	}.with_header('Content-Type', 'text/plain; charset=utf-8')
}

pub fn json_response[T](v T) Response {
	return Response{
		body: json2.encode(v)
	}.with_header('Content-Type', 'application/json')
}

pub fn status(code int) Response {
	return Response{
		status: code
		body:   http.status_from_int(code).str()
	}
}

// HttpError lets handlers stop with a status, like Laravel's abort(404).
pub struct HttpError {
	Error
pub:
	status int
}

pub fn (e HttpError) msg() string {
	return http.status_from_int(e.status).str()
}

pub fn (e HttpError) code() int {
	return e.status
}

pub fn abort(code int) Response {
	return fail(HttpError{
		status: code
	})
}

// fail renders an error: errors whose code() is an HTTP status (404, 422...)
// keep it; anything else is a 500 with no internals leaked.
pub fn fail(err IError) Response {
	c := err.code()
	if c >= 400 && c < 600 {
		return Response{
			status: c
			body:   err.msg()
		}
	}
	return Response{
		status: 500
		body:   'Server Error'
	}
}

pub type Handler = fn (mut r Request) Response

pub type Next = fn (mut r Request) Response

pub interface Middleware {
	handle(mut r Request, next Next) Response
}

// MiddlewareFunc adapts a plain function, like Go's web.MiddlewareFunc.
pub struct MiddlewareFunc {
pub:
	f fn (mut r Request, next Next) Response @[required]
}

pub fn (m MiddlewareFunc) handle(mut r Request, next Next) Response {
	return m.f(mut r, next)
}

// pipeline wraps handler in middleware so the first one runs outermost.
pub fn pipeline(middleware []Middleware, handler Handler) Handler {
	mut h := handler
	for i := middleware.len - 1; i >= 0; i-- {
		m := middleware[i]
		next := h
		h = fn [m, next] (mut r Request) Response {
			return m.handle(mut r, next)
		}
	}
	return h
}
