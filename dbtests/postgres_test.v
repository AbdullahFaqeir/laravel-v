module main

import context
import os
import laravel.db
import laravel.db.postgres
import laravel.schema
import gosuite
import suite

// Set LARAVEL_TEST_POSTGRES_URL to an empty database to run this, such as
// postgres://postgres@127.0.0.1:5432/laravel_test.
fn test_postgres_passes_the_suite() {
	url := os.getenv('LARAVEL_TEST_POSTGRES_URL')
	if url == '' {
		eprintln('skipped: LARAVEL_TEST_POSTGRES_URL is not set')
		return
	}
	database := db.open(
		drivers:     [postgres.driver]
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
			drivers:     [postgres.driver]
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
