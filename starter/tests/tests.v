// Module tests builds the application for feature tests.
module tests

import laravel.laraveltest
import bootstrap

// new builds a fresh application for one test, with testing settings that
// override .env.testing (or .env), and a database of its own in memory,
// built by your migrations.
pub fn new(setup laraveltest.Setup) &laraveltest.Client {
	mut env := {
		'APP_ENV':   'testing'
		'APP_DEBUG': 'true'
	}
	for k, v in setup.env {
		env[k] = v
	}
	return laraveltest.new(bootstrap.options(), env: env, refresh_database: true)
}
