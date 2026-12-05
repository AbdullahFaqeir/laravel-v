module main

import os
import clientsuite
import laravel.db
import laravel.db.mysql

// Set LARAVEL_TEST_MYSQL_URL or LARAVEL_TEST_MARIADB_URL to any database
// of a server whose user may create databases.
fn test_the_test_client_on_mysql() {
	url := os.getenv('LARAVEL_TEST_MYSQL_URL')
	if url == '' {
		eprintln('skipped: LARAVEL_TEST_MYSQL_URL is not set')
		return
	}
	clientsuite.run(db.with_database_name(url, 'laravel_app_my'), mysql.driver)!
	clientsuite.run_seed_once(db.with_database_name(url, 'laravel_seed_my'), mysql.driver)!
}

fn test_the_test_client_on_mariadb() {
	url := os.getenv('LARAVEL_TEST_MARIADB_URL')
	if url == '' {
		eprintln('skipped: LARAVEL_TEST_MARIADB_URL is not set')
		return
	}
	clientsuite.run(db.with_database_name(url, 'laravel_app_ma'), mysql.driver)!
	clientsuite.run_seed_once(db.with_database_name(url, 'laravel_seed_ma'), mysql.driver)!
}
