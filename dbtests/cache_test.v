module main

import context
import os
import sync
import time
import laravel.cache
import laravel.redis
import laravel.date
import laravel.db
import laravel.db.mysql
import laravel.db.postgres
import laravel.db.sqlite
import laravel.rate

// The Go port's cache/cache_test.go and cache/lock_test.go: each test runs
// on a memory store, and on a database store on SQLite and on each server
// whose URL is set.

struct CacheDatabase {
	name string
	url  string
}

fn cache_databases() []CacheDatabase {
	return [CacheDatabase{'sqlite', 'sqlite::memory:'},
		CacheDatabase{'postgres', os.getenv('LARAVEL_TEST_POSTGRES_URL')},
		CacheDatabase{'mysql', os.getenv('LARAVEL_TEST_MYSQL_URL')},
		CacheDatabase{'mariadb', os.getenv('LARAVEL_TEST_MARIADB_URL')}]
}

// Expirer makes every value and lock expire, as time passing would.
@[heap]
struct Expirer {
mut:
	clock &date.Clock = unsafe { nil }
	redis []&redis.Client
}

fn (mut e Expirer) expire(ctx context.Context) {
	if !isnil(e.clock) {
		e.clock.stop_at(e.clock.now().add(time.hour))
		return
	}
	if e.redis.len > 0 {
		for mut client in e.redis {
			client.flush_db(ctx) or { panic(err) }
		}
		return
	}
	for table in ['cachetest_cache', 'cachetest_locks'] {
		db.exec(ctx, 'update ${table} set expiration = ?', time.now().add(-time.second)) or {
			panic(err)
		}
	}
}

type CacheTest = fn (ctx context.Context, c &cache.Cache, mut e Expirer) !

fn each_cache(test CacheTest) ! {
	mut clock := date.new_clock()
	clock.stop_at(time.now())
	mut memory := Expirer{
		clock: clock
	}
	test(date.with_clock(context.background(), clock), cache.new(cache.new_memory_store(), 'app_'), mut
		memory) or { return error('memory: ${err.msg()}') }
	for d in cache_databases() {
		if d.url == '' {
			continue
		}
		ctx := open_cache_database(d.url)!
		mut expirer := Expirer{}
		test(ctx, cache.new(cache.new_database_store('', 'cachetest_cache', '', 'cachetest_locks'),
			'app_'), mut expirer) or { return error('${d.name}: ${err.msg()}') }
	}
	url := os.getenv('LARAVEL_TEST_REDIS_URL')
	if url != '' {
		// Databases 12 and 13 are these tests' alone.
		opts := redis.parse_url(url)!
		values := redis.new_client(redis.Options{
			...opts
			db: 12
		})
		locks := redis.new_client(redis.Options{
			...opts
			db: 13
		})
		mut expirer := Expirer{
			redis: [values, locks]
		}
		expirer.expire(context.background())
		test(context.background(), cache.new(redis.new_cache_store(values, locks), 'app_'), mut
			expirer) or { return error('redis: ${err.msg()}') }
		mut v := values
		mut l := locks
		v.close() or {}
		l.close() or {}
	}
}

// open_cache_database opens a database with the cache's test tables.
fn open_cache_database(url string) !context.Context {
	database := db.open(
		drivers:     [sqlite.driver, postgres.driver, mysql.driver]
		connections: {
			'default': db.Connection{
				url: url
			}
		}
	)!
	ctx := db.with_database(context.background(), database)
	dialect := db.dialect_of(ctx)!
	value, datetime := match dialect {
		.postgres { 'text', 'timestamp(6)' }
		.mysql, .mariadb { 'mediumtext', 'datetime(6)' }
		else { 'text', 'datetime' }
	}
	key := if dialect in [.mysql, .mariadb] { '`key`' } else { '"key"' }
	for statement in [
		'drop table if exists cachetest_cache',
		'drop table if exists cachetest_locks',
		'create table cachetest_cache (${key} varchar(255) primary key, value ${value} not null, expiration ${datetime} not null)',
		'create table cachetest_locks (${key} varchar(255) primary key, owner varchar(255) not null, expiration ${datetime} not null)',
	] {
		db.exec(ctx, statement)!
	}
	return ctx
}

