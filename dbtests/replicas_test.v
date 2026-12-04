module main

import context
import os
import time
import laravel.db
import laravel.db.mysql
import laravel.db.postgres
import laravel.db.sqlite
import laravel.schema

// These are the Go port's replicas_test.go tests, and its tests of query
// listeners.

const all_drivers = [mysql.driver, postgres.driver, sqlite.driver]

fn connect(conn db.Connection) !context.Context {
	database := db.open(
		drivers:     all_drivers
		connections: {
			'default': conn
		}
	)!
	mut bg := context.background()
	return db.with_database(bg, database)
}

fn prepare_server(url string, name string) ! {
	ctx := connect(db.Connection{ url: url })!
	db.exec(ctx, 'drop table if exists dbtest_servers')!
	db.exec(ctx, 'create table dbtest_servers (name varchar(20))')!
	db.table('dbtest_servers').insert(ctx, {
		'name': name
	})!
}

fn drop_servers(url string) {
	ctx := connect(db.Connection{ url: url }) or { return }
	db.exec(ctx, 'drop table if exists dbtest_servers') or {}
}

// server reports which server answers a select: each one's dbtest_servers
// table holds its own name.
fn server(ctx context.Context) !string {
	names := db.table('dbtest_servers').pluck[string](ctx, 'name')!
	if names.len == 0 {
		return error('dbtest_servers is empty')
	}
	return names[0]
}

fn host(url string) string {
	return url.all_after('://').all_before('/').all_after_last('@')
}

// replicated opens a connection whose writer is the MySQL server and whose
// read replica is the MariaDB server.
fn replicated(sticky db.Sticky) ?context.Context {
	writer_url := os.getenv('LARAVEL_TEST_MYSQL_URL')
	reader_url := os.getenv('LARAVEL_TEST_MARIADB_URL')
	if writer_url == '' || reader_url == '' {
		eprintln('skipped: LARAVEL_TEST_MYSQL_URL and LARAVEL_TEST_MARIADB_URL name the writer and the replica')
		return none
	}
	prepare_server(writer_url, 'writer') or { panic(err) }
	prepare_server(reader_url, 'replica') or { panic(err) }
	return connect(db.Connection{
		url:        writer_url
		read_hosts: [host(reader_url)]
		sticky:     sticky
	}) or { panic(err) }
}

fn test_reads_go_to_the_replica_and_writes_to_the_writer() {
	conn := replicated(.never) or { return }
	defer {
		drop_servers(os.getenv('LARAVEL_TEST_MYSQL_URL'))
		drop_servers(os.getenv('LARAVEL_TEST_MARIADB_URL'))
	}
	ctx := db.track_writes(conn)

	assert server(ctx)! == 'replica'
	db.table('dbtest_servers').update(ctx, {
		'name': 'written'
	})!
	assert server(ctx)! == 'replica', 'with never sticky, a select after a write left the replica'
	assert server(db.writer(ctx))! == 'written'

	db.transaction(ctx, fn (tx context.Context) ! {
		assert server(tx)! == 'written', "a select in a transaction didn't read the writer's row"
	})!

	servers := db.table('dbtest_servers')
	locks := {
		'lock_for_update': servers.lock_for_update()
		'shared_lock':     servers.shared_lock()
		'skip_locked':     servers.skip_locked()
		'no_wait':         servers.shared_lock().no_wait()
	}
	for name, locked in locks {
		assert locked.pluck[string](ctx, 'name')! == ['written'], '${name} outside a transaction left the writer'
		assert locked.max[string](ctx, 'name')! == 'written', '${name} max outside a transaction left the writer'
	}
	// A with clause may write, so it runs on the writer.
	assert db.select_one[string](ctx, 'with servers as (select name from dbtest_servers) select name from servers')! == 'written'

	assert server(db.read_from_writer(conn))! == 'written'
}

fn test_sticky_reads_use_the_writer_after_a_write_in_the_same_context() {
	conn := replicated(.after_writes) or { return }
	defer {
		drop_servers(os.getenv('LARAVEL_TEST_MYSQL_URL'))
		drop_servers(os.getenv('LARAVEL_TEST_MARIADB_URL'))
	}
	request := db.track_writes(conn)
	other := db.track_writes(conn)

	assert server(request)! == 'replica', 'before a write, a select left the replica'
	db.table('dbtest_servers').update(request, {
		'name': 'written'
	})!
	assert server(request)! == 'written', "after a write, a select didn't read the writer's row"
	assert server(other)! == 'replica', "another request's select left the replica"
	assert server(conn)! == 'replica', 'a select without a tracked context left the replica'

	transaction := db.track_writes(conn)
	db.transaction(transaction, fn (tx context.Context) ! {})!
	assert server(transaction)! == 'written', "after a transaction, a select didn't read the writer's row"
}

