module cache

import context
import time

// Caches is what the application gives the cache module: its default
// cache, and the stores use names.
@[heap]
pub struct Caches {
pub:
	default_cache &Cache = unsafe { nil }
	// named opens the store called name, once, the first time it's named.
	named fn (name string) !&Cache = unsafe { nil }
	// opened lists the caches named so far.
	opened fn () []&Cache = unsafe { nil }
}

// wait returns once the background refreshes that flexible started on the
// application's caches have finished. Commands wait for them before they
// exit.
pub fn wait(ctx context.Context) {
	found := ctx.value(caches_key) or { return }
	if found is &Caches {
		found.default_cache.wait()
		if !isnil(found.opened) {
			for c in found.opened() {
				c.wait()
			}
		}
	}
}

const caches_key = 'laravel.cache.caches'

// with_caches returns a copy of ctx that carries the application's caches.
// Laravel calls it when it builds the application.
pub fn with_caches(ctx context.Context, caches &Caches) context.Context {
	return context.with_value(ctx, caches_key, context.Any(caches))
}

fn caches_of(ctx context.Context, function string) &Caches {
	if found := ctx.value(caches_key) {
		if found is &Caches {
			return found
		}
	}
	missing(function)
}

@[noreturn]
fn missing(function string) {
	panic(function + " needs the application's context, but ctx doesn't carry it: pass the request, the ctx that your command received, or client.context() in a test, not context.background()")
}

fn from_named(ctx context.Context, function string) &Cache {
	return caches_of(ctx, function).default_cache
}

// default_of returns the application's default cache of the application
// ctx carries. function names the function that needs it, for the panic
// of a ctx without one.
pub fn default_of(ctx context.Context, function string) &Cache {
	return from_named(ctx, function)
}

// from returns the application's default cache, the store CACHE_STORE
// names, of the application ctx carries. It panics for a ctx without one.
pub fn from(ctx context.Context) &Cache {
	return from_named(ctx, 'cache.from')
}

// named_store opens the store called name of the application ctx
// carries, and fails for a name that isn't a store.
pub fn named_store(ctx context.Context, name string) !&Cache {
	caches := caches_of(ctx, 'cache.named_store')
	return caches.named(name)
}

// named opens the store called name of the application ctx carries.
fn named(ctx context.Context, name string) &Cache {
	caches := caches_of(ctx, 'cache.use')
	return caches.named(name) or { panic(err.msg()) }
}

// use returns a cache on the store called name, such as database when
// CACHE_STORE is memory, or a store a package registers:
//
//	total := cache.use('database').remember[i64](r, 'reports:total', time.hour, count_orders)!
//
// Each store opens once, the first time it's used, and the name of the
// default store reaches the default cache. A method of the cache panics
// for a ctx without the application, a name that isn't a store, or a
// store that can't open.
pub fn use(name string) &Cache {
	return &Cache{
		lazy: true
		name: name
	}
}

// memo returns a memo of the application's default cache for the current
// request, command or test context, as Cache.memo describes:
//
//	settings := cache.memo()
//	theme, found := settings.get[string](r, 'settings:theme')!
//
// cache.use('database').memo() memoizes another store.
pub fn memo() &Cache {
	return &Cache{
		lazy: true
		memo: true
	}
}

// get reads the key from the application's default cache as a T, as
// Cache.get does: name, found := cache.get[string](r, 'user:42:name')!
pub fn get[T](ctx context.Context, key string) !(T, bool) {
	return from_named(ctx, 'cache.get').get[T](ctx, key)
}

// many reads several keys from the application's default cache, as
// Cache.many does.
pub fn many[T](ctx context.Context, keys []string) !map[string]T {
	return from_named(ctx, 'cache.many').many[T](ctx, keys)
}

// pull reads the key from the application's default cache and removes
// it, as Cache.pull does.
pub fn pull[T](ctx context.Context, key string) !(T, bool) {
	return from_named(ctx, 'cache.pull').pull[T](ctx, key)
}

// has reports whether the key has a value in the application's default
// cache.
pub fn has(ctx context.Context, key string) !bool {
	return from_named(ctx, 'cache.has').has(ctx, key)
}