struct Profile {
	name  string
	posts int
}

fn test_values_read_back_as_the_type_asked_for() {
	each_cache(fn (ctx context.Context, c &cache.Cache, mut e Expirer) ! {
		c.put(ctx, 'user:1', Profile{'Taylor', 12}, time.minute)!
		got, found := c.get[Profile](ctx, 'user:1')!
		assert found && got == Profile{'Taylor', 12}, 'get returned ${got}, ${found}'
		if _, _ := c.get[int](ctx, 'user:1') {
			return error('a profile read as an int, want an error')
		}
		_, missing := c.get[string](ctx, 'user:2')!
		assert !missing, 'a missing key was found'
		c.forget(ctx, 'user:1')!
		assert !c.has(ctx, 'user:1')!, 'a forgotten key has a value'
		c.put(ctx, 'user:1', 'Taylor', time.minute)!
		e.expire(ctx)
		assert !c.has(ctx, 'user:1')!, 'an expired key has a value'
	})!
}

@[heap]
struct Wins {
mut:
	mu    &sync.Mutex = sync.new_mutex()
	count int
	errs  []string
}

fn (mut w Wins) add(won bool, failed string) {
	w.mu.lock()
	if won {
		w.count++
	}
	if failed != '' {
		w.errs << failed
	}
	w.mu.unlock()
}

fn test_the_first_add_wins_and_an_expired_value_can_be_added_again() {
	each_cache(fn (ctx context.Context, c &cache.Cache, mut e Expirer) ! {
		mut wins := &Wins{}
		mut threads := []thread{}
		for i in 0 .. 8 {
			threads << spawn fn [ctx, c, i, mut wins] () {
				added := c.add(ctx, 'report:started', i, time.minute) or {
					wins.add(false, err.msg())
					return
				}
				wins.add(added, '')
			}()
		}
		threads.wait()
		assert wins.errs.len == 0, wins.errs.str()
		assert wins.count == 1, '${wins.count} adds won, want 1'
		e.expire(ctx)
		assert c.add(ctx, 'report:started', 99, time.minute)!, 'adding over an expired value failed'
		got, _ := c.get[int](ctx, 'report:started')!
		assert got == 99
	})!
}

fn test_compare_and_swap_writes_only_over_the_expected_value() {
	each_cache(fn (ctx context.Context, c &cache.Cache, mut e Expirer) ! {
		c.put(ctx, 'version', 1, time.minute)!
		assert !c.compare_and_swap(ctx, 'version', 2, 3, time.minute)!, 'a swap over the wrong value'
		assert c.compare_and_swap(ctx, 'version', 1, 2, time.minute)!, 'a swap over the right value failed'
		assert c.compare_and_swap(ctx, 'version', 2, 2, time.minute)!, 'a swap that writes the same value failed'
		got, _ := c.get[int](ctx, 'version')!
		assert got == 2
		c.put(ctx, 'status', 'Pending', time.minute)!
		assert !c.compare_and_swap(ctx, 'status', 'pending', 'shipped', time.minute)!, 'a swap over a value that differs only in case'
		e.expire(ctx)
		assert !c.compare_and_swap(ctx, 'version', 2, 3, time.minute)!, 'a swap over an expired value'
	})!
}