// endpoints returns the URLs of three databases on a server: base, writer
// and replica. Each one's dbtest_servers table holds its own name.
fn endpoints(variable string) ?map[string]string {
	url := os.getenv(variable)
	if url == '' {
		eprintln('skipped: ${variable} is not set')
		return none
	}
	mut urls := map[string]string{}
	for name in ['base', 'writer', 'replica'] {
		endpoint := db.with_database_name(url, 'dbtest_' + name)
		urls[name] = endpoint
		prepare_server(endpoint, name) or {
			if db.failure_of(err) != .missing_database {
				panic(err)
			}
			db.create_database(endpoint, all_drivers) or { panic(err) }
			prepare_server(endpoint, name) or { panic(err) }
		}
	}
	return urls
}

struct ServerRow {
	name string
}

fn write_url_takes_writes(variable string) ! {
	urls := endpoints(variable) or { return }
	conn := connect(db.Connection{
		url:        urls['base']
		write_url:  urls['writer']
		read_hosts: [host(urls['base'])]
	})!
	ctx := db.track_writes(conn)

	assert server(ctx)! == 'base', "a host replica didn't read the base URL's database"
	assert server(db.writer(ctx))! == 'writer', "the writer isn't the write URL's database"
	db.transaction(ctx, fn (tx context.Context) ! {
		assert server(tx)! == 'writer', "a transaction didn't read the write URL's database"
	})!

	sticky := db.track_writes(conn)
	db.table('dbtest_servers').update(sticky, {
		'name': 'written'
	})!
	assert server(sticky)! == 'written', "a sticky read after a write didn't read the write URL's row"
	if variable == 'LARAVEL_TEST_POSTGRES_URL' {
		returning := db.track_writes(conn)
		db.table('dbtest_servers').update_returning[ServerRow](db.writer(returning), {
			'name': 'returned'
		})!
		assert server(returning)! == 'returned', "a sticky read after a returning write through the writer didn't read its row"
	}
	assert server(connect(db.Connection{ url: urls['base'] })!)! == 'base', "the write changed the base URL's database"
}

fn test_a_write_url_takes_writes_while_host_replicas_keep_the_base_url() {
	write_url_takes_writes('LARAVEL_TEST_POSTGRES_URL')!
	write_url_takes_writes('LARAVEL_TEST_MYSQL_URL')!
}

fn full_urls_mix_with_hosts(variable string) ! {
	urls := endpoints(variable) or { return }
	conn := connect(db.Connection{
		url:        urls['base']
		read_hosts: [urls['replica'], host(urls['base'])]
	})!
	mut read := map[string]bool{}
	for _ in 0 .. 64 {
		read[server(conn)!] = true
	}
	assert read.len == 2 && read['replica'] && read['base'], 'selects read from ${read.keys()}'
	assert server(db.writer(conn))! == 'base', "without a write URL, the writer isn't the base URL's database"
}

fn test_read_hosts_may_be_full_urls_mixed_with_hosts() {
	full_urls_mix_with_hosts('LARAVEL_TEST_POSTGRES_URL')!
	full_urls_mix_with_hosts('LARAVEL_TEST_MYSQL_URL')!
}

fn test_read_hosts_need_a_servers_url() {
	connect(db.Connection{
		url:        'sqlite::memory:'
		read_hosts: ['replica-1']
	}) or {
		assert err.msg().contains("needs a database server's URL")
		return
	}
	assert false, 'read hosts on SQLite opened'
}

fn test_endpoints_of_another_driver_are_refused_without_their_passwords() {
	cases := {
		'a write URL of another driver':   db.Connection{
			url:       'postgres://app@primary/app'
			write_url: 'mysql://app:hunter2@primary/app'
		}
		'a replica URL of another driver': db.Connection{
			url:        'postgres://app@primary/app'
			read_hosts: ['mysql://reader:hunter2@replica/app']
		}
	}
	for name, conn in cases {
		connect(conn) or {
			assert !err.msg().contains('hunter2'), '${name}: the error shows the password'
			assert err.msg().contains('xxxxx')
			continue
		}
		assert false, '${name} opened'
	}
}

