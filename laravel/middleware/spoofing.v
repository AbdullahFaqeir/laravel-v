// Module middleware holds the middleware Laravel ships with.
module middleware

import net.urllib
import laravel.web

// peeked is how much of a body SpoofMethods reads to find the _method field.
const peeked = 64 << 10

// SpoofMethods lets HTML forms, which only send GET and POST, reach PUT,
// PATCH and DELETE routes. For a POST request it takes the method from
// the X-HTTP-Method-Override header, the `_method` form field, or the
// `_method` query parameter, in that order.
//
// It runs before routing, when the route's request limits aren't known
// yet, so it doesn't parse the body: it only looks through the first
// 64 KiB of a form for the field.
pub struct SpoofMethods {}

pub fn (m SpoofMethods) handle(mut r web.Request, next web.Next) web.Response {
	if r.method != 'POST' {
		return next(mut r)
	}
	mut method := r.header_value('X-HTTP-Method-Override')
	if method == '' {
		method = method_field(r)
	}
	if method == '' {
		method = r.query_value('_method')
	}
	method = method.to_upper()
	if method in ['PUT', 'PATCH', 'DELETE'] {
		r.method = method
	}
	return next(mut r)
}

// method_field returns the _method field of a URL-encoded form body, or ''.
fn method_field(r &web.Request) string {
	if r.content_type() != 'application/x-www-form-urlencoded' {
		return ''
	}
	mut start := r.body
	if start.len > peeked {
		// A pair cut off by the limit is dropped, since its value may be
		// incomplete.
		start = start[..peeked]
		start = start[..start.last_index('&') or { 0 }]
	}
	for pair in start.split('&') {
		if pair.starts_with('_method=') {
			return urllib.query_unescape(pair[8..]) or { '' }
		}
	}
	return ''
}
