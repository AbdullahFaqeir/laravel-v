// Redis in an application: shared clients, the cache store and its locks,
// the session store, the queue driver, clusters and spans, as the Go port's
// redis and redisqueue tests check them. They run when
// LARAVEL_TEST_REDIS_URL names a server, and the cluster's when
// LARAVEL_TEST_REDIS_CLUSTER_URL names one of its nodes.
module laraveltest

import context
import os
import rand
import sync
import time
import laravel
import laravel.cache
import laravel.config
import laravel.console
import laravel.queue
import laravel.queue.redisqueue
import laravel.queuetest
import laravel.redis
import laravel.routing
import laravel.session
import laravel.tracing
import laravel.web

// These tests keep their keys in databases 10 and 11, apart from the other
// tests'.
const redis_default_db = 10
const redis_cache_db = 11

fn redis_url() ?string {
	url := os.getenv('LARAVEL_TEST_REDIS_URL')
	if url == '' {
		eprintln('skipped: LARAVEL_TEST_REDIS_URL is not set')
		return none
	}
	return url
}

// redis_prefix is a test's cache prefix, whose keys it forgets first.
fn redis_prefix(url string, name string) string {
	prefix := 'redistest_${name}_'
	for db in [redis_default_db, redis_cache_db] {
		opts := redis.parse_url(url) or { panic(err) }
		mut client := redis.new_client(redis.Options{
			...opts
			db: db
		})
		keys := client.keys(context.background(), prefix + '*') or { []string{} }
		if keys.len > 0 {
			client.del(context.background(), ...keys) or {}
		}
		client.close() or {}
	}
	return prefix
}

fn redis_options(url string, prefix string, change fn (mut cfg config.Config)) laravel.Options {
	return laravel.Options{
		root:      '/nonexistent-laravel-root'
		configure: fn [url, prefix, change] (mut cfg config.Config, mut _ config.Env) {
			cfg.redis.connections['default'] = config.RedisConnection{
				url: url
				db:  redis_default_db
			}
			cfg.redis.connections['cache'] = config.RedisConnection{
				url: url
				db:  redis_cache_db
			}
			cfg.cache.prefix = prefix
			if change != unsafe { nil } {
				change(mut cfg)
			}
		}
	}
}

// CountView counts a view in Redis.
struct CountView {
	key string
}

fn (c CountView) name() string {
	return 'views:count'
}

fn (c CountView) description() string {
	return 'Count a view'
}

fn (c CountView) run(ctx context.Context, mut _ console.Console) ! {
	mut client := redis.connection(ctx, 'default')
	client.incr(ctx, c.key)!
}

fn test_handlers_commands_and_tests_share_a_connections_client() {
	url := redis_url() or { return }
	prefix := redis_prefix(url, 'share')
	key := prefix + 'views'
	client := new(laravel.Options{
		...redis_options(url, prefix, unsafe { nil })
		commands: [console.Command(CountView{key})]
		routes:   laravel.Routes{
			api: fn [key] (mut route routing.Router, _ &config.Config) {
				route.post('/views', fn [key] (mut r web.Request) web.Response {
					mut c := redis.from(r.ctx)
					views := c.incr(r.ctx, key) or { return web.fail(err) }
					return web.text(views.str())
				})
			}
		}
	})
	client.post('/api/views', {}).assert_ok().assert_see('1')
	client.command('views:count').assert_successful()

	ctx := client.context()
	mut first := redis.from(ctx)
	second := redis.connection(ctx, 'default')
	assert voidptr(first) == voidptr(second), 'from and connection(default) returned different clients'
	assert first.get(ctx, key)! == '2'
	assert redis.connection(ctx, 'cache').db() == redis_cache_db

	mut connections := redis.manager(ctx)
	connections.client('reports') or {
		assert err.msg().contains('no connection named "reports"'), err.msg()
		return
	}
	assert false, 'there is a reports connection'
}

