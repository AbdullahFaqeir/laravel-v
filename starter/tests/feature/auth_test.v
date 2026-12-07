// The login, logout, registration, password reset and verification pages,
// as the Laravel starter kits' feature tests check them.
module main

import laravel.auth
import laravel.laraveltest
import laravel.mailtest
import laravel.model
import database.factories
import models
import tests

fn test_the_login_screen_renders() {
	client := tests.new(laraveltest.Setup{})

	client.get('/login').assert_ok().assert_inertia('auth/Login').assert_prop('canResetPassword',
		true)
}

fn test_users_can_authenticate_using_the_login_screen() {
	client := tests.new(laraveltest.Setup{})
	user := client.create(factories.user())

	client.post('/login', {
		'email':    user.email
		'password': 'password'
	}).assert_redirect('/dashboard')
	client.get('/dashboard').assert_ok().assert_inertia('Dashboard').assert_prop('auth.user.email',
		user.email)
}

fn test_users_can_not_authenticate_with_an_invalid_password() {
	client := tests.new(laraveltest.Setup{})
	user := client.create(factories.user())

	client.post('/login', {
		'email':    user.email
		'password': 'wrong-password'
	}).assert_invalid('email')
	client.get('/dashboard').assert_redirect('/login')
}

fn test_logins_are_rate_limited() {
	client := tests.new(laraveltest.Setup{})
	user := client.create(factories.user())

	for _ in 0 .. 5 {
		client.post('/login', {
			'email':    user.email
			'password': 'wrong-password'
		}).assert_invalid_message('email', 'These credentials do not match our records.')
	}
	client.post('/login', {
		'email':    user.email
		'password': 'password'
	}).assert_invalid('email')
	client.get('/dashboard').assert_redirect('/login')
}

fn test_users_can_logout() {
	client := tests.new(laraveltest.Setup{})
	user := client.create(factories.user())
	client.post('/login', {
		'email':    user.email
		'password': 'password'
	}).assert_redirect('/dashboard')

	client.post('/logout', {}).assert_redirect('/')
	client.get('/dashboard').assert_redirect('/login')
}

fn test_logged_in_users_are_sent_away_from_the_login_screen() {
	client := tests.new(laraveltest.Setup{})
	user := client.create(factories.user())

	client.acting_as(user).get('/login').assert_redirect('/dashboard')
}

fn test_the_registration_screen_renders() {
	client := tests.new(laraveltest.Setup{})

	client.get('/register').assert_ok().assert_inertia('auth/Register')
}

fn test_new_users_can_register_and_are_asked_to_verify_their_email() {
	client := tests.new(laraveltest.Setup{})
	fake := mailtest.new(client.context())

	client.post('/register', {
		'name':                  'Test User'
		'email':                 'test@example.com'
		'password':              'password'
		'password_confirmation': 'password'
	}).assert_redirect('/dashboard')
	client.get('/dashboard').assert_redirect('/verify-email')
	client.get('/verify-email').assert_ok().assert_inertia('auth/VerifyEmail')

	sent := fake.queued[auth.VerificationEmail]()
	assert sent.len == 1
	assert sent[0].email.email.to[0].email == 'test@example.com'
	client.assert_database_has('users', {
		'name':  'Test User'
		'email': 'test@example.com'
	})
}

fn test_registration_checks_its_input() {
	client := tests.new(laraveltest.Setup{})
	taken := client.create(factories.user())

	client.post('/register', {
		'name':                  ''
		'email':                 taken.email
		'password':              'short'
		'password_confirmation': 'other'
	}).assert_invalid('name', 'email', 'password')
	client.get('/dashboard').assert_redirect('/login')
}

fn test_the_reset_password_link_screen_renders() {
	client := tests.new(laraveltest.Setup{})

	client.get('/forgot-password').assert_ok().assert_inertia('auth/ForgotPassword')
}

fn test_a_reset_password_link_can_be_requested() {
	client := tests.new(laraveltest.Setup{})
	fake := mailtest.new(client.context())
	user := client.create(factories.user())

	client.get('/forgot-password').assert_ok()
	client.post('/forgot-password', {
		'email': user.email
	}).assert_redirect('/forgot-password').assert_prop('status', 'A reset link will be sent if the account exists.')

	sent := fake.queued[auth.ResetPasswordEmail]()
	assert sent.len == 1
	assert sent[0].email.email.to[0].email == user.email
}

