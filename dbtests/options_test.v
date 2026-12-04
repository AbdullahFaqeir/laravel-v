module main

import context
import os
import laravel.db
import laravel.db.mysql
import laravel.db.postgres
import laravel.db.sqlite

fn open_with(url string, driver db.Driver, init []string) !context.Context {
	database := db.open(
		drivers:     [driver]
		connections: {
			'default': db.Connection{
				url:  url
				init: init
			}
		}
	)!
	mut bg := context.background()
	return db.with_database(bg, database)
}

fn test_postgres_sessions_are_in_utc_unless_the_url_says_otherwise() {
	url := os.getenv('LARAVEL_TEST_POSTGRES_URL')
	if url == '' {
		eprintln('skipped: LARAVEL_TEST_POSTGRES_URL is not set')
		return
	}
	utc := open_with(url, postgres.driver, [])!
	assert db.select_one[string](utc, "select current_setting('TimeZone')")! == 'UTC'
	tokyo := open_with(url + '?timezone=Asia%2FTokyo&connect_timeout=5', postgres.driver,
		[])!
	assert db.select_one[string](tokyo, "select current_setting('TimeZone')")! == 'Asia/Tokyo'
	// each new connection runs the init statements
	searching := open_with(url, postgres.driver, ['set search_path to app, public'])!
	assert db.select_one[string](searching, "select current_setting('search_path')")! == 'app, public'
	// a parameter the client library doesn't know is an error, not ignored
	db.select_one[i64](open_with(url + '?no_such_option=1', postgres.driver, [])!, 'select 1') or {
		assert db.failure_of(err) == .connection_failure
		return
	}
	assert false
}

fn check_server_options(variable string) ! {
	url := os.getenv(variable)
	if url == '' {
		eprintln('skipped: ${variable} is not set')
		return
	}
	utc := open_with(url, mysql.driver, [])!
	assert db.select_one[string](utc, 'select @@session.time_zone')! == '+00:00'
	// an update counts the rows it matches, not only the rows it changes
	db.exec(utc, 'drop table if exists option_rows')!
	db.exec(utc, 'create table option_rows (id int primary key, n int not null)')!
	db.exec(utc, 'insert into option_rows (id, n) values (1, 5)')!
	assert db.exec(utc, 'update option_rows set n = 5 where id = 1')!.rows_affected == 1
	db.exec(utc, 'drop table option_rows')!
	// the URL sets the zone, a timeout, and any session variable
	cairo := open_with(url + '?time_zone=%27%2B02%3A00%27&timeout=5s&sql_mode=%27ANSI_QUOTES%27',
		mysql.driver, [])!
	assert db.select_one[string](cairo, 'select @@session.time_zone')! == '+02:00'
	assert db.select_one[string](cairo, 'select @@session.sql_mode')! == 'ANSI_QUOTES'
	db.select_one[i64](open_with(url + '?tls=maybe', mysql.driver, [])!, 'select 1') or {
		assert err.msg().contains('tls is true, false, skip-verify or preferred')
		return
	}
	assert false
}

fn test_mysql_sessions_and_url_options() {
	check_server_options('LARAVEL_TEST_MYSQL_URL')!
}

fn test_mariadb_sessions_and_url_options() {
	check_server_options('LARAVEL_TEST_MARIADB_URL')!
}

fn test_a_server_that_is_not_there_is_a_connection_failure_at_the_first_query() {
	// Opening connects to nothing, so an application starts without its database.
	gone := open_with('postgres://postgres@127.0.0.1:1/laravel?connect_timeout=2', postgres.driver,
		[])!
	db.select_one[i64](gone, 'select 1') or {
		assert db.failure_of(err) == .connection_failure
	}
	away := open_with('mysql://root@127.0.0.1:1/laravel?timeout=2s', mysql.driver, [])!
	db.select_one[i64](away, 'select 1') or { assert db.failure_of(err) == .connection_failure }
	// SQLite makes the file, but not its directory
	nowhere := open_with('sqlite:/no/such/directory/app.sqlite', sqlite.driver, [])!
	db.select_one[i64](nowhere, 'select 1') or {
		assert db.failure_of(err) == .connection_failure
		return
	}
	assert false
}

fn test_a_missing_database_is_its_own_kind_of_failure() {
	for variable, driver in {
		'LARAVEL_TEST_POSTGRES_URL': postgres.driver
		'LARAVEL_TEST_MYSQL_URL':    mysql.driver
		'LARAVEL_TEST_MARIADB_URL':  mysql.driver
	} {
		url := os.getenv(variable)
		if url == '' {
			continue
		}
		missing := open_with(db.with_database_name(url, 'laravel_no_such_database'), driver,
			[])!
		db.select_one[i64](missing, 'select 1') or {
			assert db.failure_of(err) == .missing_database, '${variable}: ${err.msg()}'
			continue
		}
		assert false, '${variable}: the query should have failed'
	}
}
