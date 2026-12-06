// The cache in an application, as the Go port's cache tests (memo_test.go,
// failover_test.go and the application's parts of cache_test.go) and
// cache_commands_test.go check it.
module laraveltest

import context
import os
import sync
import time
import laravel
import laravel.cache
import laravel.config
import laravel.console
import laravel.db
import laravel.db.sqlite
import laravel.log
import laravel.routing
import laravel.web

const cache_prefix = 'laravel_cache_'

fn cache_app(name string, own cache.Store, routes laravel.Routes) &Client {
	return new(laravel.Options{
		root:   os.join_path(os.temp_dir(), 'cache_${name}_${os.getpid()}')
		env:    {
			'APP_KEY': 'base64:AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE='
		}
		cache:  cache.Store(own)
		routes: routes
	}, Setup{})
}

fn test_a_memo_remembers_reads_for_the_rest_of_its_unit_of_work() {
	mut own := cache.new_memory_store()
	c := cache_app('memo', own, laravel.Routes{})
	ctx := c.context()
	cache.put(ctx, 'theme', 'dark', time.hour)!

	m := cache.memo()
	got, found := m.get[string](ctx, 'theme')!
	assert found && got == 'dark'
	_, missing := m.get[string](ctx, 'missing')!
	assert !missing

	// Writing behind the memo's back changes nothing it remembered, a hit
	// or a miss.
	own.put(ctx, cache_prefix + 'theme', '"light"'.bytes(), time.hour)!
	own.put(ctx, cache_prefix + 'missing', '"found"'.bytes(), time.hour)!
	again, _ := m.get[string](ctx, 'theme')!
	assert again == 'dark', 'the memo read ${again} again, want the remembered dark'
	assert !cache.memo().has(ctx, 'missing')!, "a second memo in the same unit of work didn't remember the miss"
	values := m.many[string](ctx, ['theme', 'missing'])!
	assert values.len == 1 && values['theme'] or { '' } == 'dark', 'many through the memo returned ${values}'

	// A write through the cache itself reaches the memo's next read.
	cache.put(ctx, 'theme', 'blue', time.hour)!
	written, _ := m.get[string](ctx, 'theme')!
	assert written == 'blue'
	cache.flush(ctx)!
	_, flushed := m.get[string](ctx, 'theme')!
	assert !flushed, 'the memo read a value after a flush'

	// Another unit of work starts with an empty memo.
	own.put(ctx, cache_prefix + 'theme', '"green"'.bytes(), time.hour)!
	fresh, _ := cache.memo().get[string](c.context(), 'theme')!
	assert fresh == 'green'
}

fn test_each_request_has_a_memo_of_its_own() {
	mut own := cache.new_memory_store()
	c := cache_app('memo_requests', own, laravel.Routes{
		api: fn [mut own] (mut route routing.Router, _ &config.Config) {
			route.get('/theme', fn [mut own] (mut r web.Request) web.Response {
				m := cache.memo()
				before, _ := m.get[string](r, 'theme') or { return web.fail(err) }
				own.put(r, cache_prefix + 'theme', '"${before}!"'.bytes(), time.hour) or {
					return web.fail(err)
				}
				after, _ := m.get[string](r, 'theme') or { return web.fail(err) }
				return web.text(before + ' ' + after)
			})
		}
	})
	cache.put(c.context(), 'theme', 'dark', time.hour)!
	c.get('/api/theme').assert_ok().assert_see('dark dark')
	c.get('/api/theme').assert_ok().assert_see('dark! dark!')
}

fn memo_without_app() string {
	mut message := &Message{}
	read_memo(mut message)
	return message.text
}

@[heap]
struct Message {
mut:
	text string
}

fn read_memo(mut message Message) {
	defer {
		if msg := recover() {
			message.text = msg.str()
		}
	}
	cache.new(cache.new_memory_store(), '').memo().get[string](context.background(), 'theme') or {}
}

fn test_a_memo_needs_the_applications_context() {
	msg := memo_without_app()
	assert msg.starts_with("cache.memo needs the application's context"), msg
}

struct WarmCache {}

fn (w WarmCache) name() string {
	return 'cache:warm'
}

fn (w WarmCache) description() string {
	return 'Cache a greeting'
}