fn test_an_application_that_doesnt_use_redis_makes_no_client() {
	ctx := new(laravel.Options{
		root:      '/nonexistent-laravel-root'
		configure: fn (mut cfg config.Config, mut _ config.Env) {
			cfg.redis.connections['default'] = config.RedisConnection{
				url: 'bogus://nowhere'
			}
		}
	}).context()

	queue.from(ctx).check_connection('redis') or {
		assert false, 'the redis queue connection can\'t take jobs: ${err}'
	}
	mut connections := redis.manager(ctx)
	connections.client('default') or {
		assert err.msg().contains('the connection default'), err.msg()
		return
	}
	assert false, 'a client was made of a bogus URL'
}

fn test_closing_the_application_closes_the_clients() {
	url := redis_url() or { return }
	prefix := redis_prefix(url, 'close')
	mut app := laravel.new(laravel.Options{
		...redis_options(url, prefix, unsafe { nil })
		testing: true
	})!
	mut client := redis.connection(app.context(), 'default')
	client.ping(context.background())!

	app.close()
	client.ping(context.background()) or {
		assert err is redis.Closed, err.msg()
		return
	}
	assert false, 'a client pinged after the application closed'
}

fn test_increment_returns_the_exact_redis_counter() {
	url := redis_url() or { return }
	prefix := redis_prefix(url, 'increment')
	ctx := new(redis_options(url, prefix, fn (mut cfg config.Config) {
		cfg.cache.store = 'redis'
	})).context()
	start := i64(1) << 53
	cache.put(ctx, 'counter', start, time.minute)!
	got, found := cache.increment(ctx, 'counter', 1)!
	assert found && got == start + 1, '${got}'
}

fn test_the_redis_cache_store_keeps_values_and_locks_apart() {
	url := redis_url() or { return }
	prefix := redis_prefix(url, 'apart')
	ctx := new(redis_options(url, prefix, fn (mut cfg config.Config) {
		cfg.cache.store = 'redis'
	})).context()

	cache.put(ctx, 'theme', 'dark', time.minute)!
	mut reports := cache.lock('reports', time.minute)
	assert reports.acquire(ctx)!
	defer {
		reports.release(ctx) or {}
	}

	mut values := redis.connection(ctx, 'cache')
	mut locks := redis.connection(ctx, 'default')
	assert values.get(ctx, prefix + 'theme')! == '"dark"'
	ttl := values.pttl(ctx, prefix + 'theme')!
	assert ttl > 59 * time.second && ttl <= time.minute, '${ttl}'
	assert locks.get(ctx, prefix + 'reports')! == reports.owner()

	cache.flush(ctx)!
	assert !cache.has(ctx, 'theme')!, 'the value survived a flush'
	mut again := cache.lock('reports', time.minute)
	assert !again.acquire(ctx)!, 'a flush released the lock, want it kept on the default connection'
}

fn test_the_redis_session_driver_keeps_sessions_in_redis() {
	url := redis_url() or { return }
	prefix := redis_prefix(url, 'sessions')
	client := new(laravel.Options{
		...redis_options(url, prefix, fn (mut cfg config.Config) {
			cfg.session.driver = 'redis'
		})
		routes: laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.post('/name', fn (mut r web.Request) web.Response {
					mut s := r.session()
					session.put(mut s, 'name', r.input('name'))
					return web.no_content()
				})
				route.get('/name', fn (mut r web.Request) web.Response {
					mut s := r.session()
					name := session.value[string](mut s, 'name') or { '' }
					return web.text('name: ${name}')
				})
			}
		}
	})

	client.post('/name', {
		'name': 'Taylor'
	}).assert_no_content()
	client.get('/name').assert_see('name: Taylor')

	mut sessions := redis.connection(client.context(), 'default')
	keys := sessions.keys(context.background(), prefix + '*')!
	assert keys.len == 1, '${keys}'
	lifetime := client.app.config().session.lifetime
	ttl := sessions.pttl(context.background(), keys[0])!
	assert ttl > lifetime - time.minute && ttl <= lifetime, '${ttl}'
}

