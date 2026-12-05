module accounts

import laravel.auth
import laravel.inertia
import laravel.validation
import laravel.validation.rule
import laravel.web
import models

struct ForgotPasswordForm {
	email string
}

fn (f &ForgotPasswordForm) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.email, rule.required, rule.email))
}

// show_forgot_password renders the page that asks for a reset link.
pub fn show_forgot_password(mut r web.Request) web.Response {
	return inertia.render('auth/ForgotPassword')
}

// send_reset_link emails a link to reset the password, when the email has
// an account; the answer is the same either way.
pub fn send_reset_link(mut r web.Request) web.Response {
	form := r.validate[ForgotPasswordForm]() or { return web.fail(err) }
	auth.send_reset_link[models.User](mut r, form.email) or { return web.fail(err) }
	return web.back().with('status', 'A reset link will be sent if the account exists.')
}

struct ResetPasswordForm {
	token    string
	email    string
	password string
}

fn (f &ResetPasswordForm) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.token, rule.required), rule.field(&f.email,
		rule.required, rule.email), rule.field(&f.password, rule.required, rule.confirmed,
		rule.password))
}

// show_reset_password renders the form of a reset link.
pub fn show_reset_password(mut r web.Request) web.Response {
	return inertia.render('auth/ResetPassword', {
		'token': inertia.Value(r.path_value('token'))
		'email': inertia.Value(r.query_value('email'))
	})
}

// reset_password sets the new password and sends the user to log in.
pub fn reset_password(mut r web.Request) web.Response {
	form := r.validate[ResetPasswordForm]() or { return web.fail(err) }
	auth.reset_password[models.User](mut r, form.email, form.token, form.password) or {
		return web.fail(err)
	}
	return web.redirect_route('login', {}).with('status', 'Your password has been reset.')
}
