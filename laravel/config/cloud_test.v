module config

fn test_laravel_cloud_listens_where_cloud_expects() {
	for name, case in {
		'cloud':                      [{
			'LARAVEL_CLOUD': '1'
			'PORT':          '8080'
		}, {
			'want': '[::]:8080'
		}]
		'cloud with a host':          [{
			'LARAVEL_CLOUD': '1'
			'PORT':          '8080'
			'SERVER_HOST':   '0.0.0.0'
		}, {
			'want': '0.0.0.0:8080'
		}]
		'cloud with a port':          [{
			'LARAVEL_CLOUD': '1'
			'PORT':          '8080'
			'SERVER_PORT':   '9000'
		}, {
			'want': '[::]:9000'
		}]
		'cloud with an invalid PORT': [{
			'LARAVEL_CLOUD': '1'
			'PORT':          'eighty'
		}, {
			'want': '[::]:8000'
		}]
		'PORT outside cloud':         [{
			'PORT': '8080'
		}, {
			'want': '127.0.0.1:8000'
		}]
	} {
		mut env := new_env(case[0])
		server := from_env(mut env).server
		got := if server.host.contains(':') {
			'[${server.host}]:${server.port}'
		} else {
			'${server.host}:${server.port}'
		}
		assert got == case[1]['want'], '${name}: the server listens on ${got}'
		assert env.problems().len == 0, '${name}: ${env.problems()}'
	}
}

fn test_database_url_reads_cloud_credential_spaces_only_on_cloud() {
	url := 'postgresql://app+user:two+words%2Bliteral@db.test/app+name?application_name=test+app@other'
	normalized := 'postgresql://app%20user:two%20words%2Bliteral@db.test/app+name?application_name=test+app@other'
	sqlite := 'sqlite://storage/data+set@old.sqlite'
	no_credentials := 'mysql://db.test/app+name?test=hi+there@other'
	for c in [
		['1', url, normalized],
		['0', url, url],
		['1', sqlite, sqlite],
		['1', no_credentials, no_credentials],
	] {
		mut env := new_env({
			'LARAVEL_CLOUD': c[0]
			'DATABASE_URL':  c[1]
			'DB_WRITE_URL':  url
		})
		database := from_env(mut env).database
		assert database.url == c[2] && database.write_url == url, 'LARAVEL_CLOUD=${c[0]}: ${database.url}, ${database.write_url}'
	}
}
