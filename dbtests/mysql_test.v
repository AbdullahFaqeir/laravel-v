module main

import context
import os
import laravel.db
import laravel.db.mysql
import laravel.schema
import gosuite
import suite

// Set LARAVEL_TEST_MYSQL_URL or LARAVEL_TEST_MARIADB_URL to an empty
// database to run these, such as mysql://root@127.0.0.1:3306/laravel_test
// and mariadb://root@127.0.0.1:3306/laravel_test.
fn run_on(variable string) ! {
	url := os.getenv(variable)
	if url == '' {
		eprintln('skipped: ${variable} is not set')
		return
	}
	database := db.open(
		drivers:     [mysql.driver]
		connections: {
			'default': db.Connection{
				url: url
			}
		}
	)!
	mut bg := context.background()
	ctx := db.with_database(bg, database)
	schema.drop_all_tables(ctx)!
	suite.run(ctx)!
	schema.drop_all_tables(ctx)!
	gosuite.run(ctx)!
	schema.drop_all_tables(ctx)!
	gosuite.run_inspection(ctx)!
	for digits in [6, 3, 0] {
		mut precise := db.open(
			drivers:     [mysql.driver]
			connections: {
				'default': db.Connection{
					url:            url
					time_precision: digits
				}
			}
		)!
		gosuite.run_time_precision(db.with_database(bg, precise), digits)!
		precise.close()
	}
}

fn test_mysql_passes_the_suite() {
	run_on('LARAVEL_TEST_MYSQL_URL')!
}

fn test_mariadb_passes_the_suite() {
	run_on('LARAVEL_TEST_MARIADB_URL')!
}