fn test_increments_that_race_add_up() {
	each_cache(fn (ctx context.Context, c &cache.Cache, mut e Expirer) ! {
		_, found := c.increment(ctx, 'hits', 1)!
		assert !found, 'incrementing a missing key found it'
		mut wins := &Wins{}
		mut threads := []thread{}
		for _ in 0 .. 20 {
			threads << spawn fn [ctx, c, mut wins] () {
				c.increment_or_add(ctx, 'hits', 2, time.minute) or { wins.add(false, err.msg()) }
			}()
		}
		threads.wait()
		assert wins.errs.len == 0, wins.errs.str()
		total, ok := c.increment(ctx, 'hits', -5)!
		assert ok && total == 35, 'the counter is ${total}, want 20 × 2 - 5 = 35'
		c.put(ctx, 'name', 'Taylor', time.minute)!
		if _, _ := c.increment(ctx, 'name', 1) {
			return error('incrementing text worked')
		} else {
			assert err is cache.NotInteger, 'incrementing text failed with ${err}'
		}
		e.expire(ctx)
		assert c.increment_or_add(ctx, 'hits', 1, time.minute)! == 1, 'an expired counter started again'
		assert c.increment_or_add(ctx, 'gone', 4, 0)! == 4
		assert !c.has(ctx, 'gone')!, 'a counter added for no time was stored'
	})!
}

@[heap]
struct Calls {
mut:
	mu sync.Mutex
	n  int
}

fn (mut c Calls) add() int {
	c.mu.lock()
	c.n++
	n := c.n
	c.mu.unlock()
	return n
}

fn (mut c Calls) count() int {
	c.mu.lock()
	defer {
		c.mu.unlock()
	}
	return c.n
}

fn test_remember_calls_the_function_only_on_a_miss() {
	each_cache(fn (ctx context.Context, c &cache.Cache, mut e Expirer) ! {
		mut calls := &Calls{}
		for _ in 0 .. 2 {
			got := c.remember(ctx, 'users:count', time.minute, fn [mut calls] (_ context.Context) !int {
				calls.add()
				return 42
			})!
			assert got == 42
		}
		assert calls.count() == 1, 'the function ran ${calls.count()} times, want 1'
		if _ := c.remember(ctx, 'weather', time.minute, fn (_ context.Context) !string {
			return error('the API is down')
		})
		{
			return error('remember hid the function error')
		}
		assert !c.has(ctx, 'weather')!, 'remember stored the result of a function that failed'
		// A value of another type, such as one cached before a deploy,
		// counts as missing.
		got := c.remember(ctx, 'users:count', time.minute, fn (_ context.Context) !string {
			return 'many'
		})!
		assert got == 'many'
	})!
}

fn test_pull_returns_a_value_and_removes_it() {
	each_cache(fn (ctx context.Context, c &cache.Cache, mut e Expirer) ! {
		c.put(ctx, 'coupon', 'WELCOME10', time.minute)!
		got, found := c.pull[string](ctx, 'coupon')!
		assert found && got == 'WELCOME10'
		_, again := c.pull[string](ctx, 'coupon')!
		assert !again, 'a second pull found the value'
	})!
}

fn test_many_reads_and_put_many_writes_several_keys() {
	each_cache(fn (ctx context.Context, c &cache.Cache, mut e Expirer) ! {
		c.put_many(ctx, {
			'user:1': Profile{'Taylor', 3}
			'user:2': Profile{'Abigail', 0}
		}, time.minute)!
		c.put(ctx, 'user:3:name', 'Nuno', time.minute)!
		got := c.many[Profile](ctx, ['user:2', 'missing', 'user:1'])!
		assert got.len == 2 && got['user:1'] or { Profile{} } == Profile{'Taylor', 3}
			&& got['user:2'] or { Profile{} } == Profile{'Abigail', 0}, 'many returned ${got}'
		one, found := c.get[Profile](ctx, 'user:1')!
		assert found && one.name == 'Taylor'
		if _ := c.many[Profile](ctx, ['user:1', 'user:3:name']) {
			return error('many read a string as a profile')
		} else {
			assert err.msg().contains('user:3:name'), err.msg()
		}
		e.expire(ctx)
		assert c.many[Profile](ctx, ['user:1', 'user:2'])!.len == 0
	})!
}

