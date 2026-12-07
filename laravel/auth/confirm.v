module auth

import time
import laravel.config
import laravel.date
import laravel.session
import laravel.urls
import laravel.web

// password_confirmed_key is the session key that holds when the user last
// confirmed their password, in Unix seconds, as PHP Laravel's.
pub const password_confirmed_key = 'auth.password_confirmed_at'

// RequirePassword asks the user to confirm their password again before a
// sensitive page, such as one that deletes the account, when they haven't
// for a while, as PHP Laravel's middleware does: a JSON request gets a 423,
// and a page redirects to the confirmation route (password.confirm), which
// returns to the page once the password is confirmed.
//
//	route.middleware(auth.RequirePassword{}).delete('/settings/profile', profile.destroy)
pub struct RequirePassword {
pub:
	// route names the confirmation page; password.confirm when empty.
	route string
	// timeout is how long a confirmation counts for; AUTH_PASSWORD_TIMEOUT
	// (three hours) when zero.
	timeout time.Duration
}

pub fn (m RequirePassword) handle(mut r web.Request, next web.Next) web.Response {
	if !m.should_confirm(r) {
		return next(mut r)
	}
	if r.expects_json() {
		return web.json({
			'message': 'Password confirmation required.'
		}).with_status(423)
	}
	remember_intended(r)
	name := if m.route != '' { m.route } else { 'password.confirm' }
	return web.redirect(urls.route(r, name, urls.Params(map[string]string{})) or {
		return web.fail(err)
	})
}

fn (m RequirePassword) should_confirm(r &web.Request) bool {
	timeout := if m.timeout > 0 {
		i64(m.timeout / time.second)
	} else {
		i64(config.from(r).auth.password_timeout)
	}
	mut confirmed := i64(0)
	if r.has_session() {
		mut s := r.session()
		confirmed = session.value[i64](mut s, password_confirmed_key) or { 0 }
	}
	return date.now(r).unix() - confirmed > timeout
}

// password_confirmed records that the user confirmed their password now,
// as PHP Laravel's session passwordConfirmed: the confirmation page calls
// it once the password checks out.
pub fn password_confirmed(mut r web.Request) {
	mut s := r.session()
	session.put(mut s, password_confirmed_key, date.now(r).unix())
}

// confirm_password checks the logged-in user's password and, when it is
// theirs, records the confirmation and returns true.
pub fn confirm_password(mut r web.Request, password string) bool {
	if !check_password(r, password) {
		return false
	}
	password_confirmed(mut r)
	return true
}
