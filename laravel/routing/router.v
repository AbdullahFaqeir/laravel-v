// Module routing matches requests to handlers. Routes are registered from
// your route files, then checked once when the application starts: Laravel
// picks the most specific route for each request, and refuses to start if
// two routes could answer the same request with neither more specific.
module routing

import laravel.head
import laravel.inertia
import laravel.web

struct Scope {
mut:
	prefix     string
	names      string
	middleware []web.Middleware
	without    []int // type indexes of excluded middleware
	wheres     map[string]Constraint
	json       bool
	group      string
	limits     web.Limits // zero fields keep the defaults
	heads      []head.Head
}

fn (s &Scope) clone() Scope {
	return Scope{
		prefix:     s.prefix
		names:      s.names
		middleware: s.middleware.clone()
		without:    s.without.clone()
		wheres:     s.wheres.clone()
		json:       s.json
		group:      s.group
		limits:     s.limits
		heads:      s.heads.clone()
	}
}

// Router registers routes. prefix, name, middleware, without, where and
// json each return a new router with that setting, which registers into
// the same application, so a group of routes can live in a variable:
//
//	mut admin := route.prefix('/admin').middleware(auth.Authenticate{})
//	admin.get('/users', users.index)
@[heap]
pub struct Router {
mut:
	table &Table = unsafe { nil }
	scope Scope
}

pub fn new_router() &Router {
	return &Router{
		table: &Table{}
	}
}

fn (rt &Router) derive() &Router {
	return &Router{
		table: rt.table
		scope: rt.scope.clone()
	}
}

// prefix returns a router whose routes start with a path, such as /admin.
pub fn (rt &Router) prefix(prefix string) &Router {
	mut d := rt.derive()
	d.scope.prefix = join(rt.scope.prefix, prefix)
	return d
}

// name returns a router that puts a prefix, such as `admin.`, before the
// name of each of its routes.
pub fn (rt &Router) name(prefix string) &Router {
	mut d := rt.derive()
	d.scope.names = rt.scope.names + prefix
	return d
}

// middleware returns a router whose routes run these middleware, in order.
pub fn (rt &Router) middleware(middleware ...web.Middleware) &Router {
	mut d := rt.derive()
	d.scope.middleware << middleware
	return d
}

// without returns a router whose routes skip middleware of these types,
// whether a router, a route or a middleware group attached them.
pub fn (rt &Router) without(middleware ...web.Middleware) &Router {
	mut d := rt.derive()
	for m in middleware {
		d.scope.without << web.type_idx_of(m)
	}
	return d
}

// where returns a router whose routes restrict a parameter's values.
pub fn (rt &Router) where(param string, constraint Constraint) &Router {
	mut d := rt.derive()
	d.scope.wheres[param] = constraint
	return d
}

// json returns a router whose routes always answer errors as JSON.
pub fn (rt &Router) json() &Router {
	mut d := rt.derive()
	d.scope.json = true
	return d
}

// limits returns a router whose routes change the request limits; a field
// left at zero keeps the limit the routes already had.
pub fn (rt &Router) limits(limits web.Limits) &Router {
	mut d := rt.derive()
	d.scope.limits = rt.scope.limits.merged(limits)
	return d
}

// labelled returns a router that marks its routes as belonging to a
// middleware group (web or api), for route:list.
pub fn (rt &Router) labelled(group string) &Router {
	mut d := rt.derive()
	d.scope.group = group
	return d
}

// with_head returns a router that merges h into the <head> of every route
// it registers, such as robots rules for an admin section:
//
//	mut admin := route.prefix('/admin').with_head(head.Head{robots: 'noindex, nofollow'})
//
// A route's own head wins over its router's, and head.merge in a handler
// wins over both.
pub fn (rt &Router) with_head(h head.Head) &Router {
	mut scoped := rt.derive()
	scoped.scope.heads << h
	return scoped
}

// group registers routes through a function, to indent them under their
// shared settings.
pub fn (rt &Router) group(register fn (mut route Router)) {
	mut d := rt.derive()
	register(mut d)
}

fn (mut rt Router) add(methods []string, uri string, handler web.Handler) &Route {
	mut route := &Route{
		methods: methods.map(it.to_upper())
		uri:     join(rt.scope.prefix, uri)
		handler: handler
		scope:   rt.scope.clone()
	}
	rt.table.routes << route
	return route
}

pub fn (mut rt Router) get(uri string, handler web.Handler) &Route {
	return rt.add(['GET'], uri, handler)
}

pub fn (mut rt Router) post(uri string, handler web.Handler) &Route {
	return rt.add(['POST'], uri, handler)
}

pub fn (mut rt Router) put(uri string, handler web.Handler) &Route {
	return rt.add(['PUT'], uri, handler)
}

pub fn (mut rt Router) patch(uri string, handler web.Handler) &Route {
	return rt.add(['PATCH'], uri, handler)
}

pub fn (mut rt Router) delete(uri string, handler web.Handler) &Route {
	return rt.add(['DELETE'], uri, handler)
}

pub fn (mut rt Router) options(uri string, handler web.Handler) &Route {
	return rt.add(['OPTIONS'], uri, handler)
}

// any answers every method.
pub fn (mut rt Router) any(uri string, handler web.Handler) &Route {
	return rt.add([]string{}, uri, handler)
}

// match answers several methods: route.match(['GET', 'POST'], '/search', h).
pub fn (mut rt Router) match(methods []string, uri string, handler web.Handler) &Route {
	return rt.add(methods, uri, handler)
}

// redirect answers a path with a 302 to another. The destination may use
// the path's parameters: route.redirect('/posts/{post}', '/articles/{post}').
pub fn (mut rt Router) redirect(from string, to string) &Route {
	return rt.redirect_with(from, to, 302)
}

