// Module auth logs users in and out, as the Go port's auth package: a
// session guard (auth.Session[User] in the web group, after StartSession)
// keeps the logged-in user's ID in the session, with a remember-me cookie;
// a request guard (auth.via) finds the user from the request.
module auth

import context
import laravel.foundation
import laravel.urls
import laravel.web

// Current is a request's authentication, of whatever user type.
interface Current {
	user_id() string
	user_ref() foundation.UserRef
	email_verified() (bool, bool)
mut:
	attempt(ctx context.Context, login string, password string, remember bool) !
	logout(ctx context.Context) !
	update_password(ctx context.Context, password string) !
	check_password(password string) bool
}

const guard_key = 'laravel.auth.guard'

@[heap]
struct GuardBox {
mut:
	current Current
}

fn with_current(ctx context.Context, c Current) context.Context {
	with_guard := context.with_value(ctx, guard_key, context.Any(&GuardBox{c}))
	return foundation.with_user_source(with_guard, fn [c] () foundation.UserRef {
		return c.user_ref()
	})
}

fn find(ctx context.Context) ?Current {
	v := ctx.value(guard_key) or { return none }
	if v is &GuardBox {
		return v.current
	}
	return none
}

const no_user_outside_requests = 'a queued job, a command, and a scheduled task have no logged-in user, so pass one with auth.with_user(ctx, user)'

fn current_of(ctx context.Context) Current {
	return find(ctx) or {
		panic('auth: ctx has no authentication: on a route, append auth.Session to the web middleware group, after StartSession, or protect the route with auth.via; ' +
			no_user_outside_requests)
	}
}

fn guard_of[U](ctx context.Context) &Guard[U] {
	c := find(ctx) or {
		panic('auth: ctx has no authentication for ${typeof[U]().name}: on a route, append auth.Session[${typeof[U]().name}]{} to the web middleware group, after StartSession, or protect the route with auth.via; ${no_user_outside_requests}')
	}
	if c is Guard[U] {
		return c
	}
	panic('auth: this route\'s authentication logs in another type, not ${typeof[U]().name}')
}

// user returns a copy of the logged-in user, or none for a guest. It
// panics when the route has no authentication for U.
pub fn user[U](ctx context.Context) ?U {
	mut g := guard_of[U](ctx)
	return g.current_user()
}

// check reports whether a user is logged in.
pub fn check(ctx context.Context) bool {
	return current_of(ctx).user_id() != ''
}

// id returns the logged-in user's ID, or '' for a guest or a context
// without authentication.
pub fn id(ctx context.Context) string {
	c := find(ctx) or { return '' }
	return c.user_id()
}

// authenticated fails with Unauthenticated for a guest.
pub fn authenticated(ctx context.Context) ! {
	if !check(ctx) {
		return Unauthenticated{}
	}
}

// Unauthenticated is a guest where a user must be logged in: a 401, which
// sends a browser to the login route when there is one.
pub struct Unauthenticated {
	Error
}

pub fn (e Unauthenticated) msg() string {
	return 'Unauthenticated.'
}

pub fn (e Unauthenticated) code() int {
	return 401
}

pub fn (e Unauthenticated) respond(r &web.Request) ?web.Response {
	if r.expects_json() || !urls.has(r, 'login') {
		return none
	}
	remember_intended(r)
	return web.redirect_route('login', urls.Params(map[string]string{}))
}

// with_user returns a copy of ctx whose logged-in user is user, for a
// job, command or test.
pub fn with_user[U](ctx context.Context, u U) context.Context {
	return with_current(ctx, Current(&Guard[U]{
		user:   ?U(u)
		acting: true
	}))
}

fn acting_as[U](ctx context.Context) ?U {
	mut c := find(ctx) or { return none }
	if mut c is Guard[U] {
		if c.acting {
			return c.current_user()
		}
	}
	return none
}
