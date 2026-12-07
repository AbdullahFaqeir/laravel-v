module main

import laravel.db
import laravel.laraveltest
import laravel.model
import models
import tests

fn test_the_migrations_build_the_users_table() {
	client := tests.new(laraveltest.Setup{})

	client.assert_database_count('users', 0)
}

fn test_the_seeders_create_a_test_user() {
	client := tests.new(laraveltest.Setup{})

	client.seed().seed()

	client.assert_database_count('users', 1)
	user := db.table('users').where_eq('email', 'test@example.com').first[models.User](client.context())!
	assert user.name == 'Test User'
	assert user.created_at != none
}

// Note is a model of this module whose relationship reaches a model of
// another, as an application's models often do.
struct Note {
	id      i64
	user_id i64
	user    ?&models.User @[laravel.model.BelongsTo]
}

fn test_a_relationship_may_reach_a_model_of_another_module() {
	client := tests.new(laraveltest.Setup{})

	// There is no notes table: what matters is that the query compiles and
	// runs, which it didn't before for a relationship to another module.
	model.query[Note]().with(['user']).get(client.context()) or {
		assert err.msg().contains('notes')
		return
	}
	assert false
}
