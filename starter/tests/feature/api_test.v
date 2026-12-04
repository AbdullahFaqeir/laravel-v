module main

import laravel
import laravel.laraveltest
import tests

fn test_the_api_reports_laravels_version() {
	client := tests.new(laraveltest.Setup{})

	client.get_json('/api/version').assert_ok().assert_json({
		'laravel': laravel.version
	})
}
