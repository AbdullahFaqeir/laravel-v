// Module routing matches requests to handlers. Routes are registered at run
// time from your route files, then checked once at startup.
module routing

import laravel.web

@[heap]
pub struct Route {
pub:
	method   string
	uri      string
	segments []string
	handler  web.Handler = unsafe { nil }
pub mut:
	name       string
	middleware []web.Middleware
	group      string // the middleware group the route file runs in: web or api
}

@[heap]
pub struct Router {
mut:
	prefix     string
	middleware []web.Middleware
	group      string
pub mut:
	routes   []&Route
	fallback ?&Route
}

pub fn new_router() &Router {
	return &Router{}
}

fn split(path string) []string {
	return path.trim('/').split('/').filter(it != '')
}

fn join(prefix string, uri string) string {
	p := '/' + (split(prefix).join('/') + '/' + split(uri).join('/')).trim('/')
	return p
}

fn (mut rt Router) add(method string, uri string, h web.Handler) &Route {
	full := join(rt.prefix, uri)
	mut r := &Route{
		method:     method
		uri:        full
		segments:   split(full)
		handler:    h
		middleware: rt.middleware.clone()
		group:      rt.group
	}
	rt.routes << r
	return r
}

pub fn (mut rt Router) get(uri string, h web.Handler) &Route {
	return rt.add('GET', uri, h)
}

pub fn (mut rt Router) post(uri string, h web.Handler) &Route {
	return rt.add('POST', uri, h)
}

pub fn (mut rt Router) put(uri string, h web.Handler) &Route {
	return rt.add('PUT', uri, h)
}

pub fn (mut rt Router) patch(uri string, h web.Handler) &Route {
	return rt.add('PATCH', uri, h)
}

pub fn (mut rt Router) delete(uri string, h web.Handler) &Route {
	return rt.add('DELETE', uri, h)
}

pub fn (mut rt Router) options(uri string, h web.Handler) &Route {
	return rt.add('OPTIONS', uri, h)
}

// fallback handles requests that match no route and no public file.
pub fn (mut rt Router) set_fallback(h web.Handler) &Route {
	r := &Route{
		method:     '*'
		uri:        '{fallback}'
		handler:    h
		middleware: rt.middleware.clone()
		group:      rt.group
	}
	rt.fallback = r
	return r
}

// named gives the route a name for URL generation (route.named('posts.show')).
pub fn (mut r Route) named(name string) &Route {
	r.name = name
	return r
}

// with_middleware adds middleware to this route only.
pub fn (mut r Route) with_middleware(m ...web.Middleware) &Route {
	r.middleware << m
	return r
}

// group adds routes that share middleware.
pub fn (mut rt Router) group(middleware []web.Middleware, body fn (mut rt Router)) {
	saved := rt.middleware.clone()
	rt.middleware << middleware
	body(mut rt)
	rt.middleware = saved
}

// prefix adds routes under a URI prefix, such as /admin.
pub fn (mut rt Router) prefix(prefix string, body fn (mut rt Router)) {
	saved := rt.prefix
	rt.prefix = join(rt.prefix, prefix)
	body(mut rt)
	rt.prefix = saved
}

// in_group registers routes from one route file (web or api) under a prefix
// and the group's middleware; the kernel calls it, not applications.
pub fn (mut rt Router) in_group(group string, prefix string, middleware []web.Middleware, body fn (mut rt Router)) {
	saved_group, saved_prefix, saved_mw := rt.group, rt.prefix, rt.middleware.clone()
	rt.group = group
	rt.prefix = join(saved_prefix, prefix)
	rt.middleware = middleware.clone()
	body(mut rt)
	rt.group, rt.prefix, rt.middleware = saved_group, saved_prefix, saved_mw
}

fn (r &Route) match_path(segments []string) ?map[string]string {
	if segments.len != r.segments.len {
		return none
	}
	mut params := map[string]string{}
	for i, s in r.segments {
		if s.starts_with('{') && s.ends_with('}') {
			if segments[i] == '' {
				return none
			}
			params[s[1..s.len - 1]] = segments[i]
		} else if s != segments[i] {
			return none
		}
	}
	return params
}

// shape is the route's path with parameter names erased, for conflict checks.
fn (r &Route) shape() string {
	return r.segments.map(if it.starts_with('{') { '{}' } else { it }).join('/')
}

// check lists every routing mistake at once: two routes answering the same
// request, a name used twice, or a parameter named twice in one URI.
pub fn (rt &Router) check() []string {
	mut problems := []string{}
	mut seen := map[string]string{}
	mut names := map[string]string{}
	for r in rt.routes {
		key := r.method + ' /' + r.shape()
		if first := seen[key] {
			problems << 'routing: ${r.method} ${r.uri} conflicts with ${r.method} ${first}'
		} else {
			seen[key] = r.uri
		}
		if r.name != '' {
			if other := names[r.name] {
				problems << 'routing: the name "${r.name}" is used by both ${other} and ${r.method} ${r.uri}'
			} else {
				names[r.name] = '${r.method} ${r.uri}'
			}
		}
		mut params := map[string]bool{}
		for s in r.segments {
			if s.starts_with('{') {
				if s in params {
					problems << 'routing: ${r.uri} names the parameter ${s} twice'
				}
				params[s] = true
			}
		}
	}
	return problems
}

pub struct Match {
pub:
	route  &Route = unsafe { nil }
	params map[string]string
}

pub enum Outcome {
	found
	method_not_allowed
	not_found
}

// find matches a request. HEAD requests match GET routes.
pub fn (rt &Router) find(method string, path string) (Outcome, Match, []string) {
	segments := split(path)
	mut allowed := []string{}
	for r in rt.routes {
		params := r.match_path(segments) or { continue }
		if r.method == method || (method == 'HEAD' && r.method == 'GET') {
			return .found, Match{
				route:  r
				params: params
			}, []string{}
		}
		if r.method !in allowed {
			allowed << r.method
		}
	}
	if allowed.len > 0 {
		if 'GET' in allowed && 'HEAD' !in allowed {
			allowed << 'HEAD'
		}
		return .method_not_allowed, Match{}, allowed
	}
	return .not_found, Match{}, []string{}
}

// url builds the path for a named route.
pub fn (rt &Router) url(name string, params map[string]string) !string {
	for r in rt.routes {
		if r.name != name {
			continue
		}
		mut parts := []string{}
		for s in r.segments {
			if s.starts_with('{') {
				key := s[1..s.len - 1]
				parts << params[key] or { return error('route "${name}" needs the parameter ${key}') }
			} else {
				parts << s
			}
		}
		return '/' + parts.join('/')
	}
	return error('route "${name}" is not defined')
}
