module web

import json2
import laravel.log
import laravel.session
import laravel.validation

// session returns the visitor's session. It panics when StartSession, in
// the web group, didn't run on the route.
pub fn (r &Request) session() &session.Session {
	if r.sess == unsafe { nil } {
		panic('web: ${r.method} ${r.path} has no session: add the StartSession middleware to its route')
	}
	return r.sess
}

// has_session reports whether the request has a session.
pub fn (r &Request) has_session() bool {
	return r.sess != unsafe { nil }
}

// set_session gives the request its session; StartSession calls it.
pub fn (mut r Request) set_session(s &session.Session) {
	r.sess = s
}

// is_prefetch reports whether the request is a browser's prefetch, by its
// X-Moz, Purpose or Sec-Purpose header.
pub fn (r &Request) is_prefetch() bool {
	return r.header_value('X-Moz').to_lower() == 'prefetch'
		|| r.header_value('Purpose').to_lower() == 'prefetch'
		|| r.header_value('Sec-Purpose').to_lower() == 'prefetch'
}

// user_agent returns the User-Agent header.
pub fn (r &Request) user_agent() string {
	return r.header_value('User-Agent')
}

// previous_url is the visitor's previous page: the Referer header, else
// the session's previous URL, else the application's root.
pub fn (r &Request) previous_url() string {
	referer := r.header_value('Referer')
	if referer != '' {
		return referer
	}
	if r.has_session() {
		mut s := r.session()
		previous := s.previous_url()
		if previous != '' {
			return previous
		}
	}
	return r.root() + '/'
}

// back answers with a 302 to the visitor's previous page.
pub fn back() Response {
	return redirect('').then(fn (mut r Request, mut res Response) ! {
		res.header.set_custom('Location', r.previous_url())!
	})
}

// with flashes a value to the session for the next request, usually with
// a redirect: web.back().with('status', 'Profile saved.'). Without a
// session on the route, the value is dropped with a warning.
pub fn (r Response) with[T](key string, value T) Response {
	v := session.to_any(value)
	return r.then(fn [key, v] (mut r Request, mut _ Response) ! {
		if !r.has_session() {
			log.from(r).warn(r, 'data flashed with a response was dropped, since the route has no session; flash data needs the StartSession middleware',
				log.attr('key', key))
			return
		}
		mut s := r.session()
		s.flash_any(key, v)
	})
}

// with_input flashes the request's input to the session as old input for
// the next request's forms, without password fields.
pub fn (r Response) with_input() Response {
	return r.then(fn (mut r Request, mut _ Response) ! {
		if r.has_session() {
			mut s := r.session()
			s.flash_input(input_as_json(r.data()))
		}
	})
}

// with_errors flashes validation errors to a bag, for the next request's
// forms.
pub fn (r Response) with_errors(bag string, errors validation.Errors) Response {
	return r.then(fn [bag, errors] (mut r Request, mut _ Response) ! {
		if r.has_session() {
			mut s := r.session()
			s.flash_errors(bag, errors)
		}
	})
}

fn input_as_json(data map[string]validation.Value) map[string]json2.Any {
	text := validation.to_json(validation.Value(data))
	return (json2.decode[json2.Any](text) or { json2.Any(map[string]json2.Any{}) }).as_map()
}
