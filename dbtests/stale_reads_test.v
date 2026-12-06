module main

import context
import os
import time
import laravel
import laravel.config
import laravel.lottery
import laravel.db
import laravel.db.postgres
import laravel.laraveltest
import laravel.middleware
import laravel.routing
import laravel.web

// The Go port's TestPreventStaleDatabaseReadsAcrossRequests: two schemas
// on the PostgreSQL server stand for the primary and its replica, so the
// replica keeps the old row while the primary changes.

const stale_rolled_back = 'roll back the edit'

fn stale_edit(ctx context.Context, title string) ! {
	db.table('posts').update(ctx, {
		'title': db.Value(title)
	})!
}

fn test_prevent_stale_database_reads_across_requests() {
	raw := os.getenv('LARAVEL_TEST_POSTGRES_URL')
	if raw == '' {
		eprintln('skipped: LARAVEL_TEST_POSTGRES_URL is not set')
		return
	}
	database := db.open(
		drivers:     [postgres.driver]
		connections: {
			'default': db.Connection{
				url: raw
			}
		}
	)!
	mut bg := context.background()
	conn := db.with_database(bg, database)
	mut endpoints := map[string]string{}
	for name in ['primary', 'replica'] {
		schema := 'apptest_stale_${name}'
		db.exec(conn, 'drop schema if exists ${schema} cascade')!
		for stmt in ['create schema ${schema}', 'create table ${schema}.posts (title text not null)',
			"insert into ${schema}.posts values ('Original')",
			'create table ${schema}.sessions (id varchar(255) primary key, user_id bigint, ip_address varchar(45), user_agent text, payload text not null, last_activity timestamp(6) not null)'] {
			db.exec(conn, stmt)!
		}
		// libpq takes the search path as a server option.
		separator := if raw.contains('?') { '&' } else { '?' }
		endpoints[name] = raw + separator + 'options=-csearch_path%3D' + schema
	}
	defer {
		for name in ['primary', 'replica'] {
			db.exec(conn, 'drop schema if exists apptest_stale_${name} cascade') or {}
		}
	}

	c := laraveltest.new(laravel.Options{
		drivers:    [postgres.driver]
		env:        {
			'DATABASE_URL':   endpoints['primary']
			'DB_READ_HOSTS':  endpoints['replica']
			'SESSION_DRIVER': 'database'
		}
		configure:  fn (mut cfg config.Config, mut _ config.Env) {
			// A request that wins the session lottery deletes expired
			// sessions, a write that sends the request's reads to the
			// writer, which would fail one test in seven or so. (The Go
			// port's test draws it too.)
			cfg.session.lottery = lottery.odds(0, 100)
			cfg.database.connections['reporting'] = config.Connection{
				url:        cfg.database.url
				read_hosts: cfg.database.read_hosts
			}
		}
		middleware: fn (mut m laravel.Middleware, _ &config.Config) {
			m.web << web.Middleware(middleware.PreventStaleDatabaseReads{})
		}
		routes:     laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.get('/posts', fn (mut r web.Request) web.Response {
					titles := db.table('posts').pluck[string](r, 'title') or { return web.fail(err) }
					reporting := db.table('posts').pluck[string](db.connection(r, 'reporting'),
						'title') or { return web.fail(err) }
					return web.json({
						'default':   titles
						'reporting': reporting
					})
				})
				route.post('/posts', fn (mut r web.Request) web.Response {
					match r.query_value('edit') {
						'direct' {
							stale_edit(r, 'Edited') or { return web.fail(err) }
						}
						'savepoint' {
							db.transaction(r, fn (ctx context.Context) ! {
								db.transaction(ctx, fn (inner context.Context) ! {
									db.select_one[string](inner, 'update posts set title = ? returning title',
										'Committed')!
								})!
							}) or { return web.fail(err) }
						}
						'rolled-back-savepoint' {
							db.transaction(r, fn (ctx context.Context) ! {
								db.transaction(ctx, fn (inner context.Context) ! {
									stale_edit(inner, 'Discarded')!
									return error(stale_rolled_back)
								}) or {
									if err.msg() != stale_rolled_back {
										return err
									}
								}
							}) or { return web.fail(err) }
						}
						'read-only' {
							db.transaction(r, fn (ctx context.Context) ! {
								db.table('posts').lock_for_update().pluck[string](ctx, 'title')!
							}) or { return web.fail(err) }
						}
						'failed' {
							if _ := db.table('posts').update(r, {
								'title': db.Value(db.null)
							})
							{
								return web.text('the write unexpectedly succeeded')
							}
						}
						'reporting' {
							stale_edit(db.connection(r, 'reporting'), 'Reporting edit') or {
								return web.fail(err)
							}
						}
						else {}
					}
					return web.redirect('/posts')
				})
			}
		}
	}, laraveltest.Setup{}).freeze()

	want := fn (title string) map[string][]string {
		return {
			'default':   [title]
			'reporting': ['Original']
		}
	}
	c.get('/posts').assert_ok().assert_exact_json(want('Original'))
	c.post('/posts?edit=direct', {}).assert_redirect('/posts')
	c.get('/posts').assert_ok().assert_exact_json(want('Edited'))
	c.new_browser().get('/posts').assert_ok().assert_exact_json(want('Original'))
	c.travel(1999 * time.millisecond).get('/posts').assert_ok().assert_exact_json(want('Edited'))
	c.travel(time.millisecond).get('/posts').assert_ok().assert_exact_json(want('Original'))

	for edit in ['read-only', 'failed', 'rolled-back-savepoint', 'reporting'] {
		c.post('/posts?edit=${edit}', {}).assert_redirect('/posts')
		c.get('/posts').assert_ok().assert_exact_json(want('Original'))
	}
	c.post('/posts?edit=savepoint', {}).assert_redirect('/posts')
	c.get('/posts').assert_ok().assert_exact_json(want('Committed'))
}
