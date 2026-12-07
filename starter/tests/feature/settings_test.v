// The settings pages and password confirmation, as the Laravel React
// starter kit's ProfileUpdateTest, PasswordUpdateTest and
// PasswordConfirmationTest check them.
module main

import laravel.hash
import laravel.laraveltest
import laravel.model
import database.factories
import tests

fn test_the_profile_page_is_displayed() {
	client := tests.new(laraveltest.Setup{})
	user := client.create(factories.user())

	c := client.acting_as(user)
	c.get('/settings/profile').assert_ok().assert_inertia('settings/Profile')
	c.without_redirects().get('/settings').assert_redirect('/settings/profile')
}

fn test_profile_information_can_be_updated() {
	client := tests.new(laraveltest.Setup{})
	user := client.create(factories.user())

	client.acting_as(user).without_redirects().patch('/settings/profile', {
		'name':  'Test User'
		'email': 'test@example.com'
	}).assert_valid().assert_redirect('/settings/profile')
	fresh := model.fresh(client.context(), user)!
	assert fresh.name == 'Test User'
	assert fresh.email == 'test@example.com'
	assert fresh.email_verified_at == none
}

fn test_the_verification_status_is_unchanged_when_the_email_is_unchanged() {
	client := tests.new(laraveltest.Setup{})
	user := client.create(factories.user())

	client.acting_as(user).without_redirects().patch('/settings/profile', {
		'name':  'Test User'
		'email': user.email
	}).assert_valid().assert_redirect('/settings/profile')
	assert model.fresh(client.context(), user)!.email_verified_at != none
}

fn test_another_users_email_is_taken() {
	client := tests.new(laraveltest.Setup{})
	user := client.create(factories.user())
	other := client.create(factories.user())

	client.acting_as(user).from('/settings/profile').patch('/settings/profile', {
		'name':  'Test User'
		'email': other.email
	}).assert_invalid('email')
}

fn test_the_user_can_delete_their_account() {
	client := tests.new(laraveltest.Setup{})
	user := client.create(factories.user())

	client.acting_as(user).without_redirects().post('/settings/profile', {
		'_method':  'DELETE'
		'password': 'password'
	}).assert_valid().assert_redirect('/')
	client.assert_model_missing(user)
}

fn test_the_correct_password_must_be_given_to_delete_the_account() {
	client := tests.new(laraveltest.Setup{})
	user := client.create(factories.user())

	client.acting_as(user).from('/settings/profile').without_redirects().post('/settings/profile', {
		'_method':  'DELETE'
		'password': 'wrong-password'
	}).assert_invalid('password').assert_redirect('/settings/profile')
	assert model.fresh(client.context(), user)!.id == user.id
}

fn test_the_password_page_is_displayed() {
	client := tests.new(laraveltest.Setup{})
	user := client.create(factories.user())

	client.acting_as(user).get('/settings/password').assert_ok().assert_inertia('settings/Password')
}

fn test_the_password_can_be_updated() {
	client := tests.new(laraveltest.Setup{})
	user := client.create(factories.user())

	client.acting_as(user).from('/settings/password').without_redirects().put('/settings/password', {
		'current_password':      'password'
		'password':              'new-password'
		'password_confirmation': 'new-password'
	}).assert_valid().assert_redirect('/settings/password')
	assert hash.check('new-password', model.fresh(client.context(), user)!.password)
}

fn test_the_current_password_must_be_given_to_update_it() {
	client := tests.new(laraveltest.Setup{})
	user := client.create(factories.user())

	client.acting_as(user).from('/settings/password').without_redirects().put('/settings/password', {
		'current_password':      'wrong-password'
		'password':              'new-password'
		'password_confirmation': 'new-password'
	}).assert_invalid('current_password').assert_redirect('/settings/password')
}

fn test_the_appearance_page_is_displayed() {
	client := tests.new(laraveltest.Setup{})
	user := client.create(factories.user())

	c := client.acting_as(user)
	c.get('/settings/appearance').assert_ok().assert_inertia('settings/Appearance')
	// The root view marks the page dark for a dark appearance cookie.
	c.with_cookie('appearance', 'dark').get('/settings/appearance').assert_see('<html lang="en" class="dark">')
	c.with_cookie('appearance', 'light').get('/settings/appearance').assert_see('<html lang="en" class="">')
}

fn test_the_confirm_password_screen_can_be_rendered() {
	client := tests.new(laraveltest.Setup{})
	user := client.create(factories.user())

	client.acting_as(user).get('/confirm-password').assert_ok().assert_inertia('auth/ConfirmPassword')
}

fn test_the_password_can_be_confirmed() {
	client := tests.new(laraveltest.Setup{})
	user := client.create(factories.user())

	client.acting_as(user).without_redirects().post('/confirm-password', {
		'password': 'password'
	}).assert_valid().assert_redirect('/dashboard')
}

fn test_the_password_is_not_confirmed_with_an_invalid_password() {
	client := tests.new(laraveltest.Setup{})
	user := client.create(factories.user())

	client.acting_as(user).from('/confirm-password').without_redirects().post('/confirm-password',
		{
		'password': 'wrong-password'
	}).assert_invalid_message('password', 'The provided password is incorrect.')
}

fn test_guests_are_sent_to_log_in() {
	client := tests.new(laraveltest.Setup{})

	client.get('/settings/profile').assert_redirect('/login')
	client.get('/confirm-password').assert_redirect('/login')
}

