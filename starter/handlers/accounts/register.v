module accounts

import laravel.auth
import laravel.hash
import laravel.inertia
import laravel.model
import laravel.validation
import laravel.validation.rule
import laravel.web
import models

struct RegisterForm {
	name     string
	email    string
	password string
}

fn (f &RegisterForm) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.name, rule.required, rule.max(255)), rule.field(&f.email,
		rule.required, rule.lowercase, rule.email, rule.max(255), rule.unique('users', 'email')),
		rule.field(&f.password, rule.required, rule.confirmed, rule.password))
}

// show_register renders the registration page.
pub fn show_register(mut r web.Request) web.Response {
	return inertia.render('auth/Register')
}

// register creates the user's account, logs them in and sends them a link
// to verify their email address.
pub fn register(mut r web.Request) web.Response {
	form := r.validate[RegisterForm]() or { return web.fail(err) }
	mut user := models.User{
		name:     form.name
		email:    form.email
		password: hash.make(r, form.password) or { return web.fail(err) }
	}
	model.create(r, mut user) or { return web.fail(err) }
	auth.send_verification_link(r, user) or { return web.fail(err) }
	auth.login(mut r, user, false) or { return web.fail(err) }
	return web.redirect_route('dashboard', {})
}