fn test_touch_keeps_the_value_and_only_an_existing_one() {
	each_cache(fn (ctx context.Context, c &cache.Cache, mut e Expirer) ! {
		c.put(ctx, 'report', 'monthly', time.minute)!
		assert c.touch(ctx, 'report', time.hour)!, 'touching a value failed'
		got, _ := c.get[string](ctx, 'report')!
		assert got == 'monthly'
		assert !c.touch(ctx, 'missing', time.hour)!, 'touching a missing key worked'
		assert c.touch(ctx, 'report', 0)!, 'touching with no lifetime failed'
		assert !c.has(ctx, 'report')!, 'touching with no lifetime kept the value'
		c.put(ctx, 'report', 'monthly', time.minute)!
		e.expire(ctx)
		assert !c.touch(ctx, 'report', time.hour)!, 'touching an expired value worked'
	})!
}

fn test_prefixes_keep_applications_apart() {
	each_cache(fn (ctx context.Context, c &cache.Cache, mut e Expirer) ! {
		other := cache.new(c.store(), 'other_')
		c.put(ctx, 'name', 'Taylor', time.minute)!
		assert !other.has(ctx, 'name')!, 'a cache with another prefix read the value'
		other.flush(ctx)!
		assert !c.has(ctx, 'name')!, 'flushing left a value in the store'
	})!
}

fn test_a_lock_has_one_owner_at_a_time() {
	each_cache(fn (ctx context.Context, c &cache.Cache, mut e Expirer) ! {
		first, second := c.lock('reports', time.minute), c.lock('reports', time.minute)
		assert first.acquire(ctx)!
		assert first.acquire(ctx)!, 'the owner acquiring its lock again failed'
		assert !second.acquire(ctx)!, 'a second owner acquired a held lock'
		assert !second.release(ctx)!, 'another owner released the lock'
		assert c.restore_lock('reports', first.owner()).release(ctx)!, "the restored owner's release failed"
		assert second.acquire(ctx)!, 'acquiring a released lock failed'
		first.force_release(ctx)!
		assert first.acquire(ctx)!, 'a lock was held after a force release'
		e.expire(ctx)
		assert second.acquire(ctx)!, 'acquiring an expired lock failed'
		assert second.release(ctx)!
	})!
}

fn test_only_the_owner_refreshes_a_lock() {
	each_cache(fn (ctx context.Context, c &cache.Cache, mut e Expirer) ! {
		owner, other := c.lock('reports', time.minute), c.lock('reports', time.minute)
		assert owner.acquire(ctx)!
		assert owner.refresh(ctx)!, "the owner's refresh failed"
		assert !other.refresh(ctx)!, "another owner's refresh worked"
		if _ := c.restore_lock('reports', owner.owner()).refresh(ctx) {
			return error('a restored lock refreshed, want an error, since it has no lifetime')
		}
		e.expire(ctx)
		assert other.acquire(ctx)!
		assert !owner.refresh(ctx)!, 'refreshing a lock someone else took after it expired worked'
	})!
}

fn test_block_waits_for_a_lock_and_then_gives_up() {
	each_cache(fn (ctx context.Context, c &cache.Cache, mut e Expirer) ! {
		holder := c.lock('invoices', time.minute)
		assert holder.acquire(ctx)!
		c.lock('invoices', time.minute).block(ctx, 300 * time.millisecond) or {
			assert err is cache.LockTimeout && err.code() == 423, 'block failed with ${err}'
		}
		spawn fn [ctx, holder] () {
			time.sleep(100 * time.millisecond)
			holder.release(ctx) or { false }
		}()
		c.lock('invoices', time.minute).block(ctx, 5 * time.second)!
	})!
}

fn test_a_lock_reports_whether_it_is_held_and_by_whom() {
	each_cache(fn (ctx context.Context, c &cache.Cache, mut e Expirer) ! {
		owner, other := c.lock('reports', time.minute), c.lock('reports', time.minute)
		assert !owner.is_locked(ctx)!
		assert owner.acquire(ctx)!
		assert other.is_locked(ctx)!
		assert owner.is_owned(ctx)!
		assert !other.is_owned(ctx)!
		assert c.restore_lock('reports', owner.owner()).is_owned(ctx)!
		e.expire(ctx)
		assert !owner.is_locked(ctx)!, 'an expired lock is locked'
	})!
}

