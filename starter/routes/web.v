module routes

import laravel.auth
import laravel.config
import laravel.middleware
import laravel.routing
import laravel.web
import handlers.accounts
import handlers.dashboard
import handlers.settings
import handlers.welcome

pub fn web_routes(mut route routing.Router, _ &config.Config) {
	route.get('/', welcome.show).name('home')

	// Guests log in, register and reset their passwords.
	mut guests := route.middleware(web.Middleware(auth.RedirectIfAuthenticated{}))
	guests.get('/login', accounts.show_login).name('login')
	guests.post('/login', accounts.login)
	guests.get('/register', accounts.show_register).name('register')
	guests.post('/register', accounts.register)
	guests.get('/forgot-password', accounts.show_forgot_password).name('password.request')
	guests.post('/forgot-password', accounts.send_reset_link).name('password.email')
	guests.get('/reset-password/{token}', accounts.show_reset_password).name('password.reset')
	guests.post('/reset-password', accounts.reset_password).name('password.store')

	// Users log out and verify their email addresses.
	mut users := route.middleware(web.Middleware(auth.Authenticate{}))
	users.post('/logout', accounts.logout).name('logout')
	users.get('/verify-email', accounts.show_verify_email).name('verification.notice')
	mut limited := users.middleware(web.Middleware(middleware.throttle_per_minute(6)))
	limited.get('/verify-email/{id}/{hash}', accounts.verify_email).name('verification.verify')
	limited.post('/email/verification-notification', accounts.resend_verification).name('verification.send')

	users.get('/confirm-password', accounts.show_confirm_password).name('password.confirm')
	mut confirming := users.middleware(web.Middleware(middleware.throttle_per_minute(6)))
	confirming.post('/confirm-password', accounts.confirm_password)

	// Users who verified their email address see the dashboard.
	mut verified := users.middleware(web.Middleware(auth.RequireVerifiedEmail{}))
	verified.get('/dashboard', dashboard.show).name('dashboard')

	// Users change their profile, password and appearance.
	users.redirect('/settings', '/settings/profile')
	users.get('/settings/profile', settings.show_profile).name('profile.edit')
	users.patch('/settings/profile', settings.update_profile).name('profile.update')
	users.delete('/settings/profile', settings.destroy_profile).name('profile.destroy')
	users.get('/settings/password', settings.show_password).name('password.edit')
	mut changing := users.middleware(web.Middleware(middleware.throttle_per_minute(6)))
	changing.put('/settings/password', settings.update_password).name('password.update')
	users.get('/settings/appearance', settings.show_appearance).name('appearance')

	route.fallback(fn (mut _ web.Request) web.Response {
		return web.abort(404)
	})
}