fn test_an_existing_session_that_was_destroyed_stays_destroyed() {
	url := redis_url() or { return }
	prefix := redis_prefix(url, 'destroyed')
	client := new(redis_options(url, prefix, unsafe { nil }))
	mut store := redis.new_session_store(redis.connection(client.context(), 'default'),
		prefix, time.hour)
	ctx := context.background()
	id := rand.ulid()

	store.write(ctx, id, 'cart', session.Write{ existing: true })!
	assert store.read(ctx, id)! == '', 'writing an existing session that isn\'t stored stored it'

	store.write(ctx, id, 'cart', session.Write{})!
	store.write(ctx, id, 'cart: 2', session.Write{ existing: true })!
	assert store.read(ctx, id)! == 'cart: 2'

	store.destroy(ctx, id)!
	store.write(ctx, id, 'cart: 3', session.Write{ existing: true })!
	assert store.read(ctx, id)! == '', 'a request that overlapped the sign-out stored the session'
}

fn test_settings_that_name_an_unknown_redis_connection_stop_the_application() {
	for want, change in {
		'no connection named "values"':                                                                       fn (mut cfg config.Config) {
			cfg.cache.store = 'redis'
			cfg.cache.redis_connection = 'values'
		}
		'no connection named "locks"':                                                                        fn (mut cfg config.Config) {
			cfg.cache.store = 'failover'
			cfg.cache.failover_stores = ['redis', 'memory']
			cfg.cache.redis_lock_connection = 'locks'
		}
		'no connection named "sessions"':                                                                     fn (mut cfg config.Config) {
			cfg.session.driver = 'redis'
			cfg.session.connection = 'sessions'
		}
		'the queue connection redis uses the Redis connection "queues", which isn\'t in config.redis.connections': fn (mut cfg config.Config) {
			mut c := cfg.queue.connections['redis'] or { config.QueueConnection{} }
			c.connection = 'queues'
			cfg.queue.connections['redis'] = c
			cfg.queue.default = 'redis'
		}
		'MAIL_QUEUE_CONNECTION is set to "redis"':                                                            fn (mut cfg config.Config) {
			cfg.redis.connections.delete('default')
			cfg.mail.queue_connection = 'redis'
		}
	} {
		laravel.new(laravel.Options{
			root:      '/nonexistent-laravel-root'
			testing:   true
			configure: fn [change] (mut cfg config.Config, mut _ config.Env) {
				change(mut cfg)
			}
		}) or {
			assert err.msg().contains(want), err.msg()
			continue
		}
		assert false, 'the application started, want an error containing ${want}'
	}

	mut app := laravel.new(laravel.Options{
		root:      '/nonexistent-laravel-root'
		testing:   true
		configure: fn (mut cfg config.Config, mut _ config.Env) {
			cfg.cache.redis_connection = 'values'
			cfg.redis.connections.delete('default')
		}
	}) or {
		assert false, 'unknown Redis connections stopped an application that doesn\'t use Redis: ${err}'
		return
	}
	app.close()
}

fn test_adding_a_connection_at_runtime() {
	url := redis_url() or { return }
	prefix := redis_prefix(url, 'runtime')
	ctx := new(redis_options(url, prefix, unsafe { nil })).context()
	key := prefix + 'runtime'
	mut before := redis.connection(ctx, 'default')

	mut manager := redis.manager(ctx)
	manager.add('reports', config.RedisConnection{
		url: url
		db:  redis_cache_db
	})
	manager.add('default', config.RedisConnection{
		url: url
		db:  redis_cache_db
	})

	mut reports := redis.connection(ctx, 'reports')
	reports.set(ctx, key, 'seen', time.minute)!
	mut replaced := redis.connection(ctx, 'default')
	assert replaced.get(ctx, key)! == 'seen'
	before.get(ctx, key) or { assert err is redis.NilReply, err.msg() }
	assert voidptr(replaced) != voidptr(before), 'connection returned the replaced client after add'
	reports.del(ctx, key)!
}

