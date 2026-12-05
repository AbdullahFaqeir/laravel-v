module main

import os
import clientsuite
import laravel.db
import laravel.db.postgres

// Set LARAVEL_TEST_POSTGRES_URL to any database of a server whose user may
// create databases.
fn test_the_test_client_on_postgres() {
	url := os.getenv('LARAVEL_TEST_POSTGRES_URL')
	if url == '' {
		eprintln('skipped: LARAVEL_TEST_POSTGRES_URL is not set')
		return
	}
	clientsuite.run(db.with_database_name(url, 'laravel_app_pg'), postgres.driver)!
	clientsuite.run_seed_once(db.with_database_name(url, 'laravel_seed_pg'), postgres.driver)!
}
