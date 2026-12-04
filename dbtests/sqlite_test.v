module main

import context
import os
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

fn memory(digits int) !context.Context {
	database := db.open(
		drivers:     [sqlite.driver]
		connections: {
			'default': db.Connection{
				url:            'sqlite::memory:'
				time_precision: digits
			}
		}
	)!
	mut bg := context.background()
	return db.with_database(bg, database)
}

fn test_sqlite_passes_the_go_ports_schema_tests() {
	gosuite.run_inspection(memory(6)!)!
	for digits in [6, 3, 0] {
		gosuite.run_time_precision(memory(digits)!, digits)!
	}
	dir := os.join_path(os.vtmp_dir(), 'laravel_schema_${os.getpid()}')
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	gosuite.run_sqlite_schema(fn [dir] (file bool) !context.Context {
		if !file {
			return memory(6)
		}
		path := os.join_path(dir, 'db_${os.ls(dir)!.len}.sqlite')
		database := db.open(
			drivers:     [sqlite.driver]
			connections: {
				'default': db.Connection{
					url: 'sqlite:' + path
				}
			}
		)!
		mut bg := context.background()
		return db.with_database(bg, database)
	})!
}

fn test_a_time_precision_outside_0_to_6_is_refused() {
	db.open(
		drivers:     [sqlite.driver]
		connections: {
			'default': db.Connection{
				url:            'sqlite::memory:'
				time_precision: 7
			}
		}
	) or {
		assert err.msg().contains('from 0 to 6')
		return
	}
	assert false, 'a precision of 7 digits opened'
}
