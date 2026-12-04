module main

import laravel.db
import laravel.laraveltest
import models
import tests

fn test_the_migrations_build_the_users_table() {
	client := tests.new(laraveltest.Setup{})

	client.assert_database_count('users', 0)
}

fn test_the_seeders_create_a_test_user() {
	client := tests.new(laraveltest.Setup{})

	client.seed('').seed('')

	client.assert_database_count('users', 1)
	user := db.table('users').where_eq('email', 'test@example.com').first[models.User](client.context())!
	assert user.name == 'Test User'
	assert user.created_at != none
}
