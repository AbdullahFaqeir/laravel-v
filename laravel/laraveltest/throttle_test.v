// Throttled routes, as the Go port's database_features_test.go and
// routes_test.go check them.
module laraveltest

import os
import time
import laravel
import laravel.cache
import laravel.config
import laravel.db
import laravel.db.sqlite
import laravel.middleware
import laravel.rate
import laravel.routing
import laravel.web

fn ok_text(mut _ web.Request) web.Response {
	return web.text('ok')
}

fn throttled_routes(mut route routing.Router, _ &config.Config) {
	minute := rate.per_minute(3)
	mut grouped := route.middleware(middleware.Throttle{ limit: minute })
	grouped.get('/messages', ok_text)
	grouped.get('/comments', ok_text)
	mut uploads := route.middleware(middleware.Throttle{ limit: minute, bucket: 'uploads' })
	uploads.get('/uploads', ok_text)
	mut signups := route.middleware(middleware.Throttle{
		limit:  rate.per_minute(10)
		bucket: 'signups'
		global: true
	})
	signups.get('/signups', ok_text)
	mut exports := route.middleware(middleware.Throttle{
		limit: rate.per_minute(10)
		and:   [rate.per_hour(2)]
	})
	exports.get('/exports', ok_text)
	mut free := route.middleware(middleware.Throttle{ limit: rate.per_minute(3), bucket: 'reports' })
	free.get('/reports/free', ok_text)
	mut pro := route.middleware(middleware.Throttle{ limit: rate.per_minute(30), bucket: 'reports' })
	pro.get('/reports/pro', ok_text)
	mut team := route.middleware(middleware.Throttle{ limit: rate.per_minute(5), by: 'team:42' })
	team.get('/team', ok_text)
	mut invites := route.middleware(middleware.Throttle{ limit: rate.per_minute(10) })
	invites.get('/invites', fn (mut r web.Request) web.Response {
		rate.attempt(r, 'invites', rate.per_hour(1)) or { return web.fail(err) }
		return web.text('sent')
	})
}

fn throttle_app(name string) &Client {
	return new(laravel.Options{
		root:   os.join_path(os.temp_dir(), 'throttle_${name}_${os.getpid()}')
		routes: laravel.Routes{
			api: throttled_routes
		}
	}, Setup{})
}

// from_ip sends a GET request that expects JSON from another client's address.
fn from_ip(c &Client, ip string, path string) TestResponse {
	return c.request('GET', path,
		ip:      ip
		headers: {
			'Accept': 'application/json'
		}
	)
}

fn test_throttle_limits_each_clients_requests() {
	c := throttle_app('each')
	for remaining := 2; remaining >= 0; remaining-- {
		c.get_json('/api/messages').assert_ok().assert_header('X-RateLimit-Limit', '3').assert_header('X-RateLimit-Remaining',
			remaining.str())
	}
	// Three a minute gives one back every 20 seconds.
	c.get_json('/api/messages').assert_status(429).assert_json_path('message', 'Too Many Attempts.').assert_header('Retry-After',
		'20').assert_header('X-RateLimit-Remaining', '0')
	// Routes with the same limit share the count, unless a bucket keeps
	// them apart, and another client has a count of its own.
	c.get_json('/api/comments').assert_status(429)
	c.get_json('/api/uploads').assert_ok().assert_header('X-RateLimit-Remaining', '2')
	from_ip(c, '203.0.113.7', '/api/messages').assert_ok().assert_header('X-RateLimit-Remaining',
		'2')
}

fn test_a_global_throttle_counts_every_client_together() {
	c := throttle_app('global')
	c.get_json('/api/signups').assert_header('X-RateLimit-Remaining', '9')
	from_ip(c, '203.0.113.7', '/api/signups').assert_header('X-RateLimit-Remaining', '8')
}

