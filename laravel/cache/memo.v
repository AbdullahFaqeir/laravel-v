module cache

import context
import sync

// Memos keeps what memo caches read in one unit of work, such as a
// request or a command. Laravel gives each request, command and test
// context memos of their own: with_memos.
@[heap]
pub struct Memos {
mut:
	mu &sync.Mutex = sync.new_mutex()
	// values holds each cache's remembered values by its root and key, a
	// miss with found false.
	values map[string]Read
}

// Read is a value a read found, or its miss.
struct Read {
	raw   []u8
	found bool
}

const memos_key = 'laravel.cache.memos'

// with_memos returns a copy of ctx with memos of its own, for a new unit of
// work.
pub fn with_memos(ctx context.Context) context.Context {
	return context.with_value(ctx, memos_key, context.Any(&Memos{}))
}

// memos_of returns the memos of the unit of work ctx carries, and panics
// for a ctx without them.
fn memos_of(ctx context.Context) &Memos {
	return memos_in(ctx) or { missing('cache.memo') }
}

fn memos_in(ctx context.Context) ?&Memos {
	found := ctx.value(memos_key)?
	if found is &Memos {
		return found
	}
	return none
}

// memo_key is a key of a cache's root in the memos.
fn memo_key(c &Cache, key string) string {
	return '${u64(voidptr(c.root))}\x00${key}'
}

fn (mut m Memos) get(c &Cache, key string) ?Read {
	m.mu.lock()
	defer {
		m.mu.unlock()
	}
	return m.values[memo_key(c, key)] or { return none }
}

fn (mut m Memos) put(c &Cache, key string, read Read) {
	m.mu.lock()
	defer {
		m.mu.unlock()
	}
	m.values[memo_key(c, key)] = read
}

fn (mut m Memos) forget(c &Cache, keys []string) {
	m.mu.lock()
	defer {
		m.mu.unlock()
	}
	for key in keys {
		m.values.delete(memo_key(c, key))
	}
}

fn (mut m Memos) clear(c &Cache) {
	m.mu.lock()
	defer {
		m.mu.unlock()
	}
	prefix := memo_key(c, '')
	for key in m.values.keys() {
		if key.starts_with(prefix) {
			m.values.delete(key)
		}
	}
}

// read returns the key's value, from the memo when the cache has one. A
// value that check refuses fails the read's span.
fn (c &Cache) read(ctx context.Context, key string, check ?ValueCheck) !([]u8, bool) {
	reads := c.read_many(ctx, [key], check)!
	return reads[0].raw, reads[0].found
}

// read_many returns the keys' values in the order of keys. A memo cache
// reads the keys its unit of work remembers from the memo, and remembers
// the others. A value that check refuses fails its read's span.
fn (c &Cache) read_many(ctx context.Context, keys []string, check ?ValueCheck) ![]Read {
	cc := c.in(ctx)
	mut memos := &Memos(unsafe { nil })
	if cc.memo {
		memos = memos_of(ctx)
	}
	mut reads := []Read{len: keys.len}
	mut missing_at := []int{}
	for i, key in keys {
		if !isnil(memos) {
			if remembered := memos.get(cc, key) {
				reads[i] = remembered
				continue
			}
		}
		missing_at << i
	}
	mut ops := cc.ops()
	if cc.store is ManyStore && missing_at.len > 1 {
		mut prefixed := []string{cap: missing_at.len}
		for i in missing_at {
			prefixed << cc.prefix + keys[i]
		}
		read := ops.get_many(ctx, prefixed, check)!
		for j, i in missing_at {
			reads[i] = Read{read[j].value, read[j].found}
		}
	} else {
		for i in missing_at {
			raw, found := ops.get_checked(ctx, cc.prefix + keys[i], check)!
			reads[i] = Read{raw, found}
		}
	}
	if !isnil(memos) {
		for i in missing_at {
			memos.put(cc, keys[i], reads[i])
		}
	}
	return reads
}

// forget_memo forgets what the unit of work ctx carries remembers of the
// keys, so a write through any cache of the same root reaches the memo's
// next read.
fn (c &Cache) forget_memo(ctx context.Context, keys ...string) {
	if mut memos := memos_in(ctx) {
		memos.forget(c, keys)
	}
}

// forget_memos forgets every value the unit of work remembers of the
// cache's root, after a flush.
fn (c &Cache) forget_memos(ctx context.Context) {
	if mut memos := memos_in(ctx) {
		memos.clear(c)
	}
}