fn (w WarmCache) run(ctx context.Context, mut _ console.Console) ! {
	cache.put(ctx, 'greeting', 'hello', time.hour)!
}

fn get_without_app() string {
	mut message := &Message{}
	read_plain(mut message)
	return message.text
}

fn read_plain(mut message Message) {
	defer {
		if msg := recover() {
			message.text = msg.str()
		}
	}
	cache.get[string](context.background(), 'greeting') or {}
}

fn test_the_applications_cache_is_reached_from_a_command_and_a_tests_context() {
	mut own := cache.new_memory_store()
	c := new(laravel.Options{
		root:     os.join_path(os.temp_dir(), 'cache_command_${os.getpid()}')
		cache:    cache.Store(own)
		commands: [console.Command(WarmCache{})]
	}, Setup{})

	c.command('cache:warm').assert_successful()

	ctx := c.context()
	greeting, found := cache.get[string](ctx, 'greeting')!
	assert found && greeting == 'hello'
	raw, _ := own.get(ctx, cache_prefix + 'greeting')!
	assert raw.bytestr() == '"hello"'
	assert cache.lock('reports', time.minute).acquire(ctx)!
	assert !own.acquire_lock(ctx, cache_prefix + 'reports', 'another owner', time.minute)!, "the lock wasn't held in the application's store"
	cache.force_release_lock(ctx, 'reports')!
	assert cache.lock('reports', time.minute).acquire(ctx)!

	msg := get_without_app()
	assert msg.starts_with("cache.get needs the application's context"), msg
}

// Logged collects what a logger writes.
@[heap]
struct Logged {
mut:
	mu   sync.Mutex
	text string
}

fn (mut l Logged) write(buf []u8) !int {
	l.mu.lock()
	l.text += buf.bytestr()
	l.mu.unlock()
	return buf.len
}

fn (mut l Logged) all() string {
	l.mu.lock()
	defer {
		l.mu.unlock()
	}
	return l.text
}

fn test_the_cache_logs_each_key_without_its_prefix_or_value() {
	mut logs := &Logged{}
	logger := log.new(log.new_text_handler(logs, level: log.level_debug))
	ctx := cache.with_caches(log.with_logger(context.background(), logger), &cache.Caches{
		default_cache: cache.new(cache.new_memory_store(), 'app_')
	})
	cache.remember(ctx, 'users:count', time.minute, fn (_ context.Context) !int {
		return 42
	})!
	cache.get[int](ctx, 'users:count')!
	cache.forget(ctx, 'users:count')!
	lines := logs.all().split_into_lines().map(it.all_after('level='))
	assert lines == [
		'DEBUG msg="cache missed" store=memory key=users:count',
		'DEBUG msg="cache written" store=memory key=users:count',
		'DEBUG msg="cache hit" store=memory key=users:count',
		'DEBUG msg="cache forgotten" store=memory key=users:count',
	], logs.all()
}

fn test_cache_store_and_named_reach_the_applications_own_stores() {
	mut memcached, mut reports := cache.new_memory_store(), cache.new_memory_store()
	c := new(laravel.Options{
		root:         os.join_path(os.temp_dir(), 'cache_named_${os.getpid()}')
		env:          {
			'CACHE_STORE': 'memcached'
		}
		cache_stores: {
			'memcached': cache.Store(memcached)
			'reports':   reports
		}
	}, Setup{})
	ctx := c.context()
	cache.put(ctx, 'theme', 'dark', time.minute)!
	cache.use('reports').put(ctx, 'monthly', 'ready', time.minute)!
	theme, _ := memcached.get(ctx, cache_prefix + 'theme')!
	assert theme.bytestr() == '"dark"'
	monthly, _ := reports.get(ctx, cache_prefix + 'monthly')!
	assert monthly.bytestr() == '"ready"'

	problems := startup_problem(laravel.Options{
		root: os.temp_dir()
		env:  {
			'CACHE_STORE': 'nowhere'
		}
	})
	assert problems.contains('CACHE_STORE is set to "nowhere", which isn\'t a cache store: use memory, database, redis, failover, or discard, or set Options.cache to a store of your own'), problems
}