fn test_a_restored_lock_refreshes_for_the_lifetime_it_is_given() {
	each_cache(fn (ctx context.Context, c &cache.Cache, mut e Expirer) ! {
		held := c.lock('processing', time.minute)
		assert held.acquire(ctx)!
		assert c.restore_lock('processing', held.owner()).refresh_for(ctx, time.hour)!
		assert !c.restore_lock('processing', 'someone else').refresh_for(ctx, time.hour)!
	})!
}

fn test_a_restored_lock_with_no_owner_cannot_release_or_refresh() {
	each_cache(fn (ctx context.Context, c &cache.Cache, mut e Expirer) ! {
		holder := c.lock('reports', time.minute)
		assert holder.acquire(ctx)!
		empty := c.restore_lock('reports', '')
		assert !empty.release(ctx)!
		assert holder.is_owned(ctx)!, 'the holder lost its lock after an empty-owner release'
		assert !empty.refresh_for(ctx, time.minute)!
		empty.force_release(ctx)!
		assert !empty.refresh_for(ctx, time.minute)!
		assert holder.acquire(ctx)!
	})!
}

@[heap]
struct Flag {
mut:
	set bool
}

fn test_atomic_lock_run_and_block_run() {
	each_cache(fn (ctx context.Context, c &cache.Cache, mut e Expirer) ! {
		mut called := &Flag{}
		ran := c.lock('job:1', time.minute).run(ctx, fn [mut called] (_ context.Context) ! {
			called.set = true
		})!
		assert ran && called.set
		assert !c.lock('job:1', time.minute).is_locked(ctx)!, 'the lock was still held after run returned'

		holder := c.lock('job:2', time.minute)
		assert holder.acquire(ctx)!
		called.set = false
		ran2 := c.lock('job:2', time.minute).run(ctx, fn [mut called] (_ context.Context) ! {
			called.set = true
		})!
		assert !ran2 && !called.set
		holder.release(ctx)!

		run_panicking(ctx, c)
		assert !c.lock('job:panic', time.minute).is_locked(ctx)!, 'the lock was still held after a panicking run'

		holder3 := c.lock('job:3', time.minute)
		assert holder3.acquire(ctx)!
		spawn fn [ctx, holder3] () {
			time.sleep(50 * time.millisecond)
			holder3.release(ctx) or { false }
		}()
		called.set = false
		c.lock('job:3', time.minute).block_run(ctx, time.second, fn [mut called] (_ context.Context) ! {
			called.set = true
		})!
		assert called.set
		assert !c.lock('job:3', time.minute).is_locked(ctx)!

		holder4 := c.lock('job:4', time.minute)
		holder4.acquire(ctx)!
		c.lock('job:4', time.minute).block_run(ctx, 20 * time.millisecond, fn (_ context.Context) ! {}) or {
			assert err is cache.LockTimeout, 'block_run failed with ${err}'
		}
		holder4.release(ctx)!
	})!
}

fn run_panicking(ctx context.Context, c &cache.Cache) {
	defer {
		recover()
	}
	c.lock('job:panic', time.minute).run(ctx, fn (_ context.Context) ! {
		panic('boom')
	}) or {}
}

fn test_a_database_value_lives_at_least_its_lifetime_on_a_connection_of_whole_seconds() {
	database := db.open(
		drivers:     [sqlite.driver]
		connections: {
			'default': db.Connection{
				url:            'sqlite::memory:'
				time_precision: 0
			}
		}
	)!
	ctx := db.with_database(context.background(), database)
	db.exec(ctx, 'create table cache ("key" varchar(255) primary key, value text not null, expiration datetime not null)')!
	db.exec(ctx, 'create table cache_locks ("key" varchar(255) primary key, owner varchar(255) not null, expiration datetime not null)')!
	c := cache.new(cache.new_database_store('', 'cache', '', 'cache_locks'), '')
	before := time.now()
	c.put(ctx, 'invoice', 'paid', 1500 * time.millisecond)!
	expirations := db.table('cache').pluck[time.Time](ctx, 'expiration')!
	assert expirations.len == 1
	at := expirations[0]
	assert at >= before.add(1500 * time.millisecond) && at.nanosecond == 0, 'the value expires at ${at}, want a whole second 1.5s after ${before} or later'
}

