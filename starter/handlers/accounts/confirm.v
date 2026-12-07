module accounts

import laravel.auth
import laravel.inertia
import laravel.validation
import laravel.validation.rule
import laravel.web

// show_confirm_password renders the page that asks for the password again
// before a sensitive page.
pub fn show_confirm_password(mut r web.Request) web.Response {
	return inertia.render('auth/ConfirmPassword')
}

struct ConfirmPasswordForm {
	password string
}

fn (f &ConfirmPasswordForm) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.password, rule.required))
}

// confirm_password checks the password and returns the user to the page
// they wanted, or the dashboard.
pub fn confirm_password(mut r web.Request) web.Response {
	form := r.validate[ConfirmPasswordForm]() or { return web.fail(err) }
	if !auth.confirm_password(mut r, form.password) {
		return web.invalid('password', 'The provided password is incorrect.')
	}
	return auth.redirect_intended_route('dashboard', {})
}
