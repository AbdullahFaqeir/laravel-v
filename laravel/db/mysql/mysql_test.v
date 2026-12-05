module mysql

import laravel.db

// Ported from the Go port's db/mysql/mysql_test.go: an IPv6 host without a
// port dials MySQL's default port on that address.
fn test_an_ipv6_host_without_a_port_dials_the_default_port() {
	settings := parse('mysql://root@[::1]/app?timeout=1s')!
	assert settings.host == '::1'
	// No port dials MySQL's default.
	assert settings.port == 3306
	assert settings.timeout == 1
	// A server needn't listen there: a failed dial is a connection
	// failure, not a URL the driver misread.
	if mut conn := open(db.Options{
		url:    'mysql://root@[::1]/app?timeout=1s'
		scheme: 'mysql'
	})
	{
		conn.close()
	} else {
		assert err is db.DriverError
		if err is db.DriverError {
			assert err.failure in [.connection_failure, .missing_database], err.msg()
		}
	}
}
