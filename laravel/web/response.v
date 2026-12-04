module web

import net.http
import json2

pub struct Response {
pub mut:
	status int = 200
	header http.Header
	body   string
	// err holds the failure for web.fail; the kernel renders it for the
	// request (JSON or HTML), after the route's middleware have seen it.
	err ?IError
}

pub fn (r Response) with_header(key string, value string) Response {
	mut c := r
	c.header.set_custom(key, value) or {}
	return c
}

pub fn (r Response) with_status(code int) Response {
	mut c := r
	c.status = code
	return c
}

pub fn text(s string) Response {
	return Response{
		body: s
	}.with_header('Content-Type', 'text/plain; charset=utf-8')
}

pub fn html(s string) Response {
	return Response{
		body: s
	}.with_header('Content-Type', 'text/html; charset=utf-8')
}

pub fn json[T](v T) Response {
	return Response{
		body: json2.encode(v)
	}.with_header('Content-Type', 'application/json')
}

pub fn no_content() Response {
	return Response{
		status: 204
	}
}

pub fn redirect(url string) Response {
	return Response{
		status: 302
	}.with_header('Location', url)
}

pub fn status_text(code int) string {
	return http.status_from_int(code).str()
}

// HttpError stops a request with a status, like Laravel's abort(404).
pub struct HttpError {
	Error
pub:
	status  int
	message string
}

pub fn (e HttpError) msg() string {
	return if e.message != '' { e.message } else { status_text(e.status) }
}

pub fn (e HttpError) code() int {
	return e.status
}

pub fn abort(code int) Response {
	return fail(HttpError{
		status: code
	})
}

pub fn abort_with(code int, message string) Response {
	return fail(HttpError{
		status:  code
		message: message
	})
}

// fail turns an error into a response. An error whose code() is an HTTP
// status (404, 403, 422...) keeps it; anything else is a 500.
pub fn fail(err IError) Response {
	c := err.code()
	return Response{
		status: if c >= 400 && c < 600 { c } else { 500 }
		err:    err
	}
}
