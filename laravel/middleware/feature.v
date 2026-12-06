module middleware

import laravel.feature
import laravel.foundation
import laravel.web

// RequireFeature lets a request through only when a feature is active:
//
//	route.middleware(middleware.require_feature(features.new_api)).get('/api/servers', servers.index)
//
// The application's own features need no scope, and a feature of the
// logged-in user's type checks the request's user, a guest's value when
// no one is logged in. For another scope, such as a team, set scope to
// load it from the request. An inactive feature answers 400 Bad Request,
// unless otherwise answers.
pub struct RequireFeature[S, V] {
pub:
	flag &feature.Flag[S, V] = unsafe { nil }
	// scope loads the feature's scope from the request.
	scope fn (mut r web.Request) !S = unsafe { nil }
	// otherwise answers a request whose feature is inactive.
	otherwise fn (mut r web.Request) web.Response = unsafe { nil }
}

// require_feature returns the middleware that requires a feature.
pub fn require_feature[S, V](flag &feature.Flag[S, V]) RequireFeature[S, V] {
	return RequireFeature[S, V]{
		flag: flag
	}
}

// for_scope returns the middleware loading the feature's scope from each
// request with scope.
pub fn (m RequireFeature[S, V]) for_scope(scope fn (mut r web.Request) !S) RequireFeature[S, V] {
	return RequireFeature[S, V]{
		...m
		scope: scope
	}
}

// or_else returns the middleware answering with handler, in place of 400,
// when the feature is inactive:
//
//	middleware.require_feature(features.new_api).or_else(fn (mut r web.Request) web.Response {
//		return web.redirect('/upgrade')
//	})
pub fn (m RequireFeature[S, V]) or_else(handler fn (mut r web.Request) web.Response) RequireFeature[S, V] {
	return RequireFeature[S, V]{
		...m
		otherwise: handler
	}
}

pub fn (m RequireFeature[S, V]) handle(mut r web.Request, next web.Next) web.Response {
	scope := m.resolve_scope(mut r) or { return web.fail(err) }
	active := feature.of(scope).active(r, m.flag) or { return web.fail(err) }
	if active {
		return next(mut r)
	}
	if !isnil(m.otherwise) {
		return m.otherwise(mut r)
	}
	if app := foundation.app_from(r) {
		if app.config.app.debug {
			return web.abort_with(400, "The ${m.flag.name()} feature isn't active.")
		}
	}
	return web.abort(400)
}

fn (m RequireFeature[S, V]) resolve_scope(mut r web.Request) !S {
	if !isnil(m.scope) {
		return m.scope(mut r)
	}
	if m.flag.is_global() {
		return feature.zero_scope[S]()
	}
	return feature.scope_of_request[S](r) or {
		panic('middleware: RequireFeature(${m.flag.name()}) checks ${typeof[S]().name}, but ${r.method} ${r.path}: ${err.msg()}: set scope to load it, or add authentication middleware for ${typeof[S]().name}')
	}
}