fn migrator_and_schema_read_the_writer(variable string) ! {
	urls := endpoints(variable) or { return }
	for name in ['writer', 'replica'] {
		ctx := connect(db.Connection{ url: urls[name] })!
		schema.drop_if_exists(ctx, 'dbtest_migrated_items')!
		schema.drop_if_exists(ctx, 'migrations')!
	}
	conn := connect(db.Connection{
		url:        urls['base']
		write_url:  urls['writer']
		read_hosts: [urls['replica']]
	})!
	migrator := db.Migrator{
		migrations: [
			db.Migration{
				name: '2026_11_27_000001_create_dbtest_migrated_items'
				run:  fn (ctx context.Context) ! {
					schema.create(ctx, 'dbtest_migrated_items', fn (mut table schema.Blueprint) {
						table.id()
					})!
				}
			},
		]
	}
	assert migrator.migrate(conn)! == 1
	assert schema.has_table(conn, 'dbtest_migrated_items')!, "the schema builder didn't read the writer"
	statuses := migrator.status(conn)!
	assert statuses.len == 1 && statuses[0].batch == 1, 'the status is ${statuses}'
	assert migrator.fresh(conn)! == 1
	writer := connect(db.Connection{ url: urls['writer'] })!
	schema.drop_if_exists(writer, 'dbtest_migrated_items')!
	schema.drop_if_exists(writer, 'migrations')!
}

fn test_the_migrator_and_the_schema_builder_read_from_the_writer() {
	migrator_and_schema_read_the_writer('LARAVEL_TEST_POSTGRES_URL')!
	migrator_and_schema_read_the_writer('LARAVEL_TEST_MYSQL_URL')!
}

fn test_read_hosts_without_a_port_keep_the_urls_port() {
	// The reads below go to servers that don't exist, so each fails with
	// the address it tried.
	mut tried := map[string]bool{}
	conn := connect(db.Connection{
		url:        'postgres://app@127.0.0.1:1/app?connect_timeout=1'
		read_hosts: ['127.0.0.2', '127.0.0.3:2']
	})!
	for _ in 0 .. 32 {
		db.select[i64](conn, 'select 1') or { tried[err.msg().all_before(' (SQL')] = true }
	}
	messages := tried.keys().join(' | ')
	assert tried.len == 2, messages
	assert messages.contains('127.0.0.2') && messages.contains('127.0.0.3'), messages
	assert !messages.contains('127.0.0.1'), 'a select ran on the writer: ${messages}'
}

struct Seen {
mut:
	queries []db.ExecutedQuery
	values  []string
}

fn test_listeners_see_each_query_that_ran() {
	mut seen := &Seen{}
	conn := connect(db.Connection{
		url:      'sqlite::memory:'
		listener: fn [mut seen] (ctx context.Context, q db.ExecutedQuery) {
			seen.queries << q
			if v := ctx.value('listener') {
				if v is string {
					seen.values << v
				}
			}
		}
	})!
	ctx := context.with_value(conn, 'listener', context.Any('request'))
	db.exec(ctx, 'create table listened (id integer)')!
	db.table('listened').insert(ctx, {
		'id': 42
	})!
	db.transaction(ctx, fn (tx context.Context) ! {
		db.table('listened').insert(tx, {
			'id': 43
		})!
		db.transaction(tx, fn (inner context.Context) ! {
			db.table('listened').insert(inner, {
				'id': 44
			})!
		})!
	})!
	if _ := db.exec(ctx, 'select * from missing') {
		assert false, 'a query on a missing table succeeded'
	}

	insert := 'insert into "listened" ("id") values (?)'
	assert seen.queries.map(it.statement) == ['create table listened (id integer)', insert, 'begin',
		insert, 'savepoint laravel_2', insert, 'release savepoint laravel_2', 'commit']
	for q in seen.queries {
		assert q.dialect == .sqlite && q.duration > 0 && q.connection == 'default'
	}
	assert seen.values.len == seen.queries.len && seen.values.all(it == 'request'), "the listener got a context without the query's values"
}

fn test_listeners_see_the_connections_name() {
	mut seen := &Seen{}
	database := db.open(
		drivers:     all_drivers
		default:     'reporting'
		connections: {
			'reporting': db.Connection{
				url:      'sqlite::memory:'
				listener: fn [mut seen] (ctx context.Context, q db.ExecutedQuery) {
					seen.values << q.connection
				}
			}
		}
	)!
	mut bg := context.background()
	ctx := db.with_database(bg, database)
	db.transaction(ctx, fn (tx context.Context) ! {
		db.exec(tx, 'select 1')!
	})!
	assert seen.values == ['reporting', 'reporting', 'reporting'], 'want reporting for the begin, the query, and the commit'
	_ := time.now()
}