fn test_the_password_can_be_reset_with_a_valid_token() {
	client := tests.new(laraveltest.Setup{})
	fake := mailtest.new(client.context())
	user := client.create(factories.user())
	client.post('/forgot-password', {
		'email': user.email
	})
	link := fake.queued[auth.ResetPasswordEmail]()[0].mailable.url
	path := link.all_after('://').all_after('/')
	token := path.all_after('reset-password/').all_before('?')

	client.get('/' + path).assert_ok().assert_inertia('auth/ResetPassword').assert_prop('token',
		token).assert_prop('email', user.email)
	client.post('/reset-password', {
		'token':                 token
		'email':                 user.email
		'password':              'new-password'
		'password_confirmation': 'new-password'
	}).assert_redirect('/login').assert_prop('status', 'Your password has been reset.')

	client.post('/login', {
		'email':    user.email
		'password': 'new-password'
	}).assert_redirect('/dashboard')
}

fn test_a_used_or_wrong_reset_token_is_refused() {
	client := tests.new(laraveltest.Setup{})
	user := client.create(factories.user())

	client.post('/reset-password', {
		'token':                 'not-the-token'
		'email':                 user.email
		'password':              'new-password'
		'password_confirmation': 'new-password'
	}).assert_invalid_message('email', 'This password reset token is invalid.')
}

fn test_the_email_verification_screen_renders() {
	client := tests.new(laraveltest.Setup{})
	user := client.create(factories.user().state(factories.unverified))

	client.acting_as(user).get('/verify-email').assert_ok().assert_inertia('auth/VerifyEmail')
}

fn test_an_email_can_be_verified() {
	client := tests.new(laraveltest.Setup{})
	fake := mailtest.new(client.context())
	// Without following the redirect, so the dashboard keeps no intended
	// URL and verifying redirects to the dashboard with ?verified=1.
	client.without_redirects().post('/register', {
		'name':                  'Test User'
		'email':                 'test@example.com'
		'password':              'password'
		'password_confirmation': 'password'
	})
	link := fake.queued[auth.VerificationEmail]()[0].mailable.url

	client.get('/' + link.all_after('://').all_after('/')).assert_redirect('/dashboard?verified=1')
	client.get('/dashboard').assert_ok().assert_inertia('Dashboard')
	verified := model.query[models.User]().where('email', '=', 'test@example.com').first(client.context())!
	assert verified.email_verified_at != none
}

fn test_an_email_is_not_verified_with_a_changed_link() {
	client := tests.new(laraveltest.Setup{})
	fake := mailtest.new(client.context())
	client.post('/register', {
		'name':                  'Test User'
		'email':                 'test@example.com'
		'password':              'password'
		'password_confirmation': 'password'
	})
	link := fake.queued[auth.VerificationEmail]()[0].mailable.url
	path := link.all_after('://').all_after('/')
	hash := path.all_after('verify-email/').all_after('/').all_before('?')

	client.get('/' + path.replace(hash, 'wrong-hash')).assert_forbidden()
	client.get('/dashboard').assert_redirect('/verify-email')
}

fn test_a_new_verification_link_can_be_sent() {
	client := tests.new(laraveltest.Setup{})
	fake := mailtest.new(client.context())
	user := client.create(factories.user().state(factories.unverified))
	browser := client.acting_as(user)

	browser.get('/verify-email').assert_ok()
	browser.post('/email/verification-notification', {}).assert_redirect('/verify-email').assert_prop('status',
		'verification-link-sent')
	assert fake.queued[auth.VerificationEmail]().len == 1
}

fn test_verified_users_are_sent_from_the_verification_screen_to_the_dashboard() {
	client := tests.new(laraveltest.Setup{})
	user := client.create(factories.user())

	client.acting_as(user).get('/verify-email').assert_redirect('/dashboard')
}

fn test_guests_are_sent_to_the_login_page_from_the_dashboard() {
	client := tests.new(laraveltest.Setup{})

	client.get('/dashboard').assert_redirect('/login')
}

fn test_verified_users_can_visit_the_dashboard() {
	client := tests.new(laraveltest.Setup{})
	user := client.create(factories.user())

	client.acting_as(user).get('/dashboard').assert_ok().assert_inertia('Dashboard').assert_prop('auth.user.name',
		user.name)
}