// Flaky is a memory store that fails every call while it's down, and
// counts the calls it gets.
@[heap]
struct Flaky {
mut:
	store &cache.MemoryStore = cache.new_memory_store()
	mu    &sync.Mutex        = sync.new_mutex()
	down  bool
	calls int
}

fn (mut f Flaky) check() ! {
	f.mu.lock()
	defer {
		f.mu.unlock()
	}
	f.calls++
	if f.down {
		return error('connection refused')
	}
}

fn (mut f Flaky) set_down(down bool) {
	f.mu.lock()
	f.down = down
	f.mu.unlock()
}

fn (mut f Flaky) count() int {
	f.mu.lock()
	defer {
		f.mu.unlock()
	}
	return f.calls
}

pub fn (mut f Flaky) get(ctx context.Context, key string) !([]u8, bool) {
	f.check()!
	return f.store.get(ctx, key)
}

pub fn (mut f Flaky) put(ctx context.Context, key string, value []u8, ttl time.Duration) ! {
	f.check()!
	f.store.put(ctx, key, value, ttl)!
}

pub fn (mut f Flaky) compare_and_swap(ctx context.Context, key string, old ?[]u8, value []u8, ttl time.Duration) !bool {
	return f.store.compare_and_swap(ctx, key, old, value, ttl)
}

pub fn (mut f Flaky) increment(ctx context.Context, key string, by i64) !(i64, bool) {
	f.check()!
	return f.store.increment(ctx, key, by)
}

pub fn (mut f Flaky) forget(ctx context.Context, key string) ! {
	f.store.forget(ctx, key)!
}

pub fn (mut f Flaky) flush(ctx context.Context) ! {
	f.store.flush(ctx)!
}

pub fn (mut f Flaky) acquire_lock(ctx context.Context, name string, owner string, ttl time.Duration) !bool {
	f.check()!
	return f.store.acquire_lock(ctx, name, owner, ttl)
}

pub fn (mut f Flaky) release_lock(ctx context.Context, name string, owner string) !bool {
	return f.store.release_lock(ctx, name, owner)
}

pub fn (mut f Flaky) lock_owner(ctx context.Context, name string) !string {
	return f.store.lock_owner(ctx, name)
}

fn test_the_failover_store_moves_on_while_a_store_is_down() {
	mut logs := &Logged{}
	mut primary := &Flaky{}
	backup := cache.new_memory_store()
	mut c := new(laravel.Options{
		root:   os.join_path(os.temp_dir(), 'cache_failover_${os.getpid()}')
		logger: log.new(log.new_text_handler(logs))
		cache:  cache.Store(cache.new_failover_store(primary, backup))
	}, Setup{})
	c.freeze()
	ctx := c.context()

	primary.set_down(true)
	cache.put(ctx, 'theme', 'dark', time.hour)!
	got, _ := cache.get[string](ctx, 'theme')!
	assert got == 'dark'
	assert primary.count() == 1, 'the down store was tried ${primary.count()} times within its cooldown, want once'
	assert logs.all().count('connection refused') == 1, logs.all()

	if _ := cache.lock('reports', time.minute).acquire(ctx) {
		assert false, 'a lock was acquired during the outage'
	} else {
		assert err.msg() == 'connection refused'
	}

	cache.put(ctx, 'name', 'Taylor', time.hour)!
	if _, _ := cache.increment(ctx, 'name', 1) {
		assert false, 'incrementing text worked'
	} else {
		assert err is cache.NotInteger, err.msg()
	}

	primary.set_down(false)
	c.travel(11 * time.second)
	cache.put(ctx, 'theme', 'light', time.hour)!
	value, _ := primary.store.get(ctx, cache_prefix + 'theme')!
	assert value.bytestr() == '"light"', 'after its cooldown, the recovered store holds ${value.bytestr()}'
}

fn test_the_failover_store_always_tries_its_last_store() {
	mut first, mut last := &Flaky{}, &Flaky{}
	first.set_down(true)
	last.set_down(true)
	c := cache.new(cache.new_failover_store(first, last), 'app_')
	for _ in 0 .. 2 {
		c.put(context.background(), 'theme', 'dark', time.hour) or {
			assert err.msg().contains('connection refused')
			continue
		}
		assert false, 'put worked during a full outage'
	}
	assert last.count() == 2, 'the last store was tried ${last.count()} times, want every time'
}

