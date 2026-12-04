module routing

import lv.web

@[heap]
pub struct Route {
pub:
	method     string
	pattern    string
	segments   []string
	handler    web.Handler = unsafe { nil }
pub mut:
	name       string
	middleware []web.Middleware
}

@[heap]
pub struct Router {
pub mut:
	routes     []&Route
	names      map[string]int
	middleware []web.Middleware
	fallback   web.Handler = unsafe { nil }
}

fn split(path string) []string {
	return path.trim('/').split('/').filter(it != '')
}

fn (mut rt Router) add(method string, pattern string, h web.Handler) &Route {
	mut r := &Route{
		method:     method
		pattern:    pattern
		segments:   split(pattern)
		handler:    h
		middleware: rt.middleware.clone()
	}
	rt.routes << r
	return r
}

pub fn (mut rt Router) get(pattern string, h web.Handler) &Route {
	return rt.add('GET', pattern, h)
}

pub fn (mut rt Router) post(pattern string, h web.Handler) &Route {
	return rt.add('POST', pattern, h)
}

pub fn (mut rt Router) put(pattern string, h web.Handler) &Route {
	return rt.add('PUT', pattern, h)
}

pub fn (mut rt Router) delete(pattern string, h web.Handler) &Route {
	return rt.add('DELETE', pattern, h)
}

pub fn (mut r Route) named(name string) &Route {
	r.name = name
	return r
}

pub fn (mut r Route) with_middleware(m web.Middleware) &Route {
	r.middleware << m
	return r
}

// group runs body with extra middleware applied to the routes it adds.
pub fn (mut rt Router) group(middleware []web.Middleware, body fn (mut rt Router)) {
	saved := rt.middleware.clone()
	rt.middleware << middleware
	body(mut rt)
	rt.middleware = saved
}

fn (r &Route) match_path(segments []string) ?map[string]string {
	if segments.len != r.segments.len {
		return none
	}
	mut params := map[string]string{}
	for i, s in r.segments {
		if s.starts_with(':') {
			params[s[1..]] = segments[i]
		} else if s != segments[i] {
			return none
		}
	}
	return params
}

// check reports duplicate routes and names at startup, all at once.
pub fn (rt &Router) check() []string {
	mut problems := []string{}
	mut seen := map[string]bool{}
	mut names := map[string]bool{}
	for r in rt.routes {
		key := r.method + ' ' + r.segments.map(if it.starts_with(':') { ':' } else { it }).join('/')
		if key in seen {
			problems << 'two routes answer ${r.method} /${r.segments.join('/')}'
		}
		seen[key] = true
		if r.name != '' {
			if r.name in names {
				problems << 'route name "${r.name}" is used twice'
			}
			names[r.name] = true
		}
	}
	return problems
}

pub fn (rt &Router) url(name string, params map[string]string) !string {
	for r in rt.routes {
		if r.name == name {
			mut parts := []string{}
			for s in r.segments {
				if s.starts_with(':') {
					parts << params[s[1..]] or { return error('route ${name} needs ${s[1..]}') }
				} else {
					parts << s
				}
			}
			return '/' + parts.join('/')
		}
	}
	return error('route ${name} is not defined')
}

// dispatch finds the route: 405 when the path matches with another method,
// then the fallback, then 404.
pub fn (rt &Router) dispatch(mut req web.Request) web.Response {
	segments := split(req.path)
	mut allowed := []string{}
	for r in rt.routes {
		params := r.match_path(segments) or { continue }
		if r.method != req.method {
			allowed << r.method
			continue
		}
		req.params = params
		h := web.pipeline(r.middleware, r.handler)
		return h(mut req)
	}
	if allowed.len > 0 {
		return web.status(405).with_header('Allow', allowed.join(', '))
	}
	if rt.fallback != unsafe { nil } {
		return rt.fallback(mut req)
	}
	return web.status(404)
}