fn test_database_cache_writes_join_the_callers_transaction() {
	for d in cache_databases() {
		if d.url == '' {
			continue
		}
		url := if d.name == 'sqlite' {
			'sqlite:' + os.join_path(os.temp_dir(), 'cachetest_${os.getpid()}.sqlite')
		} else {
			d.url
		}
		os.rm(url.all_after('sqlite:')) or {}
		ctx := open_cache_database(url)!
		c := cache.new(cache.new_database_store('', 'cachetest_cache', '', 'cachetest_locks'),
			'app_')
		db.transaction(ctx, fn [c] (ctx context.Context) ! {
			db.exec(ctx, "insert into cachetest_locks values ('held', 'someone', '2000-01-01 00:00:00')")!
			c.put(ctx, 'user:1', 'Taylor', time.minute)!
			hits := c.increment_or_add(ctx, 'hits', 1, time.minute)!
			assert hits == 1
			assert c.has(ctx, 'user:1')!, "the transaction doesn't see its own write"
			return error('rolled back')
		}) or { assert err.msg() == 'rolled back', '${d.name}: ${err}' }
		assert !c.has(ctx, 'user:1')!, '${d.name}: the value outlived the rolled back transaction'
	}
}

fn test_database_locks_stay_outside_the_callers_transaction() {
	for d in cache_databases() {
		if d.url == '' || d.name == 'sqlite' {
			continue
		}
		ctx := open_cache_database(d.url)!
		c := cache.new(cache.new_database_store('', 'cachetest_cache', '', 'cachetest_locks'),
			'app_')
		held := c.lock('invoices', time.minute)
		db.transaction(ctx, fn [c, held] (tctx context.Context) ! {
			assert held.acquire(tctx)!
			return error('rolled back')
		}) or { assert err.msg() == 'rolled back', '${d.name}: ${err}' }
		assert held.is_owned(ctx)!, '${d.name}: after the rollback, the lock is not owned'
		db.transaction(ctx, fn [c, held, ctx] (tctx context.Context) ! {
			assert held.release(tctx)!
			assert !c.lock('invoices', time.minute).is_locked(ctx)!, 'another context sees the lock as held'
			return error('rolled back')
		}) or { assert err.msg() == 'rolled back', '${d.name}: ${err}' }
		assert !held.is_locked(ctx)!, '${d.name}: after the rollback, the lock is held'
	}
}

fn test_prune_deletes_expired_rows_at_once() {
	ctx := open_cache_database('sqlite::memory:')!
	c := cache.new(cache.new_database_store('', 'cachetest_cache', '', 'cachetest_locks'), 'app_')
	c.put(ctx, 'stale', 'old', time.minute)!
	c.put(ctx, 'fresh', 'new', time.hour)!
	assert c.lock('stale-lock', time.minute).acquire(ctx)!
	db.exec(ctx, "update cachetest_cache set expiration = '2000-01-01 00:00:00' where key = 'app_stale'")!
	db.exec(ctx, "update cachetest_locks set expiration = '2000-01-01 00:00:00'")!
	assert c.prune(ctx)!, 'the database store does not prune'
	assert db.select[string](ctx, 'select key from cachetest_cache')! == ['app_fresh']
	assert db.select[string](ctx, 'select key from cachetest_locks')!.len == 0
	assert !cache.new(cache.new_memory_store(), '').prune(ctx)!, 'the memory store prunes'
}

