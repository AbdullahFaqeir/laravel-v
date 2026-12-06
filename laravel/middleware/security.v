module middleware

import laravel.web

// SecurityHeaders gives every response two security headers:
//
//   - X-Frame-Options: SAMEORIGIN keeps other origins from framing the
//     pages, against clickjacking.
//   - X-Content-Type-Options: nosniff makes browsers keep to the declared
//     Content-Type, rather than sniff uploads as scripts.
//
// It runs as global middleware, so error pages and static files have them
// too. A header the response sets already is kept.
//
// Global middleware runs before routing, so a route can't leave it out. To
// let another site frame a page, such as a widget, move it into the web
// group, and leave it out on that route.
pub struct SecurityHeaders {}

pub fn (m SecurityHeaders) handle(mut r web.Request, next web.Next) web.Response {
	mut res := next(mut r)
	for key, value in {
		'X-Frame-Options':        'SAMEORIGIN'
		'X-Content-Type-Options': 'nosniff'
	} {
		if (res.header.get_custom(key) or { '' }) == '' {
			res.header.set_custom(key, value) or {}
		}
	}
	return res
}