fn test_a_bucket_keeps_its_count_when_its_limit_changes() {
	c := throttle_app('bucket')
	c.get_json('/api/reports/free').assert_ok()
	c.get_json('/api/reports/free').assert_ok().assert_header('X-RateLimit-Remaining', '1')
	// The client's plan grew tenfold, and the client had used two thirds
	// of its limit, so it carries over as two thirds of the new limit.
	remaining := c.get_json('/api/reports/pro').assert_ok().header('X-RateLimit-Remaining')
	assert remaining != '29', 'the bucket started a new count when its limit changed'
}

fn test_a_throttle_by_a_key_counts_everyone_with_the_key_together() {
	c := throttle_app('by')
	c.get_json('/api/team').assert_header('X-RateLimit-Remaining', '4')
	from_ip(c, '203.0.113.7', '/api/team').assert_header('X-RateLimit-Remaining', '3')
}

fn test_a_request_must_be_within_every_limit_of_a_throttle() {
	c := throttle_app('every')
	c.get_json('/api/exports').assert_ok().assert_header('X-RateLimit-Limit', '2').assert_header('X-RateLimit-Remaining',
		'1')
	c.get_json('/api/exports').assert_ok()
	c.get_json('/api/exports').assert_status(429).assert_header('Retry-After', '1800')
}

fn test_a_handlers_own_rate_limit_responds_with_its_headers() {
	c := throttle_app('own')
	c.get_json('/api/invites').assert_ok().assert_header('X-RateLimit-Remaining', '9')
	c.get_json('/api/invites').assert_status(429).assert_header('Retry-After', '3600').assert_header('X-RateLimit-Limit',
		'1').assert_header('X-RateLimit-Remaining', '0')
}

fn test_throttle_counts_in_the_database_store() {
	path := os.join_path(os.temp_dir(), 'throttle_db_${os.getpid()}.sqlite')
	os.rm(path) or {}
	opts := laravel.Options{
		root:    os.join_path(os.temp_dir(), 'throttle_db_${os.getpid()}')
		env:     {
			'CACHE_STORE':  'database'
			'DATABASE_URL': 'sqlite:' + path
		}
		drivers:    [sqlite.driver]
		migrations: [
			db.Migration{
				name: '0001_01_01_000001_create_cache_table'
				run:  cache.create_tables
			},
		]
		routes:     laravel.Routes{
			api: throttled_routes
		}
	}
	// Two applications on one database share the counts, as two servers
	// would.
	first := new(opts, Setup{})
	db_exec_cache_tables(first)
	second := new(opts, Setup{})
	first.get_json('/api/messages').assert_ok()
	second.get_json('/api/messages').assert_ok()
	first.get_json('/api/messages').assert_ok().assert_header('X-RateLimit-Remaining', '0')
	second.get_json('/api/messages').assert_status(429)
}

fn db_exec_cache_tables(c &Client) {
	c.command('migrate --force').assert_successful()
}

fn test_throttle_helpers() {
	c := new(laravel.Options{
		root:   os.join_path(os.temp_dir(), 'throttle_helpers_${os.getpid()}')
		routes: laravel.Routes{
			api: fn (mut route routing.Router, _ &config.Config) {
				mut exports := route.middleware(middleware.throttle_per_minute(2).with_bucket('exports'))
				exports.get('/exports', ok_text)
				mut team := route.middleware(middleware.throttle_per(1, time.minute).with_key('team:9'))
				team.get('/team-key', ok_text)
				mut global := route.middleware(middleware.throttle_per_hour(1).with_bucket('global-op').globally())
				global.get('/global-op', ok_text)
				mut combo := route.middleware(middleware.throttle_per_second(10).with_limits(rate.per_day(1)).with_bucket('combo'))
				combo.get('/combo', ok_text)
			}
		}
	}, Setup{})
	c.get('/api/exports').assert_ok()
	c.get('/api/exports').assert_ok()
	c.get('/api/exports').assert_status(429)
	c.get('/api/team-key').assert_ok()
	from_ip(c, '198.51.100.7', '/api/team-key').assert_status(429)
	c.get('/api/global-op').assert_ok()
	c.get('/api/global-op').assert_status(429)
	c.get('/api/combo').assert_ok()
	c.get('/api/combo').assert_status(429)
}