fn test_flexible_serves_a_stale_value_while_one_caller_refreshes_it() {
	mut clock := date.new_clock()
	clock.stop_at(time.now())
	ctx := date.with_clock(context.background(), clock)
	c := cache.new(cache.new_memory_store(), 'app_')
	mut calls := &Calls{}
	release := chan bool{}
	count := fn [mut calls, release] (_ context.Context) !i64 {
		n := calls.add()
		if n == 2 {
			// Hold the refresh until every stale caller has asked.
			_ := <-release
		}
		return i64(n)
	}
	assert c.flexible(ctx, 'posts:count', 5 * time.minute, 10 * time.minute, count)! == 1
	clock.stop_at(clock.now().add(4 * time.minute))
	assert c.flexible(ctx, 'posts:count', 5 * time.minute, 10 * time.minute, count)! == 1
	assert calls.count() == 1
	// Stale: every caller gets the old value at once, and one refresh
	// replaces it.
	clock.stop_at(clock.now().add(2 * time.minute))
	for _ in 0 .. 4 {
		assert c.flexible(ctx, 'posts:count', 5 * time.minute, 10 * time.minute, count)! == 1
	}
	release.close()
	c.wait()
	assert calls.count() == 2, 'the function ran ${calls.count()} times, want 2'
	assert c.flexible(ctx, 'posts:count', 5 * time.minute, 10 * time.minute, count)! == 2
	// Past stale, the value is gone, and the caller waits for a new one.
	clock.stop_at(clock.now().add(11 * time.minute))
	assert c.flexible(ctx, 'posts:count', 5 * time.minute, 10 * time.minute, count)! == 3
}

fn test_flexible_refreshes_outside_the_callers_transaction() {
	path := os.join_path(os.temp_dir(), 'cacheflex_${os.getpid()}.sqlite')
	os.rm(path) or {}
	database := db.open(
		drivers:     [sqlite.driver]
		connections: {
			'default': db.Connection{
				url: 'sqlite:' + path
			}
		}
	)!
	ctx := db.with_database(context.background(), database)
	c := cache.new(cache.new_memory_store(), 'app_')
	mut inside := &Flag{}
	c.flexible(ctx, 'posts:count', time.nanosecond, time.minute, fn (_ context.Context) !i64 {
		return 1
	})!
	time.sleep(time.millisecond)
	db.transaction(ctx, fn [c, mut inside] (tctx context.Context) ! {
		c.flexible(tctx, 'posts:count', time.nanosecond, time.minute, fn [mut inside] (rctx context.Context) !i64 {
			inside.set = db.in_transaction(rctx)
			return 2
		})!
	})!
	c.wait()
	assert !inside.set, "the refresh ran in the caller's transaction, which ends before it"
}

@[heap]
struct Allowed {
mut:
	mu    sync.Mutex
	count int
	errs  []string
}

// The Go port's rate/rate_test.go TestAttemptsThatRaceAllowExactlyTheLimit
// on the database store, as servers that share a database would count.
fn test_attempts_that_race_allow_exactly_the_limit() {
	for d in cache_databases() {
		if d.url == '' {
			continue
		}
		base := open_cache_database(d.url)!
		ctx := cache.with_caches(base, &cache.Caches{
			default_cache: cache.new(cache.new_database_store('', 'cachetest_cache', '',
				'cachetest_locks'), '')
		})
		mut allowed := &Allowed{}
		mut threads := []thread{}
		for _ in 0 .. 40 {
			threads << spawn fn [ctx, mut allowed] () {
				rate.attempt(ctx, 'signups', rate.per_minute(15)) or {
					if err !is rate.TooManyAttempts {
						allowed.mu.lock()
						allowed.errs << err.msg()
						allowed.mu.unlock()
					}
					return
				}
				allowed.mu.lock()
				allowed.count++
				allowed.mu.unlock()
			}()
		}
		threads.wait()
		assert allowed.errs.len == 0, '${d.name}: ${allowed.errs}'
		assert allowed.count == 15, '${d.name}: ${allowed.count} attempts were allowed, want 15'
	}
}
