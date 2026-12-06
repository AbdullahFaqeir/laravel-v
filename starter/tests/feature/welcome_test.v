module main

import laravel
import laravel.laraveltest
import tests

fn test_the_welcome_page_renders() {
	client := tests.new(laraveltest.Setup{})

	client.get('/').assert_ok().assert_inertia('Welcome').assert_prop('laravelVersion', laravel.version)
}

fn test_the_application_is_up() {
	client := tests.new(laraveltest.Setup{})

	client.get('/up').assert_ok().assert_see('Application up')
}

fn test_unknown_pages_are_not_found() {
	client := tests.new(laraveltest.Setup{})

	client.get('/nope').assert_not_found().assert_inertia('Error').assert_prop('error.status',
		404).assert_prop('error.message', 'Not Found')
}

fn test_the_inspire_command_prints_a_quote() {
	client := tests.new(laraveltest.Setup{})

	client.command('inspire').assert_successful().assert_output_contains(' - ')
}

fn test_the_inspire_command_is_scheduled_hourly() {
	client := tests.new(laraveltest.Setup{})

	client.command('schedule:list').assert_successful().assert_output_contains('inspire  0 * * * *')
}
