// Module settings holds the pages where users change their profile, their
// password and the look of the application, and delete their account, as
// Laravel's React starter kit does.
module settings

import laravel.auth
import laravel.inertia
import laravel.model
import laravel.validation
import laravel.validation.rule
import laravel.web
import models

// show_profile renders the profile page.
pub fn show_profile(mut r web.Request) web.Response {
	user := auth.user[models.User](r) or { return web.fail(auth.Unauthenticated{}) }
	return inertia.render('settings/Profile', {
		'mustVerifyEmail': inertia.Value(true)
		'verified':        inertia.Value(user.email_verified_at != none)
	})
}

struct ProfileForm {
	name  string
	email string
mut:
	id i64 @[skip]
}

fn (f &ProfileForm) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.name, rule.required, rule.max(255)), rule.field(&f.email,
		rule.required, rule.lowercase, rule.email, rule.max(255), rule.unique('users', 'email').ignore(f.id)))
}

// update_profile saves the user's name and email address. A new address
// needs verifying again.
pub fn update_profile(mut r web.Request) web.Response {
	mut user := auth.user[models.User](r) or { return web.fail(auth.Unauthenticated{}) }
	mut form := ProfileForm{
		id: user.id
	}
	r.validate_into(mut form) or { return web.fail(err) }
	changed := form.email != user.email
	user.name = form.name
	user.email = form.email
	if changed {
		user.email_verified_at = none
	}
	model.save(r, mut user) or { return web.fail(err) }
	if changed {
		auth.send_verification_link(r, user) or { return web.fail(err) }
	}
	return web.redirect_route('profile.edit', {}).with('status', 'Profile updated.')
}

struct DeleteAccountForm {
	password string
}

fn (f &DeleteAccountForm) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.password, rule.required, auth.current_password))
}

// destroy_profile deletes the account once the user gives their password,
// and logs them out.
pub fn destroy_profile(mut r web.Request) web.Response {
	user := auth.user[models.User](r) or { return web.fail(auth.Unauthenticated{}) }
	r.validate[DeleteAccountForm]() or { return web.fail(err) }
	auth.logout(mut r) or { return web.fail(err) }
	model.delete(r, user) or { return web.fail(err) }
	return web.redirect('/')
}

// show_password renders the password page.
pub fn show_password(mut r web.Request) web.Response {
	return inertia.render('settings/Password')
}

struct PasswordForm {
	current_password string
	password         string
}

fn (f &PasswordForm) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.current_password, rule.required, auth.current_password),
		rule.field(&f.password, rule.required, rule.confirmed, rule.password))
}

// update_password sets a new password, which ends the user's other
// sessions.
pub fn update_password(mut r web.Request) web.Response {
	form := r.validate[PasswordForm]() or { return web.fail(err) }
	auth.update_password(mut r, form.password) or { return web.fail(err) }
	return web.back().with('status', 'Password updated.')
}

// show_appearance renders the page that picks a light or dark look.
pub fn show_appearance(mut r web.Request) web.Response {
	return inertia.render('settings/Appearance')
}
