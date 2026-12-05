module auth

import laravel.session
import laravel.urls
import laravel.web

const intended_key = 'url.intended'

// Authenticate lets only logged-in users through.
pub struct Authenticate {}

pub fn (m Authenticate) handle(mut r web.Request, next web.Next) web.Response {
	authenticated(r) or { return web.fail(err) }
	return next(mut r)
}

// RedirectIfAuthenticated sends logged-in users away from guest pages, such
// as the login form: to the dashboard or home route, or to the root.
pub struct RedirectIfAuthenticated {}

pub fn (m RedirectIfAuthenticated) handle(mut r web.Request, next web.Next) web.Response {
	if !check(r) {
		return next(mut r)
	}
	if urls.has(r, 'dashboard') {
		return web.redirect_route('dashboard', urls.Params(map[string]string{}))
	}
	if urls.has(r, 'home') {
		return web.redirect_route('home', urls.Params(map[string]string{}))
	}
	return web.redirect(urls.to(r, '/'))
}

// RequireVerifiedEmail lets only users with a verified email through.
pub struct RequireVerifiedEmail {}

pub fn (m RequireVerifiedEmail) handle(mut r web.Request, next web.Next) web.Response {
	verified, logged_in := current_of(r).email_verified()
	if !logged_in {
		return web.fail(Unauthenticated{})
	}
	if verified {
		return next(mut r)
	}
	if r.expects_json() || !urls.has(r, 'verification.notice') {
		return web.fail(web.HttpError{
			status:  403
			message: 'Your email address is not verified.'
		})
	}
	remember_intended(r)
	return web.redirect_route('verification.notice', urls.Params(map[string]string{}))
}

// Via is a request guard: find returns the request's user, such as one
// found by an API token, and false for a guest.
pub struct Via[U] {
	find fn (r &web.Request) !(U, bool) = unsafe { nil }
}

// via returns a request guard that finds the user with find.
pub fn via[U](find fn (r &web.Request) !(U, bool)) Via[U] {
	return Via[U]{find}
}

pub fn (m Via[U]) handle(mut r web.Request, next web.Next) web.Response {
	mut u := U{}
	if acting := acting_as[U](r) {
		u = acting
	} else {
		found, ok := m.find(r) or { return web.fail(err) }
		if !ok {
			return web.fail(Unauthenticated{})
		}
		u = found
	}
	if found := find(r) {
		mut c := found
		if mut c is Guard[U] {
			if c.sess != unsafe { nil } {
				c.set(u)
				return next(mut r)
			}
		}
	}
	r.ctx = with_current(r.ctx, Current(&Guard[U]{
		user: ?U(u)
	}))
	return next(mut r)
}

// redirect_intended redirects to the page a guest wanted before logging
// in, or to fallback.
pub fn redirect_intended(fallback string) web.Response {
	return with_intended(web.redirect(fallback))
}

// redirect_intended_route redirects to the page a guest wanted before
// logging in, or to a named route.
pub fn redirect_intended_route(name string, params urls.Params) web.Response {
	return with_intended(web.redirect_route(name, params))
}

fn with_intended(res web.Response) web.Response {
	return res.then(fn (mut r web.Request, mut res web.Response) ! {
		if !r.has_session() {
			return
		}
		mut s := r.session()
		intended := session_pull_string(mut s, intended_key)
		if intended != '' {
			res.header.set_custom('Location', intended)!
		}
	})
}

fn remember_intended(r &web.Request) {
	if r.method == 'GET' && r.has_session() {
		mut s := r.session()
		session_put_string(mut s, intended_key, r.full_url())
	}
}


fn session_pull_string(mut s session.Session, key string) string {
	return session.pull[string](mut s, key) or { '' }
}

fn session_put_string(mut s session.Session, key string, value string) {
	session.put(mut s, key, value)
}