fn test_removing_a_connection_closes_its_client() {
	mut connections := redis.new(config.Redis{
		connections: {
			'team:acme': config.RedisConnection{
				url: 'redis://127.0.0.1:1'
			}
		}
	})
	defer {
		connections.close() or {}
	}
	mut removed := connections.client('team:acme')!

	connections.remove('team:acme')!

	removed.ping(context.background()) or { assert err is redis.Closed, err.msg() }
	connections.client('team:acme') or {
		assert err.msg().contains('no connection named "team:acme"'), err.msg()
	}
	connections.add('team:acme', config.RedisConnection{
		url: 'redis://127.0.0.1:1'
	})
	again := connections.client('team:acme')!
	assert voidptr(again) != voidptr(removed)
}

fn test_a_cluster_connection_finds_its_nodes() {
	url := os.getenv('LARAVEL_TEST_REDIS_CLUSTER_URL')
	if url == '' {
		eprintln('skipped: LARAVEL_TEST_REDIS_CLUSTER_URL is not set')
		return
	}
	ctx := new(laravel.Options{
		root:      '/nonexistent-laravel-root'
		configure: fn [url] (mut cfg config.Config, mut _ config.Env) {
			cfg.redis.connections['cache'] = config.RedisConnection{
				cluster: [url, url]
			}
			cfg.cache.store = 'redis'
			cfg.cache.redis_lock_connection = 'cache'
			cfg.cache.prefix = 'redistest_cluster_'
		}
	}).context()

	mut client := redis.connection(ctx, 'cache')
	assert client.is_cluster()
	// Keys of every slot's node.
	for i in 0 .. 20 {
		cache.put(ctx, 'plan${i}', 'pro${i}', time.minute)!
	}
	for i in 0 .. 20 {
		plan, _ := cache.get[string](ctx, 'plan${i}')!
		assert plan == 'pro${i}'
	}
	cache.flush(ctx)!
	for i in 0 .. 20 {
		assert client.exists(ctx, 'redistest_cluster_plan${i}')! == 0
	}
}

fn test_a_cluster_needs_its_own_settings() {
	for want, server in {
		'sets both url and cluster':        config.RedisConnection{
			url:     'redis://127.0.0.1:6379'
			cluster: ['redis://127.0.0.1:7000']
		}
		'a cluster has only database 0':    config.RedisConnection{
			cluster: ['redis://127.0.0.1:7000']
			db:      2
		}
		'the connection sessions: redis: ': config.RedisConnection{
			cluster: ['bogus://127.0.0.1:7000']
		}
	} {
		mut connections := redis.new(config.Redis{})
		connections.add('sessions', server)
		connections.client('sessions') or {
			assert err.msg().contains(want), err.msg()
			continue
		}
		assert false, 'a client was made, want an error containing ${want}'
	}
}

// RedisNoteJob notes that it ran.
struct RedisNoteJob {
	key  string
	note string
}

struct RedisNotes {
mut:
	mu    sync.Mutex
	notes map[string][]string
}

const redis_notes = &RedisNotes{}

fn (j RedisNoteJob) handle(_ context.Context) ! {
	mut n := redis_notes
	n.mu.lock()
	n.notes[j.key] << j.note
	n.mu.unlock()
}

fn redis_noted(key string) []string {
	mut n := redis_notes
	n.mu.lock()
	defer {
		n.mu.unlock()
	}
	return (n.notes[key] or { []string{} }).clone()
}

fn test_the_worker_runs_the_jobs_on_a_redis_queue() {
	url := redis_url() or { return }
	prefix := redis_prefix(url, 'worker')
	queue_name := 'app:${rand.ulid()}'
	client := new(laravel.Options{
		...redis_options(url, prefix, fn [queue_name] (mut cfg config.Config) {
			cfg.queue.default = 'redis'
			mut c := cfg.queue.connections['redis'] or { config.QueueConnection{} }
			c.queue = queue_name
			cfg.queue.connections['redis'] = c
		})
		jobs: [queue.job[RedisNoteJob]()]
	})
	q := queue.from(client.context())

	key := rand.ulid()
	q.bulk(client.context(), [RedisNoteJob{key, 'a'}, RedisNoteJob{key, 'b'}])!
	q.delay(time.hour).dispatch(client.context(), RedisNoteJob{key, 'later'})!
	sizes, ok := q.sizes(client.context(), 'redis', queue_name)!
	assert ok && sizes.pending == 2 && sizes.delayed == 1 && sizes.oldest_pending != none, '${sizes}'

	client.command('queue:work --stop-when-empty').assert_successful().assert_error_output_contains('Processing jobs from `redis:${queue_name}`.')
	assert redis_noted(key) == ['a', 'b']

	client.command('queue:clear redis').assert_successful().assert_error_output_contains('1 job cleared from `redis:${queue_name}`.')
}

