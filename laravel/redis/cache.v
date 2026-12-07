module redis

import context
import time
import laravel.cache

// CacheStore keeps cached values in one Redis connection and locks in
// another, so flushing the cache keeps the locks.
pub struct CacheStore {
mut:
	values &Client
	locks  &Client
}

// new_cache_store returns a store of values and locks.
pub fn new_cache_store(values &Client, locks &Client) &CacheStore {
	return &CacheStore{
		values: values
		locks:  locks
	}
}

const increment_script = new_script("
if redis.call('exists', KEYS[1]) == 1 then
	redis.call('incrby', KEYS[1], ARGV[1])
	return redis.call('get', KEYS[1])
end
return false
")

const compare_and_swap_script = new_script("
local current = redis.call('get', KEYS[1])
if (ARGV[1] == '1' and current == ARGV[2]) or (ARGV[1] == '0' and not current) then
	redis.call('set', KEYS[1], ARGV[3], 'px', ARGV[4])
	return 1
end
return 0
")

const acquire_lock_script = new_script("
if redis.call('get', KEYS[1]) == ARGV[1] then
	return redis.call('pexpire', KEYS[1], ARGV[2])
end
if redis.call('set', KEYS[1], ARGV[1], 'nx', 'px', ARGV[2]) then
	return 1
end
return 0
")

const release_lock_script = new_script("
if redis.call('get', KEYS[1]) == ARGV[1] then
	return redis.call('del', KEYS[1])
end
return 0
")

pub fn (mut s CacheStore) get(ctx context.Context, key string) !([]u8, bool) {
	value := s.values.get(ctx, key) or {
		if err is NilReply {
			return []u8{}, false
		}
		return err
	}
	return value.bytes(), true
}

pub fn (mut s CacheStore) put(ctx context.Context, key string, value []u8, ttl time.Duration) ! {
	s.values.set(ctx, key, value.bytestr(), lifetime(ttl))!
}

// get_many reads every key in one pipeline and returns their values in
// the order of keys. A pipeline lets a Redis Cluster split the keys
// across its nodes, where MGET fails across hash slots.
pub fn (mut s CacheStore) get_many(ctx context.Context, keys []string) ![]cache.Found {
	mut commands := [][]string{cap: keys.len}
	for key in keys {
		commands << ['GET', key]
	}
	replies := s.values.pipeline(ctx, commands)!
	mut values := []cache.Found{cap: keys.len}
	for reply in replies {
		if failed := reply.err {
			if failed !is NilReply {
				return failed
			}
		}
		if reply.value is Null {
			values << cache.Found{}
			continue
		}
		values << cache.Found{
			value: reply.value.text()!.bytes()
			found: true
		}
	}
	return values
}

// put_many stores every value in one pipeline, each expiring after ttl.
pub fn (mut s CacheStore) put_many(ctx context.Context, values map[string][]u8, ttl time.Duration) ! {
	mut commands := [][]string{cap: values.len}
	for key, value in values {
		commands << set_command(key, value.bytestr(), ttl: lifetime(ttl))
	}
	for reply in s.values.pipeline(ctx, commands)! {
		if failed := reply.err {
			return failed
		}
	}
}

pub fn (mut s CacheStore) compare_and_swap(ctx context.Context, key string, old ?[]u8, value []u8, ttl time.Duration) !bool {
	mut compare := '0'
	mut previous := ''
	if o := old {
		compare = '1'
		previous = o.bytestr()
	}
	swapped := compare_and_swap_script.run(ctx, mut s.values, [key], compare, previous,
		value.bytestr(), milliseconds(lifetime(ttl)))!.int()!
	return swapped == 1
}

pub fn (mut s CacheStore) increment(ctx context.Context, key string, by i64) !(i64, bool) {
	total := increment_script.run(ctx, mut s.values, [key], by.str()) or {
		if err.msg().contains('not an integer') {
			return cache.NotInteger{}
		}
		return err
	}
	if total is Null {
		return 0, false
	}
	return total.int()!, true
}

pub fn (mut s CacheStore) forget(ctx context.Context, key string) ! {
	s.values.del(ctx, key)!
}

// flush empties the cache connection's database, or every master's of a
// cluster.
pub fn (mut s CacheStore) flush(ctx context.Context) ! {
	s.values.for_each_master(ctx, fn [ctx] (mut node Client) ! {
		node.flush_db(ctx)!
	})!
}

pub fn (mut s CacheStore) acquire_lock(ctx context.Context, name string, owner string, ttl time.Duration) !bool {
	acquired := acquire_lock_script.run(ctx, mut s.locks, [name], owner, milliseconds(lifetime(ttl)))!.int()!
	return acquired == 1
}

pub fn (mut s CacheStore) release_lock(ctx context.Context, name string, owner string) !bool {
	if owner == '' {
		return s.locks.del(ctx, name)! > 0
	}
	released := release_lock_script.run(ctx, mut s.locks, [name], owner)!.int()!
	return released == 1
}

pub fn (mut s CacheStore) lock_owner(ctx context.Context, name string) !string {
	return s.locks.get(ctx, name) or {
		if err is NilReply {
			return ''
		}
		return err
	}
}

// lifetime is a ttl rounded to milliseconds, at least one.
fn lifetime(ttl time.Duration) time.Duration {
	ms := (ttl + time.millisecond / 2) / time.millisecond
	return if ms < 1 { time.millisecond } else { ms * time.millisecond }
}

fn milliseconds(d time.Duration) string {
	return i64(d / time.millisecond).str()
}
