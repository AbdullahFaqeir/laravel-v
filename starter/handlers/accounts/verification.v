module accounts

import laravel.auth
import laravel.inertia
import laravel.urls
import laravel.web
import models

// show_verify_email asks the user to verify their email address, or sends
// one who has to the dashboard.
pub fn show_verify_email(mut r web.Request) web.Response {
	user := auth.user[models.User](r) or { return web.fail(auth.Unauthenticated{}) }
	if user.email_verified_at != none {
		return auth.redirect_intended_route('dashboard', {})
	}
	return inertia.render('auth/VerifyEmail')
}

// verify_email marks the email as verified from the emailed link.
pub fn verify_email(mut r web.Request) web.Response {
	auth.verify_email[models.User](mut r) or { return web.fail(err) }
	dashboard := urls.route(r, 'dashboard', {}) or { return web.fail(err) }
	return auth.redirect_intended(dashboard + '?verified=1')
}

// resend_verification emails a new verification link.
pub fn resend_verification(mut r web.Request) web.Response {
	user := auth.user[models.User](r) or { return web.fail(auth.Unauthenticated{}) }
	if user.email_verified_at != none {
		return auth.redirect_intended_route('dashboard', {})
	}
	auth.send_verification_link(r, user) or { return web.fail(err) }
	return web.back().with('status', 'verification-link-sent')
}