fn test_adding_the_same_settings_again_keeps_the_client() {
	mut connections := redis.new(config.Redis{})
	defer {
		connections.close() or {}
	}
	for name, settings in {
		'server':  config.RedisConnection{
			url: 'redis://127.0.0.1:6379'
			db:  3
		}
		'cluster': config.RedisConnection{
			cluster: ['redis://127.0.0.1:7000', 'redis://127.0.0.1:7001']
		}
	} {
		connections.add(name, settings)
		first := connections.client(name)!

		// A request that adds the connection it needs, as each request for
		// a team might, mustn't open another pool each time.
		connections.add(name, settings)
		again := connections.client(name)!
		assert voidptr(again) == voidptr(first), '${name}: adding the same settings again replaced the client'

		mut changed_settings := config.RedisConnection{
			...settings
		}
		if settings.url != '' {
			changed_settings.db = 4
		} else {
			mut nodes := settings.cluster.clone()
			nodes << 'redis://127.0.0.1:7002'
			changed_settings.cluster = nodes
		}
		connections.add(name, changed_settings)
		changed := connections.client(name)!
		assert voidptr(changed) != voidptr(first), '${name}: adding new settings kept the old client'
	}
}

// redis_traced returns a context inside a span named request, whose
// spans exporter keeps.
fn redis_traced(ctx context.Context, mut exporter tracing.MemoryExporter) (context.Context, tracing.Span) {
	return tracing.start(tracing.with_tracer(ctx, tracing.Tracer(tracing.with_syncer(exporter))),
		'request')
}

fn test_commands_are_spans_with_their_server_and_database() {
	url := redis_url() or { return }
	prefix := redis_prefix(url, 'spans')
	client := new(redis_options(url, prefix, unsafe { nil }))
	mut exporter := tracing.new_memory_exporter()
	ctx, mut parent := redis_traced(client.context(), mut exporter)

	// The first command dials; the connection's handshake isn't traced.
	mut c := redis.from(ctx)
	c.set(ctx, prefix + 'handshake', '1', time.minute)!
	c.pipeline(ctx, [['GET', prefix + 'handshake']])!
	c.tx(ctx, [['INCR', prefix + 'counter']])!
	parent.end(none)

	opts := redis.parse_url(url)!
	spans := exporter.spans().filter(it.name != 'request')
	assert spans.map(it.name) == ['SET', 'PIPELINE', 'MULTI']
	for span in spans {
		assert span.status == .unset && span.kind == .client, '${span.name} failed with ${span.description}'
		assert span.parent.span_id == parent.span_context().span_id
		mut attrs := map[string]string{}
		for a in span.attrs {
			attrs[a.key] = a.value.text()
		}
		assert attrs == {
			'db.system.name':    'redis'
			'db.operation.name': span.name
			'db.namespace':      redis_default_db.str()
			'server.address':    opts.host
			'server.port':       opts.port.str()
		}, '${span.name}: ${attrs}'
		assert span.attr('server.port').as_int() == opts.port
		for a in span.attrs {
			assert !a.value.text().contains(prefix), '${span.name} holds the key in ${a.key}'
		}
	}

	// Outside a span, commands record nothing.
	exporter.reset()
	untraced := tracing.with_tracer(client.context(), tracing.Tracer(tracing.with_syncer(exporter)))
	redis.from(untraced).get(untraced, prefix + 'handshake')!
	assert exporter.spans().len == 0, 'an untraced command recorded ${exporter.spans().len} spans'
}

