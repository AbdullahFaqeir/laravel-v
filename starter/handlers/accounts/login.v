// Module accounts holds the pages that log users in and out, register
// them, reset their passwords and verify their email addresses, as
// Laravel's starter kits do.
module accounts

import laravel.auth
import laravel.inertia
import laravel.rate
import laravel.validation
import laravel.validation.rule
import laravel.web

// login_limit is how many times an email may fail to log in from one
// address before it waits.
const login_limit = rate.per_minute(5)

struct LoginForm {
	email    string
	password string
	remember bool
}

fn (f &LoginForm) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.email, rule.required, rule.email), rule.field(&f.password,
		rule.required))
}

// show_login renders the login page.
pub fn show_login(mut r web.Request) web.Response {
	return inertia.render('auth/Login', {
		'canResetPassword': inertia.Value(true)
		'canRegister':      inertia.Value(true)
	})
}

// login logs the user in, and sends them to the page they wanted or the
// dashboard. Five failed attempts for one email from one address make it
// wait a minute.
pub fn login(mut r web.Request) web.Response {
	form := r.validate[LoginForm]() or { return web.fail(err) }
	key := 'login:' + form.email.to_lower() + '|' + r.ip
	rate.check(r, key, login_limit) or {
		if err is rate.TooManyAttempts {
			return web.fail(err.on('email', 'Too many login attempts. Please try again in :seconds seconds.'))
		}
		return web.fail(err)
	}
	auth.attempt(mut r, form.email, form.password, form.remember) or {
		rate.hit(r, key, login_limit) or { return web.fail(err) }
		return web.fail(err)
	}
	rate.clear(r, key) or { return web.fail(err) }
	return auth.redirect_intended_route('dashboard', {})
}

// logout logs the user out.
pub fn logout(mut r web.Request) web.Response {
	auth.logout(mut r) or { return web.fail(err) }
	return web.redirect('/')
}
