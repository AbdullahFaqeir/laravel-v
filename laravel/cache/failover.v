module cache

import context
import sync
import time
import laravel.date
import laravel.log

// failover_cooldown is how long the failover store skips a store that
// failed before it tries it again.
const failover_cooldown = 10 * time.second

// FailoverStore tries its stores in order, so caching goes on when the
// first is down. A store that fails is logged the first time, the next
// store answers, and the failed one is skipped for 10 seconds before it is
// tried again. The last store is always tried.
//
// Locks always use the first store and never fail over: a lock taken in a
// fallback store during an outage would let two processes hold it once the
// first store is back.
@[heap]
pub struct FailoverStore {
mut:
	members []&FailoverMember
}

@[heap]
struct FailoverMember {
mut:
	store Store
	mu    &sync.Mutex = sync.new_mutex()
	// retry_at is when an operation may try the store again after it
	// failed; none while the store works.
	retry_at ?time.Time
}

// new_failover_store returns a FailoverStore that tries the stores in
// order, such as a database store and then a memory store. It panics
// without stores.
pub fn new_failover_store(stores ...Store) &FailoverStore {
	if stores.len == 0 {
		panic('cache: a failover store needs at least one store')
	}
	mut f := &FailoverStore{}
	for store in stores {
		f.members << &FailoverMember{
			store: store
		}
	}
	return f
}

// attempt runs op on each store in turn until one answers. A value that
// isn't an integer is the store's answer, and returns at once.
fn (mut f FailoverStore) attempt(ctx context.Context, op fn (mut s Store) !) ! {
	mut errs := []string{}
	last := f.members.len - 1
	now := date.now(ctx)
	for i, mut member in f.members {
		if i < last && member.skip(now) {
			continue
		}
		op(mut member.store) or {
			if err is NotInteger {
				member.recovered()
				return err
			}
			if member.failed(now) {
				log.from(ctx).in_package('laravel/cache').warn(log.with_logged_error(ctx, err), '${store_name(member.store)} failed, so the failover cache store moved on to its next store: ${err.msg()}')
			}
			errs << err.msg()
			continue
		}
		member.recovered()
		return
	}
	return error(errs.join('\n'))
}

// skip reports whether the store failed less than the cooldown ago. Once
// the cooldown passes, the first operation to ask tries the store, and the
// others skip it for another cooldown.
fn (mut m FailoverMember) skip(now time.Time) bool {
	m.mu.lock()
	defer {
		m.mu.unlock()
	}
	retry_at := m.retry_at or { return false }
	if now < retry_at {
		return true
	}
	m.retry_at = now.add(failover_cooldown)
	return false
}

// failed skips the store for a cooldown, and reports whether it worked
// until now.
fn (mut m FailoverMember) failed(now time.Time) bool {
	m.mu.lock()
	defer {
		m.mu.unlock()
	}
	working := m.retry_at == none
	m.retry_at = now.add(failover_cooldown)
	return working
}

fn (mut m FailoverMember) recovered() {
	m.mu.lock()
	defer {
		m.mu.unlock()
	}
	m.retry_at = none
}

@[heap]
struct Answer {
mut:
	raw   []u8
	found bool
	ok    bool
	total i64
}

pub fn (mut f FailoverStore) get(ctx context.Context, key string) !([]u8, bool) {
	mut a := &Answer{}
	f.attempt(ctx, fn [ctx, key, mut a] (mut s Store) ! {
		a.raw, a.found = s.get(ctx, key)!
	})!
	return a.raw, a.found
}

pub fn (mut f FailoverStore) put(ctx context.Context, key string, value []u8, ttl time.Duration) ! {
	f.attempt(ctx, fn [ctx, key, value, ttl] (mut s Store) ! {
		s.put(ctx, key, value, ttl)!
	})!
}

pub fn (mut f FailoverStore) compare_and_swap(ctx context.Context, key string, old ?[]u8, value []u8, ttl time.Duration) !bool {
	mut a := &Answer{}
	f.attempt(ctx, fn [ctx, key, old, value, ttl, mut a] (mut s Store) ! {
		a.ok = s.compare_and_swap(ctx, key, old, value, ttl)!
	})!
	return a.ok
}

pub fn (mut f FailoverStore) increment(ctx context.Context, key string, by i64) !(i64, bool) {
	mut a := &Answer{}
	f.attempt(ctx, fn [ctx, key, by, mut a] (mut s Store) ! {
		a.total, a.found = s.increment(ctx, key, by)!
	})!
	return a.total, a.found
}

pub fn (mut f FailoverStore) forget(ctx context.Context, key string) ! {
	f.attempt(ctx, fn [ctx, key] (mut s Store) ! {
		s.forget(ctx, key)!
	})!
}

pub fn (mut f FailoverStore) flush(ctx context.Context) ! {
	f.attempt(ctx, fn [ctx] (mut s Store) ! {
		s.flush(ctx)!
	})!
}

// acquire_lock takes the lock on the first store, without failing over.
pub fn (mut f FailoverStore) acquire_lock(ctx context.Context, name string, owner string, ttl time.Duration) !bool {
	return f.members[0].store.acquire_lock(ctx, name, owner, ttl)
}

// release_lock releases the lock on the first store, without failing
// over.
pub fn (mut f FailoverStore) release_lock(ctx context.Context, name string, owner string) !bool {
	return f.members[0].store.release_lock(ctx, name, owner)
}

// lock_owner reads the lock's owner from the first store, without failing
// over.
pub fn (mut f FailoverStore) lock_owner(ctx context.Context, name string) !string {
	return f.members[0].store.lock_owner(ctx, name)
}

// prune prunes every store that prunes.
pub fn (mut f FailoverStore) prune(ctx context.Context) ! {
	mut errs := []string{}
	for mut member in f.members {
		mut store := member.store
		if mut store is PruningStore {
			store.prune(ctx) or { errs << err.msg() }
		}
	}
	if errs.len > 0 {
		return error(errs.join('\n'))
	}
}