// permanent_redirect is redirect with a 301.
pub fn (mut rt Router) permanent_redirect(from string, to string) &Route {
	return rt.redirect_with(from, to, 301)
}

fn (mut rt Router) redirect_with(from string, to string, status int) &Route {
	mut route := rt.any(from, fn [to, status] (mut r web.Request) web.Response {
		return web.redirect(destination(to, r)).with_status(status)
	})
	route.redirect_to = to
	route.action = 'redirect to ' + to
	return route
}

// view answers GET requests with a view and its data, for a page that
// needs no handler of its own: route.view('/about', 'about', web.nothing).
pub fn (mut rt Router) view[T](uri string, name string, data T) &Route {
	mut route := rt.get(uri, fn [name, data] [T](mut r web.Request) web.Response {
		return web.view(name, data)
	})
	route.action = 'view'
	return route
}

// inertia answers GET requests with an Inertia page component and no
// props, for a page that needs no handler of its own:
// route.inertia('/about', 'About'). The route needs inertia.Middleware.
pub fn (mut rt Router) inertia(uri string, component string) &Route {
	mut route := rt.get(uri, fn [component] (mut r web.Request) web.Response {
		return inertia.render(component)
	})
	route.action = 'inertia ' + component
	return route
}

// fallback answers requests under this router's prefix that no route and
// no public file answers.
pub fn (mut rt Router) fallback(handler web.Handler) &Route {
	mut route := &Route{
		uri:         join(rt.scope.prefix, '{fallback...}')
		handler:     handler
		scope:       rt.scope.clone()
		is_fallback: true
	}
	rt.table.fallbacks << route
	return route
}

// Route is one registered route. Chain methods onto it to name it or to
// give it middleware and constraints of its own.
@[heap]
pub struct Route {
pub:
	methods []string // empty for a route that answers every method
	uri     string
mut:
	handler     web.Handler = unsafe { nil }
	scope       Scope
	route_name  string
	own         []string // parameters this route's own where calls restrict
	redirect_to string
	// action describes the handler for route:list, such as view or
	// inertia Pricing; empty for a function, which V can't name.
	action      string
	is_fallback bool
	raw         bool
	pipeline    web.Handler = unsafe { nil }
}

// raw_body leaves the request body unparsed for the handler, so one that
// stores what a client sent gets its bytes even when the content type is
// one the router would read as a form or JSON.
pub fn (mut route Route) raw_body() &Route {
	route.raw = true
	return route
}

// name names the route, after any name prefix of its router, so you can
// generate URLs to it: route.get('/users/{user}', users.show).name('users.show').
pub fn (mut route Route) name(name string) &Route {
	route.route_name = route.scope.names + name
	return route
}

// middleware adds middleware that run after the router's.
pub fn (mut route Route) middleware(middleware ...web.Middleware) &Route {
	route.scope.middleware << middleware
	return route
}

// without skips middleware of these types on this route.
pub fn (mut route Route) without(middleware ...web.Middleware) &Route {
	for m in middleware {
		route.scope.without << web.type_idx_of(m)
	}
	return route
}

// where restricts a parameter's values: a request that doesn't fit is a 404.
pub fn (mut route Route) where(param string, constraint Constraint) &Route {
	route.scope.wheres[param] = constraint
	route.own << param
	return route
}

// limits changes the request limits for this route, such as a larger body
// for an upload: route.post('/videos', store).limits(web.Limits{uploads: 512 << 20}).
pub fn (mut route Route) limits(limits web.Limits) &Route {
	route.scope.limits = route.scope.limits.merged(limits)
	return route
}

// with_head merges h into the route's <head>, over its router's:
// route.view('/contact', 'contact', web.nothing).with_head(head.Head{title: 'Contact Us'}).
pub fn (mut route Route) with_head(h head.Head) &Route {
	route.scope.heads << h
	return route
}

// stack is the middleware the route runs, outermost first.
fn (route &Route) stack() []web.Middleware {
	return route.scope.middleware.filter(web.type_idx_of(it) !in route.scope.without)
}

// answered lists the methods the route answers: a GET route answers HEAD too.
fn (route &Route) answered() []string {
	mut methods := route.methods.clone()
	if 'GET' in methods && 'HEAD' !in methods {
		methods << 'HEAD'
	}
	return methods
}

// info describes the route, for the request and for route:list.
pub fn (route &Route) info() web.Route {
	return web.Route{
		name:       route.route_name
		uri:        route.uri
		methods:    route.answered()
		middleware: route.stack().map(web.type_name_of(it))
		json:       route.scope.json
		fields:     fields_of(route.uri)
		handler:    if route.action != '' { route.action } else { 'Closure' }
	}
}

// fields_of maps each parameter of a route's path to the field it names
// after a colon, as {post:slug} names slug.
fn fields_of(uri string) map[string]string {
	mut named := map[string]string{}
	for segment in uri.split('/') {
		name, field, _ := parse_segment(segment) or { continue }
		if field != '' {
			named[name] = field
		}
	}
	return named
}

// group_name is the middleware group (web or api) the route file ran in.
pub fn (route &Route) group_name() string {
	return route.scope.group
}

fn (route &Route) label() string {
	methods := if route.methods.len == 0 { 'ANY' } else { route.methods.join('|') }
	return '${methods} ${route.uri}'
}

// join joins a prefix and a URI into a path with one leading slash and no
// trailing one.
fn join(prefix string, uri string) string {
	joined := prefix.trim('/') + '/' + uri.trim('/')
	return '/' + joined.trim('/')
}
