module web

import net.http
import os
import net.http.mime
import json2
import laravel.cookie
import laravel.urls

// Then runs when the response is finished, with the request in hand. An
// error from it turns the response into an error response.
pub type Then = fn (mut r Request, mut res Response) !

pub struct Response {
pub mut:
	status int = 200
	header http.Header
	body   string
	// err holds a failure from fail; it is rendered for the request (as
	// JSON or a page) before the response leaves the handler's layer.
	err ?IError
	// cookies are sent with the response, each with the session cookie's
	// attributes where it has none. Middleware may change them.
	cookies []cookie.Cookie
mut:
	thens []Then
	view  ?&ViewState
	// failure is the error the built-in error page or JSON error shows.
	failure ?IError
}

// cause returns the error that Laravel's built-in error page or JSON error
// response shows, or none for other responses, including those an error
// rendered itself as a Responder. On a fail response that a handler
// returned and nothing rendered yet, such as in a unit test, it is the
// error.
pub fn (r Response) cause() ?IError {
	if failure := r.failure {
		return failure
	}
	return r.err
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

// then defers work until the response is finished, when the request is
// known: redirect_route uses it to look up the route's URL.
pub fn (r Response) then(f Then) Response {
	mut c := r
	c.thens = r.thens.clone()
	c.thens << f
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

// redirect answers with a 302 to a URL or path.
pub fn redirect(url string) Response {
	return Response{
		status: 302
	}.with_header('Location', url)
}

// redirect_route answers with a 302 to a named route. If the name or the
// parameters are wrong, the response is a 500.
pub fn redirect_route(name string, params urls.Params) Response {
	return redirect('').then(fn [name, params] (mut r Request, mut res Response) ! {
		location := urls.route(r, name, params)!
		res.header.set_custom('Location', location) or {}
	})
}

// finish runs the response's deferred work and returns its failure, if any.
fn (mut res Response) finish(mut r Request) ?IError {
	if e := res.err {
		return e
	}
	thens := res.thens.clone()
	res.thens = []
	for f in thens {
		f(mut r, mut res) or { return err }
	}
	return none
}

// file answers with a file's contents, with a Content-Type from its
// extension. A file that can't be read is a 404.
pub fn file(path string) Response {
	body := os.read_file(path) or { return abort(404) }
	ext := os.file_ext(path).trim_left('.').to_lower()
	mut content_type := mime.get_content_type(mime.get_mime_type(ext))
	if content_type == '' {
		content_type = 'application/octet-stream'
	}
	return Response{
		body: body
	}.with_header('Content-Type', content_type)
}
