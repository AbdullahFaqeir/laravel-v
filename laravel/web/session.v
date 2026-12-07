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
			log.from(r).in_package('laravel/web').warn(r, 'data flashed with a response was dropped, since the route has no session; flash data needs the StartSession middleware',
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
			s.flash_input(flashed_input(r))
		}
	})
}

// flashed_input is the request's input as old input, without the fields
// the application never flashes (Errors.dont_flash); the session leaves
// out the password fields.
fn flashed_input(r &Request) map[string]json2.Any {
	mut input := input_as_json(r.data())
	if hooks := errors_from(r) {
		for field in hooks.dont_flash {
			input = forget_pattern(input, field)
		}
	}
	return input
}

// forget_pattern returns data without the values at a dot path, where a
// * segment stands for every key or index: `cards.*.number`, `tokens.*`.
// An index of a list left out is null, so the others keep their place.
fn forget_pattern(data map[string]json2.Any, pattern string) map[string]json2.Any {
	if pattern == '' {
		return data
	}
	return forget_at(json2.Any(data), pattern.split('.')).as_map()
}

fn forget_at(node json2.Any, segments []string) json2.Any {
	if segments.len == 0 {
		return node
	}
	seg := segments[0]
	rest := segments[1..]
	match node {
		map[string]json2.Any {
			if rest.len == 0 && seg == '*' {
				return json2.Any(map[string]json2.Any{})
			}
			mut kept := map[string]json2.Any{}
			for k, v in node {
				if k != seg && seg != '*' {
					kept[k] = v
				} else if rest.len > 0 {
					kept[k] = forget_at(v, rest)
				}
			}
			return json2.Any(kept)
		}
		[]json2.Any {
			if rest.len == 0 && seg == '*' {
				return json2.Any([]json2.Any{})
			}
			index := list_index(seg, node.len) or { -1 }
			mut kept := []json2.Any{cap: node.len}
			for i, v in node {
				if seg != '*' && i != index {
					kept << v
				} else if rest.len > 0 {
					kept << forget_at(v, rest)
				} else {
					kept << json2.Any(json2.null)
				}
			}
			return json2.Any(kept)
		}
		else {
			return node
		}
	}
}

// list_index reads a path segment as an index of a list of length items,
// written without a sign or leading zeros.
fn list_index(seg string, length int) ?int {
	if seg == '' || !seg.bytes().all(it >= `0` && it <= `9`) {
		return none
	}
	i := seg.int()
	if i.str() != seg || i >= length {
		return none
	}
	return i
}

fn input_as_json(data map[string]validation.Value) map[string]json2.Any {
	text := validation.to_json(validation.Value(data))
	return (json2.decode[json2.Any](text) or { json2.Any(map[string]json2.Any{}) }).as_map()
}