fn test_a_failed_command_names_redis_s_error() {
	url := redis_url() or { return }
	prefix := redis_prefix(url, 'failed')
	client := new(redis_options(url, prefix, unsafe { nil }))
	mut exporter := tracing.new_memory_exporter()
	ctx, mut parent := redis_traced(client.context(), mut exporter)
	mut c := redis.from(ctx)
	c.set(ctx, prefix + 'text', 'words', time.minute)!
	c.incr(ctx, prefix + 'text') or {
		assert err is redis.ServerError && err.msg().starts_with('ERR value is not an integer'), err.msg()
	}
	failed := exporter.spans().last()
	// The span names Redis's code alone: a reply can repeat the command's
	// arguments.
	assert failed.name == 'INCR' && failed.status == .error
		&& failed.description == 'redis error ERR' && failed.attr('error.type').as_string() == 'ERR'
		&& failed.attr('db.response.status_code').as_string() == 'ERR', failed.description
	c.get(ctx, prefix + 'missing') or { assert err is redis.NilReply }
	got := exporter.spans().last()
	assert got.name == 'GET' && got.status == .unset, 'a nil reply failed its span'
	parent.end(none)
}

// The redis queue driver.

fn redis_driver(url string, block_for time.Duration) &redisqueue.Driver {
	opts := redis.parse_url(url) or { panic(err) }
	return redisqueue.new(redis.new_client(opts), block_for)
}

fn test_the_redis_driver_keeps_the_driver_contract() {
	url := redis_url() or { return }
	queuetest.test_driver(context.background(), queue.Driver(redis_driver(url, 0)), false)!
}

fn test_a_blocked_worker_takes_a_job_as_soon_as_its_pushed() {
	url := redis_url() or { return }
	mut d := redis_driver(url, 5 * time.second)
	name := 'blocking:${rand.ulid()}'
	mut pushed := &PushedAt{}
	spawn fn [url, name, mut pushed] () {
		time.sleep(200 * time.millisecond)
		pushed.at = time.now()
		mut other := redis_driver(url, 0)
		other.push(context.background(), name, 'job', 0) or { panic(err) }
	}()

	job, found := d.reserve(context.background(), [name])!
	took := time.now()
	assert found && job.payload() == 'job'
	assert took - pushed.at < time.second, 'reserve took the job ${took - pushed.at} after it was pushed, want it at once'

	// The token the wait popped went back, and the reservation took it, so
	// a second worker doesn't wake up to an empty queue.
	start := time.now()
	mut second := redis_driver(url, time.second)
	_, again := second.reserve(context.background(), [name])!
	assert !again
	assert time.now() - start >= 900 * time.millisecond, 'a second reserve returned after ${time.now() - start}, want it to wait out its block'
}

@[heap]
struct PushedAt {
mut:
	at time.Time
}

fn test_a_blocked_worker_stops_waiting_when_its_context_ends() {
	url := redis_url() or { return }
	mut d := redis_driver(url, time.minute)
	mut background := context.background()
	ctx, cancel := context.with_timeout(mut background, 200 * time.millisecond)
	defer {
		cancel()
	}

	start := time.now()
	if _, found := d.reserve(ctx, ['cancelled:${rand.ulid()}']) {
		assert false, 'reserve returned found=${found}, want the context\'s error'
	}
	assert time.now() - start < 2 * time.second, 'reserve returned after ${time.now() - start}, want it to stop with its context'
}

fn test_stale_notify_tokens_do_not_cause_busy_spin() {
	url := redis_url() or { return }
	opts := redis.parse_url(url)!
	mut client := redis.new_client(opts)
	defer {
		client.close() or {}
	}
	mut d := redisqueue.new(client, time.second)

	_, none_found := d.reserve(context.background(), [])!
	assert !none_found

	name := 'stale:${rand.ulid()}'
	client.do(context.background(), 'RPUSH', 'queues:{${name}}:notify', '1')!

	// Even with a stale notify token on an empty queue, reserve clears it
	// rather than pushing it back and spinning.
	d.reserve(context.background(), [name]) or {}
	start := time.now()
	_, found := d.reserve(context.background(), [name])!
	assert !found
	assert time.now() - start >= 900 * time.millisecond, 'reserve returned after ${time.now() - start} on an empty queue, want it to wait out its block'
}
