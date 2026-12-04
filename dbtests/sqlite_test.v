module main

import context
import laravel.db
import laravel.db.sqlite
import gosuite
import suite

fn test_sqlite_passes_the_suite() {
	database := db.open(
		drivers:     [sqlite.driver]
		connections: {
			'default': db.Connection{
				url: 'sqlite::memory:'
			}
		}
	)!
	mut bg := context.background()
	suite.run(db.with_database(bg, database))!
}

fn test_sqlite_passes_the_go_ports_tests() {
	database := db.open(
		drivers:     [sqlite.driver]
		connections: {
			'default': db.Connection{
				url: 'sqlite::memory:'
			}
		}
	)!
	mut bg := context.background()
	gosuite.run(db.with_database(bg, database))!
}
