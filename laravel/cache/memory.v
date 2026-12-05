module cache

import context
import sync
import time
import laravel.date

// MemoryStore keeps values and locks in the process's memory for its
// lifetime. Its values aren't shared between servers: use a DatabaseStore
// when several processes serve the application. It's safe to use from
// several threads at once.
@[heap]
pub struct MemoryStore {
mut:
	mu     &sync.Mutex = sync.new_mutex()
	values map[string]Entry
	locks  map[string]Entry
	// swept is when expired entries were last removed.
	swept time.Time
}

struct Entry {
	value   []u8
	expires time.Time
}

fn (e Entry) live(now time.Time) bool {
	return now < e.expires
}

// new_memory_store returns an empty MemoryStore.
pub fn new_memory_store() &MemoryStore {
	return &MemoryStore{
		swept: time.now()
	}
}

pub fn (mut m MemoryStore) get(ctx context.Context, key string) !([]u8, bool) {
	m.mu.lock()
	defer {
		m.mu.unlock()
	}
	if e := m.values[key] {
		if e.live(date.now(ctx)) {
			return e.value, true
		}
	}
	return []u8{}, false
}

pub fn (mut m MemoryStore) put(ctx context.Context, key string, value []u8, ttl time.Duration) ! {
	m.mu.lock()
	defer {
		m.mu.unlock()
	}
	now := date.now(ctx)
	m.sweep(now)
	m.values[key] = Entry{value.clone(), now.add(ttl)}
}

pub fn (mut m MemoryStore) compare_and_swap(ctx context.Context, key string, old ?[]u8, value []u8, ttl time.Duration) !bool {
	m.mu.lock()
	defer {
		m.mu.unlock()
	}
	now := date.now(ctx)
	mut current := []u8{}
	mut live := false
	if e := m.values[key] {
		live = e.live(now)
		current = e.value
	}
	if o := old {
		if !live || current != o {
			return false
		}
	} else if live {
		return false
	}
	m.sweep(now)
	m.values[key] = Entry{value.clone(), now.add(ttl)}
	return true
}

pub fn (mut m MemoryStore) increment(ctx context.Context, key string, by i64) !(i64, bool) {
	m.mu.lock()
	defer {
		m.mu.unlock()
	}
	current := m.values[key] or { return 0, false }
	if !current.live(date.now(ctx)) {
		return 0, false
	}
	value, total := incremented(current.value, by)!
	m.values[key] = Entry{value, current.expires}
	return total, true
}

pub fn (mut m MemoryStore) forget(_ context.Context, key string) ! {
	m.mu.lock()
	defer {
		m.mu.unlock()
	}
	m.values.delete(key)
}

pub fn (mut m MemoryStore) flush(_ context.Context) ! {
	m.mu.lock()
	defer {
		m.mu.unlock()
	}
	m.values.clear()
}

pub fn (mut m MemoryStore) acquire_lock(ctx context.Context, name string, owner string, ttl time.Duration) !bool {
	m.mu.lock()
	defer {
		m.mu.unlock()
	}
	now := date.now(ctx)
	if held := m.locks[name] {
		if held.live(now) && held.value.bytestr() != owner {
			return false
		}
	}
	m.sweep(now)
	m.locks[name] = Entry{owner.bytes(), now.add(ttl)}
	return true
}

pub fn (mut m MemoryStore) release_lock(ctx context.Context, name string, owner string) !bool {
	m.mu.lock()
	defer {
		m.mu.unlock()
	}
	held := m.locks[name] or { return false }
	if !held.live(date.now(ctx)) || (owner != '' && held.value.bytestr() != owner) {
		return false
	}
	m.locks.delete(name)
	return true
}

pub fn (mut m MemoryStore) lock_owner(ctx context.Context, name string) !string {
	m.mu.lock()
	defer {
		m.mu.unlock()
	}
	held := m.locks[name] or { return '' }
	return if held.live(date.now(ctx)) { held.value.bytestr() } else { '' }
}

// sweep removes expired entries once a minute, so keys written once, such
// as a rate limit for each visitor's address, don't pile up.
fn (mut m MemoryStore) sweep(now time.Time) {
	if now - m.swept < time.minute {
		return
	}
	m.swept = now
	for key in m.values.keys() {
		if !(m.values[key] or { continue }).live(now) {
			m.values.delete(key)
		}
	}
	for key in m.locks.keys() {
		if !(m.locks[key] or { continue }).live(now) {
			m.locks.delete(key)
		}
	}
}

// DiscardStore stores nothing and misses every read, to turn caching off.
// Its locks never block.
pub struct DiscardStore {}

pub fn (s DiscardStore) get(_ context.Context, _ string) !([]u8, bool) {
	return []u8{}, false
}

pub fn (s DiscardStore) put(_ context.Context, _ string, _ []u8, _ time.Duration) ! {}

// compare_and_swap reports true, as if the value was stored and expired at
// once.
pub fn (s DiscardStore) compare_and_swap(_ context.Context, _ string, _ ?[]u8, _ []u8, _ time.Duration) !bool {
	return true
}

pub fn (s DiscardStore) increment(_ context.Context, _ string, _ i64) !(i64, bool) {
	return 0, false
}

pub fn (s DiscardStore) forget(_ context.Context, _ string) ! {}

pub fn (s DiscardStore) flush(_ context.Context) ! {}

pub fn (s DiscardStore) acquire_lock(_ context.Context, _ string, _ string, _ time.Duration) !bool {
	return true
}

pub fn (s DiscardStore) release_lock(_ context.Context, _ string, _ string) !bool {
	return true
}

pub fn (s DiscardStore) lock_owner(_ context.Context, _ string) !string {
	return ''
}
