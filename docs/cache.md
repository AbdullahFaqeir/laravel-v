# Cache

- [Introduction](#introduction)
- [Configuration](#configuration)
    - [Driver Prerequisites](#driver-prerequisites)
- [Cache Usage](#cache-usage)
    - [Retrieving Items From the Cache](#retrieving-items-from-the-cache)
    - [Storing Items in the Cache](#storing-items-in-the-cache)
    - [Retrieve and Store](#retrieve-and-store)
    - [Stale While Revalidating](#stale-while-revalidating)
    - [Incrementing and Decrementing](#incrementing-and-decrementing)
    - [Removing Items From the Cache](#removing-items-from-the-cache)
    - [Accessing Multiple Cache Stores](#accessing-multiple-cache-stores)
    - [Cache Memoization](#cache-memoization)
- [Atomic Locks](#atomic-locks)
- [Adding Custom Cache Drivers](#adding-custom-cache-drivers)

<a name="introduction"></a>
## Introduction

Some of the data retrieval or processing tasks performed by your
application could be CPU intensive or take several seconds to complete.
When this is the case, it is common to cache the retrieved data for a time
so it can be retrieved quickly on subsequent requests for the same data.

<a name="configuration"></a>
## Configuration

`CACHE_STORE` picks the default store:

| Store | Where |
| --- | --- |
| `memory` | The process's memory (the default) |
| `database` | The `cache` and `cache_locks` tables |
| `redis` | The `cache` Redis connection |
| `failover` | The first of `CACHE_FAILOVER_STORES` that works (`database,memory`) |
| `discard` | Nowhere: every read misses |

`CACHE_PREFIX` is put before every key (`<app name>_cache_` by default),
`DB_CACHE_CONNECTION` and `DB_CACHE_TABLE` place the database store, and
`REDIS_CACHE_CONNECTION` the Redis store.

<a name="driver-prerequisites"></a>
### Driver Prerequisites

The database store needs its tables; the starter's migrations make them:

```v
fn create_cache_table(ctx context.Context) ! {
	cache.create_tables(ctx)!
}
```

`cache:prune` removes the database store's expired rows; schedule it
daily.

<a name="cache-usage"></a>
## Cache Usage

Every function takes a context, such as the request, and reads the
application's default store.

<a name="retrieving-items-from-the-cache"></a>
### Retrieving Items From the Cache

`get` returns the value, read back as the type you name, and whether it
was found:

```v
name, found := cache.get[string](r, 'user:1:name')!
if !found {
	// ...
}
if cache.has(r, 'key')! {
	// ...
}
values := cache.many[int](r, ['a', 'b'])!
```

Values are stored as JSON, so any value V's JSON writes may be cached.

<a name="storing-items-in-the-cache"></a>
### Storing Items in the Cache

```v
cache.put(r, 'key', 'value', 10 * time.minute)!
cache.put_many(r, {
	'a': 1
	'b': 2
}, time.hour)!

// Only when the key is missing; reports whether it stored the value.
added := cache.add(r, 'key', 'value', time.hour)!
```

`touch` gives a key a new lifetime, and `compare_and_swap` replaces a value
only when it still holds what you read.

<a name="retrieve-and-store"></a>
### Retrieve and Store

`remember` returns a cached value, or runs the function, stores its result
and returns it:

```v
count := cache.remember(r, 'users:count', 10 * time.minute, fn (ctx context.Context) !i64 {
	return db.table('users').count(ctx)
})!
```

<a name="stale-while-revalidating"></a>
### Stale While Revalidating

`flexible` serves a value that is fresh for the first duration, and stale
until the second, while a background thread refreshes it, so no request
waits:

```v
stats := cache.flexible(r, 'dashboard:stats', 5 * time.second, 10 * time.second,
	fn (ctx context.Context) !Stats {
	return load_stats(ctx)
})!
```

<a name="incrementing-and-decrementing"></a>
### Incrementing and Decrementing

```v
total, found := cache.increment(r, 'visits', 1)!
cache.increment(r, 'stock:42', -1)!
views := cache.increment_or_add(r, 'views', 1, time.hour)!
```

<a name="removing-items-from-the-cache"></a>
### Removing Items From the Cache

```v
value, found := cache.pull[string](r, 'key')! // read and remove
cache.forget(r, 'key')!
cache.flush(r)! // the whole store
```

`cache:clear` flushes the default store from the command line.

<a name="accessing-multiple-cache-stores"></a>
### Accessing Multiple Cache Stores

`cache.use` reaches another store by name; its methods are the module's
functions:

```v
total := cache.use('database').remember[i64](r, 'reports:total', time.hour, count_orders)!
```

<a name="cache-memoization"></a>
### Cache Memoization

`cache.memo()` remembers what it read for the rest of the request,
command or test, so reading a key twice reaches the store once:

```v
settings := cache.memo()
theme, found := settings.get[string](r, 'settings:theme')!
```

<a name="atomic-locks"></a>
## Atomic Locks

A lock lets one process at a time do something, across servers:

```v
lock := cache.lock('foo', 10 * time.second)
if lock.acquire(r)! {
	// Lock acquired for 10 seconds...
	lock.release(r)!
}

// Run while holding it, then release it; false when it was held.
ran := cache.lock('foo', 10 * time.second).run(r, fn (ctx context.Context) ! {
	// ...
})!

// Wait up to 5 seconds for it.
cache.lock('foo', 10 * time.second).block_run(r, 5 * time.second, fn (ctx context.Context) ! {
	// ...
})!
```

A lock's `owner()` token lets another process release it later, with
`cache.restore_lock(name, owner)`. `refresh` extends a held lock, and
`force_release` releases it whoever holds it.

<a name="adding-custom-cache-drivers"></a>
## Adding Custom Cache Drivers

A store keeps bytes:

```v
pub interface Store {
mut:
	get(ctx context.Context, key string) !([]u8, bool)
	put(ctx context.Context, key string, value []u8, ttl time.Duration) !
	compare_and_swap(ctx context.Context, key string, old ?[]u8, value []u8, ttl time.Duration) !bool
	increment(ctx context.Context, key string, by i64) !(i64, bool)
	forget(ctx context.Context, key string) !
	flush(ctx context.Context) !
	acquire_lock(ctx context.Context, name string, owner string, ttl time.Duration) !bool
	release_lock(ctx context.Context, name string, owner string) !bool
	lock_owner(ctx context.Context, name string) !string
}
```

A store that also implements `get_many` and `put_many` (`cache.ManyStore`)
reads and writes several keys in one round trip.

Register yours by name for `CACHE_STORE` to pick, or make it the default:

```v
laravel.Options{
	cache_stores: {
		'memcached': cache.Store(MemcachedStore{})
	}
}
```

A package registers one with `app.cache_store(name, store)`. The store
contract tests in `dbtests/cache_test.v` show what a store must do.