// put stores a value under the key in the application's default cache for
// ttl, as Cache.put does: cache.put(r, 'user:42:name', 'Taylor', 10 * time.minute)!
pub fn put[T](ctx context.Context, key string, value T, ttl time.Duration) ! {
	from_named(ctx, 'cache.put').put[T](ctx, key, value, ttl)!
}

// put_many stores each value under its key in the application's default
// cache for ttl, as Cache.put_many does.
pub fn put_many[T](ctx context.Context, values map[string]T, ttl time.Duration) ! {
	from_named(ctx, 'cache.put_many').put_many[T](ctx, values, ttl)!
}

// add stores a value under the key in the application's default cache
// only when the key has none, as Cache.add does.
pub fn add[T](ctx context.Context, key string, value T, ttl time.Duration) !bool {
	return from_named(ctx, 'cache.add').add[T](ctx, key, value, ttl)
}

// compare_and_swap replaces the key's value in the application's default
// cache only when it holds old, as Cache.compare_and_swap does.
pub fn compare_and_swap[T](ctx context.Context, key string, old ?T, value T, ttl time.Duration) !bool {
	return from_named(ctx, 'cache.compare_and_swap').compare_and_swap[T](ctx, key, old,
		value, ttl)
}

// touch gives the key's value in the application's default cache a
// lifetime of ttl from now, as Cache.touch does.
pub fn touch(ctx context.Context, key string, ttl time.Duration) !bool {
	return from_named(ctx, 'cache.touch').touch(ctx, key, ttl)
}

// increment adds by to the key's integer in the application's default
// cache, as Cache.increment does.
pub fn increment(ctx context.Context, key string, by i64) !(i64, bool) {
	return from_named(ctx, 'cache.increment').increment(ctx, key, by)
}

// increment_or_add adds by to the key's integer in the application's
// default cache, or stores by for ttl, as Cache.increment_or_add does:
//
//	hits := cache.increment_or_add(r, 'hits:' + r.ip, 1, time.minute)!
pub fn increment_or_add(ctx context.Context, key string, by i64, ttl time.Duration) !i64 {
	return from_named(ctx, 'cache.increment_or_add').increment_or_add(ctx, key, by, ttl)
}

// remember returns the key's value from the application's default cache,
// or calls f and stores its value for ttl, as Cache.remember does.
pub fn remember[T](ctx context.Context, key string, ttl time.Duration, f fn (ctx context.Context) !T) !T {
	return from_named(ctx, 'cache.remember').remember[T](ctx, key, ttl, f)
}

// flexible returns the key's value from the application's default cache,
// and refreshes it in the background once it's older than fresh, as
// Cache.flexible does.
pub fn flexible[T](ctx context.Context, key string, fresh time.Duration, stale time.Duration, f fn (ctx context.Context) !T) !T {
	return from_named(ctx, 'cache.flexible').flexible[T](ctx, key, fresh, stale, f)
}

// forget deletes the key from the application's default cache.
pub fn forget(ctx context.Context, key string) ! {
	from_named(ctx, 'cache.forget').forget(ctx, key)!
}

// flush removes every value of the application's default cache store,
// whatever its key's prefix.
pub fn flush(ctx context.Context) ! {
	from_named(ctx, 'cache.flush').flush(ctx)!
}

// lock returns a named lock on the application's default cache, held for
// ttl once acquired, as Cache.lock does:
//
//	mut l := cache.lock('reports', 10 * time.second)
//	if l.acquire(r)! {
//		defer { l.release(r) or {} }
//		// ...
//	}
//
// It panics when ttl isn't positive; the lock's methods panic for a ctx
// without the application.
pub fn lock(name string, ttl time.Duration) &AtomicLock {
	return use_default().lock(name, ttl)
}

// restore_lock returns a named lock on the application's default cache
// held by owner, as Cache.restore_lock does.
pub fn restore_lock(name string, owner string) &AtomicLock {
	return use_default().restore_lock(name, owner)
}

fn use_default() &Cache {
	return &Cache{
		lazy: true
	}
}

// force_release_lock deletes the named lock on the application's default
// cache, whoever holds it.
pub fn force_release_lock(ctx context.Context, name string) ! {
	from_named(ctx, 'cache.force_release_lock').force_release_lock(ctx, name)!
}
