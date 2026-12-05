module main

import context
import os
import time
import laravel.db
import laravel.db.mysql
import laravel.db.postgres
import laravel.db.sqlite
import laravel.session

// The Go port's session/database_test.go, on SQLite and on each server
// whose URL is set.

struct SessionDatabase {
	name string
	url  string
}

fn each_session_database(test fn (ctx context.Context, mut store session.DatabaseStore) !) ! {
	for d in [SessionDatabase{'sqlite', 'sqlite::memory:'}, SessionDatabase{'postgres', os.getenv('LARAVEL_TEST_POSTGRES_URL')},
		SessionDatabase{'mysql', os.getenv('LARAVEL_TEST_MYSQL_URL')},
		SessionDatabase{'mariadb', os.getenv('LARAVEL_TEST_MARIADB_URL')}] {
		if d.url == '' {
			continue
		}
		database := db.open(
			drivers:     [sqlite.driver, postgres.driver, mysql.driver]
			connections: {
				'default': db.Connection{
					url: d.url
				}
			}
		)!
		mut bg := context.background()
		ctx := db.with_database(bg, database)
		dialect := db.dialect_of(ctx)!
		datetime := match dialect {
			.postgres { 'timestamp(6)' }
			.mysql, .mariadb { 'datetime(6)' }
			else { 'datetime' }
		}
		db.exec(ctx, 'drop table if exists sessiontest_sessions')!
		db.exec(ctx, 'create table sessiontest_sessions (id varchar(255) primary key, user_id bigint null, ip_address varchar(45) null, user_agent text null, payload text not null, last_activity ${datetime} not null)')!
		mut store := session.new_database_store('', 'sessiontest_sessions', time.hour)
		test(ctx, mut store) or { return error('${d.name}: ${err.msg()}') }
		db.exec(ctx, 'drop table if exists sessiontest_sessions')!
	}
}

fn test_the_database_store_collects_only_expired_sessions() {
	each_session_database(fn (ctx context.Context, mut store session.DatabaseStore) ! {
		fresh, stale, gone := session.new_id(), session.new_id(), session.new_id()
		for id in [fresh, stale, gone] {
			store.write(ctx, id, '{"id":"${id}"}', session.Write{})!
		}
		// A second write replaces the first.
		store.write(ctx, fresh, '{"cart":3}', session.Write{})!
		store.destroy(ctx, gone)!
		idle := time.now().add(-time.hour - time.minute)
		db.exec(ctx, 'update sessiontest_sessions set last_activity = ? where id = ?', idle, stale)!
		assert store.read(ctx, stale)! == '', 'an expired session was read'
		store.collect_garbage(ctx)!
		ids := db.select[string](ctx, 'select id from sessiontest_sessions')!
		assert ids == [fresh], 'the table holds ${ids}, want only the fresh session'
		assert store.read(ctx, fresh)! == '{"cart":3}'
	})!
}

struct ClientRow {
	ip_address string
	user_agent string
}

fn test_the_database_store_keeps_a_destroyed_session_destroyed() {
	each_session_database(fn (ctx context.Context, mut store session.DatabaseStore) ! {
		kept, destroyed := session.new_id(), session.new_id()
		client := session.Write{
			ip:         '203.0.113.7'
			user_agent: 'Mozilla/5.0'
		}
		for id in [kept, destroyed] {
			store.write(ctx, id, '{"cart":1}', client)!
		}
		store.destroy(ctx, destroyed)!
		again := session.Write{
			existing:   true
			ip:         '198.51.100.2'
			user_agent: 'curl/8.0'
		}
		for id in [kept, destroyed] {
			store.write(ctx, id, '{"cart":2}', again)!
		}
		assert store.read(ctx, destroyed)! == ''
		assert store.read(ctx, kept)! == '{"cart":2}'
		rows := db.table('sessiontest_sessions').select('ip_address', 'user_agent').get[ClientRow](ctx)!
		assert rows.len == 1 && rows[0].ip_address == '198.51.100.2' && rows[0].user_agent == 'curl/8.0', '${rows}'
	})!
}

struct SessionUserRow {
	id      string
	user_id ?i64
}

fn test_the_database_store_ends_a_users_other_sessions() {
	each_session_database(fn (ctx context.Context, mut store session.DatabaseStore) ! {
		current, other, someone_else, guest := session.new_id(), session.new_id(), session.new_id(), session.new_id()
		for id, user in {
			current:      '7'
			other:        '7'
			someone_else: '8'
			guest:        ''
		} {
			store.write(ctx, id, '{}', session.Write{ user_id: user })!
		}
		store.destroy_others(ctx, '7', current)!
		rows := db.table('sessiontest_sessions').select('id', 'user_id').get[SessionUserRow](ctx)!
		mut left := map[string]string{}
		for row in rows {
			left[row.id] = if u := row.user_id { u.str() } else { 'null' }
		}
		assert left == {
			current:      '7'
			someone_else: '8'
			guest:        'null'
		}, '${left}'
	})!
}
