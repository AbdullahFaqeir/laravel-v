module web

import net.http
import laravel.jsontext
import laravel.cookie
import laravel.mime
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
	// stream makes the body as it is sent, after the handler returns.
	stream ?&Streamed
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

// json answers with v as JSON, written as Go's json.Marshal writes it
// (a struct's fields in order, a map's keys sorted, <, > and & escaped, a
// time in RFC 3339); a value it can't write, such as NaN, fails the
// response, as the Go port's JSON does.
pub fn json[T](v T) Response {
	body := jsontext.encode_html(v) or {
		return Response{
			err: error('web: encoding a JSON response: ${err.msg()}')
		}.with_header('Content-Type', 'application/json')
	}
	return Response{
		body: body
	}.with_header('Content-Type', 'application/json')
}

// created answers with value as JSON and a 201 Created.
pub fn created[T](value T) Response {
	return json(value).with_status(201)
}

pub fn no_content() Response {
	return Response{
		status: 204
	}
}

// redirect answers with a 302 to a URL or path.
pub fn redirect(url string) Response {
	if url.contains_any('\r\n\x00') {
		return Response{
			status: 302
			err:    invalid_location(url)
		}
	}
	return Response{
		status: 302
	}.with_header('Location', url)
}

fn invalid_location(location string) IError {
	return error("web: can't redirect to ${mime.go_quote(location)}: it isn't a valid header value")
}

// redirect_route answers with a 302 to a named route. If the name or the
// parameters are wrong, the response is a 500.
pub fn redirect_route(name string, params urls.Params) Response {
	return redirect('').then(fn [name, params] (mut r Request, mut res Response) ! {
		location := urls.route(r, name, params)!
		res.header.set_custom('Location', location) or {}
	})
}

// with_query adds query to a redirect's location, before its fragment:
//
//	return web.redirect('/posts/42').with_query({'tab': ['comments']})
//
// The keys are sorted, as Go's url.Values.Encode writes them.
pub fn (r Response) with_query(query map[string][]string) Response {
	encoded := encode_query(query)
	if encoded == '' {
		return r
	}
	return r.then(fn [encoded] (mut _ Request, mut res Response) ! {
		location := res.header.get_custom('Location') or { '' }
		base := location.all_before('#')
		separator := if base.contains('?') { '&' } else { '?' }
		mut changed := base + separator + encoded
		if location.contains('#') {
			changed += '#' + location.all_after('#')
		}
		res.header.set_custom('Location', changed) or {}
	})
}

// with_fragment adds or replaces the fragment, after #, of a redirect's
// location.
pub fn (r Response) with_fragment(fragment string) Response {
	return r.then(fn [fragment] (mut _ Request, mut res Response) ! {
		location := (res.header.get_custom('Location') or { '' }).all_before('#')
		res.header.set_custom('Location', location + '#' + fragment.trim_string_left('#')) or {}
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
	location := res.header.get_custom('Location') or { '' }
	if location.contains_any('\r\n\x00') {
		return invalid_location(location)
	}
	return none
}