fn test_flexible_refresh_runs_in_the_background_of_a_request() {
	mut logs := &Logged{}
	mut c := new(laravel.Options{
		root:   os.join_path(os.temp_dir(), 'cache_flexible_${os.getpid()}')
		logger: log.new(log.new_text_handler(logs))
		routes: laravel.Routes{
			api: fn (mut route routing.Router, _ &config.Config) {
				route.get('/weather', fn (mut r web.Request) web.Response {
					mode := r.query_value('mode')
					got := cache.flexible(r, 'weather', time.minute, time.hour, fn [mode] (_ context.Context) !string {
						return match mode {
							'fail' { error('the API is down') }
							'panic' { panic('boom') }
							'ok' { 'cloudy' }
							else { 'sunny' }
						}
					}) or { return web.fail(err) }
					return web.text(got)
				})
			}
		}
	}, Setup{})
	c.freeze()
	c.get('/api/weather').assert_ok().assert_see('sunny')
	c.travel(2 * time.minute)

	c.get('/api/weather?mode=fail').assert_ok().assert_see('sunny')
	cache.wait(c.context())
	assert logs.all().contains('refreshing the cache key weather failed: the API is down'), logs.all()

	c.get('/api/weather?mode=panic').assert_ok().assert_see('sunny')
	cache.wait(c.context())
	assert logs.all().contains('refreshing the cache key weather panicked: boom'), logs.all()

	c.get('/api/weather?mode=ok').assert_ok().assert_see('sunny')
	cache.wait(c.context())
	got, found := cache.get[string](c.context(), 'weather')!
	assert found && got == 'cloudy', 'after the request, the cache holds ${got}'
}

fn database_cache_app(name string) &Client {
	root := os.join_path(os.temp_dir(), 'cache_db_${name}_${os.getpid()}')
	c := new(laravel.Options{
		root:    root
		env:     {
			'DATABASE_URL': 'sqlite::memory:'
			'APP_KEY':      'base64:AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE='
		}
		drivers: [sqlite.driver]
	}, Setup{})
	ctx := c.context()
	db.exec(ctx, 'create table cache ("key" varchar(255) primary key, value text not null, expiration datetime not null)') or {
		panic(err)
	}
	db.exec(ctx, 'create table cache_locks ("key" varchar(255) primary key, owner varchar(255) not null, expiration datetime not null)') or {
		panic(err)
	}
	return c
}

fn test_cache_clear_empties_the_store_it_is_given() {
	c := database_cache_app('clear')
	ctx := c.context()
	cache.put(ctx, 'greeting', 'hello', time.hour)!
	cache.use('database').put(ctx, 'report', 'monthly', time.hour)!

	res := c.command('cache:clear database').assert_successful()
	assert res.stderr.contains('Cache store `database` cleared.'), res.stderr
	assert !cache.use('database').has(ctx, 'report')!, 'cache:clear database kept the value'
	assert cache.has(ctx, 'greeting')!, 'cache:clear database emptied the memory store too'

	failed := c.command('cache:clear nowhere').assert_failed()
	assert failed.stderr.contains('"nowhere", which isn\'t a cache store'), failed.stderr
}

fn test_cache_prune_deletes_expired_rows() {
	c := database_cache_app('prune')
	ctx := c.context()
	store := cache.use('database')
	store.put(ctx, 'stale', 'old', time.minute)!
	store.put(ctx, 'fresh', 'new', time.hour)!
	db.exec(ctx, "update cache set expiration = '2000-01-01 00:00:00' where key like '%stale'")!

	res := c.command('cache:prune database').assert_successful()
	assert res.stderr.contains('Expired entries pruned from cache store `database`.'), res.stderr
	assert db.table('cache').count(ctx)! == 1

	memory := c.command('cache:prune').assert_successful()
	assert memory.stderr.contains("Cache store `memory` expires its entries itself, so there's nothing to prune."), memory.stderr
}

// startup_problem returns why an application doesn't start, or ''.
fn startup_problem(opts laravel.Options) string {
	try_new(opts, Setup{}) or { return err.msg() }
	return ''
}
