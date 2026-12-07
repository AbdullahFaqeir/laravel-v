// Module cache stores JSON-encoded values with expiration times, so repeated
// requests can read a cached result instead of repeating slow work.
//
// A Cache wraps any Store: MemoryStore, DatabaseStore, FailoverStore,
// DiscardStore or a store of your own. The module's functions, such as get,
// put, remember, flexible and lock, use the default cache of the
// application that ctx carries, so handlers, commands and tests share one
// API:
//
//	count := cache.remember(r, 'users:count', 10 * time.minute, fn (ctx context.Context) !i64 {
//		return db.table('users').count(ctx)
//	})!
//
// use reaches a store by its name, and memo caches reads in memory for the
// rest of a request, command or test.
module cache

import context
import crypto.rand
import json2
import strconv
import sync
import time
import laravel.date
import laravel.db
import laravel.jsontext
import laravel.log
import laravel.tracing

// Store keeps a cache's raw bytes and its locks. MemoryStore,
// DatabaseStore, FailoverStore and DiscardStore are stores; Cache adds key
// prefixes, JSON, counters and memos on top of one.
//
// A store treats an expired entry as absent: get doesn't find it, and
// compare_and_swap treats the key as missing.
pub interface Store {
mut:
	// get returns the bytes stored under key, and false when the key has
	// none or they expired.
	get(ctx context.Context, key string) !([]u8, bool)
	// put stores value under key for ttl, replacing what was there.
	put(ctx context.Context, key string, value []u8, ttl time.Duration) !
	// compare_and_swap stores value under key for ttl only when the key
	// holds old, or when old is none and the key holds nothing, and
	// reports whether it did, at once for every caller.
	compare_and_swap(ctx context.Context, key string, old ?[]u8, value []u8, ttl time.Duration) !bool
	// increment adds by to the integer under key without changing when it
	// expires, and returns the new total and true; 0 and false when the key
	// holds nothing, and not_integer when it holds something else.
	increment(ctx context.Context, key string, by i64) !(i64, bool)
	// forget deletes key.
	forget(ctx context.Context, key string) !
	// flush removes every value from the store.
	flush(ctx context.Context) !
	// acquire_lock takes the named lock for owner for ttl, unless another
	// owner holds it, or extends it when owner holds it already. It reports
	// whether owner holds the lock now.
	acquire_lock(ctx context.Context, name string, owner string, ttl time.Duration) !bool
	// release_lock deletes the named lock when owner holds it, or whoever
	// holds it when owner is empty, and reports whether it deleted one.
	release_lock(ctx context.Context, name string, owner string) !bool
	// lock_owner returns who holds the named lock, or '' when nobody does.
	lock_owner(ctx context.Context, name string) !string
}

// ManyStore is a store that reads and writes several keys in one round
// trip, such as Redis's. many and put_many use it when the store is one,
// and a call per key otherwise.
pub interface ManyStore {
	Store
mut:
	// get_many returns the bytes stored under each key, in the order of
	// keys, with found false for a key that has none or expired.
	get_many(ctx context.Context, keys []string) ![]Found
	// put_many stores every value under its key for ttl.
	put_many(ctx context.Context, values map[string][]u8, ttl time.Duration) !
}

// Found is what a store's get_many found under a key.
pub struct Found {
pub:
	value []u8
	found bool
}

// PruningStore is a store that deletes its expired entries only when told
// to, such as DatabaseStore. Cache.prune and cache:prune call prune.
pub interface PruningStore {
mut:
	// prune deletes the expired values and locks.
	prune(ctx context.Context) !
}

// NotInteger is the error of incrementing a value that isn't an integer.
pub struct NotInteger {
	Error
}

pub fn (e NotInteger) msg() string {
	return "cache: the value isn't an integer"
}

// not_integer is the error increment returns for a value that isn't an
// integer.
pub const not_integer = IError(NotInteger{})

// DecodeError is a cached value that doesn't decode as the type asked for.
pub struct DecodeError {
	Error
	message string
}

pub fn (e DecodeError) msg() string {
	return e.message
}

// Cache reads and writes JSON values in a Store, with a prefix before every
// key so applications that share a store don't read each other's values.
// Every method is safe to call at the same time from several threads.
@[heap]
pub struct Cache {
mut:
	store  Store = DiscardStore{}
	prefix string
	// root is the cache that memo was called on, or the cache itself,
	// which names the cache's values in a unit of work's memos.
	root &Cache = unsafe { nil }
	memo bool
	// lazy marks a cache from use, memo or lock, which finds its store in
	// the application ctx carries; name is the store use names.
	lazy bool
	name string
	// refreshes counts the background refreshes flexible started.
	refreshes &sync.WaitGroup = unsafe { nil }
}

// new returns a Cache on store that puts prefix before every key and lock
// name.
pub fn new(store Store, prefix string) &Cache {
	mut c := &Cache{
		store:     store
		prefix:    prefix
		refreshes: sync.new_waitgroup()
	}
	c.root = c
	return c
}

// memo returns a view of the cache that remembers its reads for the rest
// of the unit of work (a request, command or test's context): reading a key
// again returns the remembered value, or misses, without reaching the
// store.
//
//	settings := cache.memo()
//	theme, found := settings.get[string](r, 'settings:theme')! // reads the store
//	theme2, _ := settings.get[string](r, 'settings:theme')!    // remembered
//
// A write or a delete through the cache, or any memo of it, forgets what
// the memos remember of the key, and flush forgets all of it. Reading
// through a memo panics for a ctx that doesn't carry the application.
pub fn (c &Cache) memo() &Cache {
	return &Cache{
		store:  c.store
		prefix: c.prefix
		root:   c.root
		memo:   true
		lazy:      c.lazy
		name:      c.name
		refreshes: c.refreshes
	}
}

// wait returns once the background refreshes that flexible started have
// finished, such as before a command exits.
pub fn (c &Cache) wait() {
	mut refreshes := c.root.refreshes
	if !isnil(refreshes) {
		refreshes.wait()
	}
}

// resolve returns the cache itself when it has a store, or the cache that
// a lazy one from use or memo names in the application ctx carries.
pub fn (c &Cache) resolve(ctx context.Context) &Cache {
	return c.in(ctx)
}

// in returns c, or for a lazy cache, the cache of the application ctx
// carries.
fn (c &Cache) in(ctx context.Context) &Cache {
	if !c.lazy {
		return c
	}
	resolved := if c.name != '' {
		named(ctx, c.name)
	} else if c.memo {
		from_named(ctx, 'cache.memo')
	} else {
		from_named(ctx, 'cache.lock')
	}
	if c.memo {
		return resolved.memo()
	}
	return resolved
}

// store returns the cache's Store. Call resolve first on a lazy cache from
// use or memo.
pub fn (c &Cache) store() Store {
	return c.store
}

// get reads the key's value as a T, and false when the key has none or it
// expired. It fails when the store does, or the value doesn't decode as a T.
pub fn (c &Cache) get[T](ctx context.Context, key string) !(T, bool) {
	raw, found := c.read(ctx, key, ValueCheck(check_decodes[T]))!
	if !found {
		return zero[T](), false
	}
	value := decode[T](key, raw)!
	return value, true
}

// many reads several keys, and returns the values of the keys that have
// one, as T:
//
//	names := c.many[string](ctx, ['user:1:name', 'user:2:name'])!
//
// It fails when the store does, or a value doesn't decode as a T.
pub fn (c &Cache) many[T](ctx context.Context, keys []string) !map[string]T {
	raws := c.read_many(ctx, keys, ValueCheck(check_decodes[T]))!
	mut values := map[string]T{}
	for i, raw in raws {
		if !raw.found {
			continue
		}
		values[keys[i]] = decode[T](keys[i], raw.raw)!
	}
	return values
}

// put_many stores each value under its key for ttl. A ttl of zero or less
// removes the keys instead.
pub fn (c &Cache) put_many[T](ctx context.Context, values map[string]T, ttl time.Duration) ! {
	cc := c.in(ctx)
	if ttl <= 0 {
		for key, _ in values {
			cc.forget(ctx, key)!
		}
		return
	}
	mut raws := map[string][]u8{}
	for key, value in values {
		raws[key] = encode(key, value)!
	}
	defer {
		cc.forget_memo(ctx, ...values.keys())
	}
	mut ops := cc.ops()
	if cc.store is ManyStore {
		mut prefixed := map[string][]u8{}
		for key, raw in raws {
			prefixed[cc.prefix + key] = raw
		}
		ops.put_many(ctx, prefixed, ttl)!
		return
	}
	for key, raw in raws {
		ops.put(ctx, cc.prefix + key, raw, ttl)!
	}
}

// pull reads the key's value as get does, then removes it.
pub fn (c &Cache) pull[T](ctx context.Context, key string) !(T, bool) {
	value, found := c.get[T](ctx, key)!
	if !found {
		return value, false
	}
	c.forget(ctx, key)!
	return value, true
}

// has reports whether the key has a value now.
pub fn (c &Cache) has(ctx context.Context, key string) !bool {
	_, found := c.read(ctx, key, none)!
	return found
}

// put stores value as JSON under key for ttl. A ttl of zero or less
// removes the key instead.
pub fn (c &Cache) put[T](ctx context.Context, key string, value T, ttl time.Duration) ! {
	cc := c.in(ctx)
	if ttl <= 0 {
		return cc.forget(ctx, key)
	}
	raw := encode(key, value)!
	defer {
		cc.forget_memo(ctx, key)
	}
	mut ops := cc.ops()
	ops.put(ctx, cc.prefix + key, raw, ttl)!
}

// add stores value under key for ttl only when the key has no value, and
// reports whether it did. Of callers that race on one key, one wins.
pub fn (c &Cache) add[T](ctx context.Context, key string, value T, ttl time.Duration) !bool {
	return c.compare_and_swap[T](ctx, key, none, value, ttl)
}

// compare_and_swap stores value under key for ttl only when the key holds
// old (compared as JSON), or when old is none and the key has no value,
// and reports whether it did. A ttl of zero or less writes nothing and
// returns false.
pub fn (c &Cache) compare_and_swap[T](ctx context.Context, key string, old ?T, value T, ttl time.Duration) !bool {
	cc := c.in(ctx)
	if ttl <= 0 {
		return false
	}
	mut old_raw := ?[]u8(none)
	if o := old {
		old_raw = encode(key, o)!
	}
	raw := encode(key, value)!
	defer {
		cc.forget_memo(ctx, key)
	}
	mut ops := cc.ops()
	return ops.compare_and_swap(ctx, cc.prefix + key, old_raw, raw, ttl)
}

// touch gives the key's value a lifetime of ttl from now without changing
// it, and reports whether the key had a value. A ttl of zero or less
// removes the value, and reports whether there was one.
pub fn (c &Cache) touch(ctx context.Context, key string, ttl time.Duration) !bool {
	cc := c.in(ctx)
	if ttl <= 0 {
		had := cc.has(ctx, key)!
		if !had {
			return false
		}
		cc.forget(ctx, key)!
		return true
	}
	defer {
		cc.forget_memo(ctx, key)
	}
	mut ops := cc.ops()
	for {
		raw, found := ops.get(ctx, cc.prefix + key)!
		if !found {
			return false
		}
		// Swapping the value for itself keeps a value that another caller
		// writes meanwhile, rather than putting the old one back.
		if ops.compare_and_swap(ctx, cc.prefix + key, raw, raw, ttl)! {
			return true
		}
	}
	return false
}

// increment adds by to the key's integer without changing when it
// expires, and returns the new total and true. A negative by subtracts.
// It returns 0 and false when the key has no value, and fails with
// not_integer when its value isn't an integer.
pub fn (c &Cache) increment(ctx context.Context, key string, by i64) !(i64, bool) {
	cc := c.in(ctx)
	defer {
		cc.forget_memo(ctx, key)
	}
	mut ops := cc.ops()
	return ops.increment(ctx, cc.prefix + key, by)
}

// increment_or_add adds by to the key's integer, or stores by for ttl when
// the key has no value, and returns the total. With a ttl of zero or less,
// a key without a value stays without one, and the total is by.
pub fn (c &Cache) increment_or_add(ctx context.Context, key string, by i64, ttl time.Duration) !i64 {
	for {
		total, found := c.increment(ctx, key, by)!
		if found {
			return total
		}
		added := c.add[i64](ctx, key, by, ttl)!
		if added || ttl <= 0 {
			return by
		}
		// Another caller added the key between the two steps, so it has a
		// value to increment now.
	}
	return by
}

// remember returns the key's value, or else calls f, stores what it
// returns for ttl, and returns that. An error from f is returned, and
// nothing is stored. A value that doesn't decode as a T counts as missing,
// so a deploy that changes the type recovers by itself.
//
// Callers that miss at the same time each call f; take a lock when the
// work must run once.
pub fn (c &Cache) remember[T](ctx context.Context, key string, ttl time.Duration, f fn (ctx context.Context) !T) !T {
	value, found := c.decoded[T](ctx, key)!
	if found {
		return value
	}
	computed := f(ctx)!
	c.put[T](ctx, key, computed, ttl)!
	return computed
}

// flexible caches stale-while-revalidate. A value younger than fresh is
// returned as it is. Between fresh and stale, the stale value is returned
// at once, and f runs in a thread of its own to replace it. Past stale,
// f runs while the caller waits, and its value is stored.
//
// The refresh runs outside the caller's database transaction, so it
// outlives the request. A lock lets one caller refresh a key at a time.
// A refresh that fails keeps the stale value, and logs the error.
pub fn (c &Cache) flexible[T](ctx context.Context, key string, fresh time.Duration, stale time.Duration, f fn (ctx context.Context) !T) !T {
	cc := c.in(ctx)
	created, found := cc.get[i64](ctx, flexible_created(key))!
	if found {
		value, has_value := cc.decoded[T](ctx, key)!
		if has_value {
			if date.now(ctx).unix_milli() < created + fresh.milliseconds() {
				return value
			}
			// The refresh reads past the memo, which may still remember the
			// creation time another caller's refresh replaced.
			root := cc.root
			detached := db.outside(ctx)
			mut refreshes := root.refreshes
			refreshes.add(1)
			spawn refresh_flexible[T](root, detached, key, created, stale, f)
			return value
		}
	}
	value := f(ctx)!
	cc.put_flexible[T](ctx, key, value, stale)!
	return value
}

// refresh_flexible replaces a stale value, unless another caller is
// replacing it or already has.
fn refresh_flexible[T](c &Cache, ctx context.Context, key string, created i64, stale time.Duration, f fn (ctx context.Context) !T) {
	defer {
		mut refreshes := c.refreshes
		refreshes.done()
	}
	run_refresh[T](c, ctx, key, created, stale, f) or {
		log.from(ctx).in_package('laravel/cache').error(log.with_logged_error(ctx, err), 'refreshing the cache key ${key} failed: ${err.msg()}')
	}
}

fn run_refresh[T](c &Cache, ctx context.Context, key string, created i64, stale time.Duration, f fn (ctx context.Context) !T) ! {
	mut guard := Guarded{}
	guarded_refresh[T](c, ctx, key, created, stale, f, mut guard)
	if msg := guard.panicked {
		log.from(ctx).in_package('laravel/cache').error(ctx, 'refreshing the cache key ${key} panicked: ${msg}')
	}
	if failed := guard.failed {
		return failed
	}
}

struct Guarded {
mut:
	panicked ?string
	failed   ?IError
}

// guarded_refresh refreshes under the key's lock, and records a failure
// or a panic. recover() only works directly in a defer block.
fn guarded_refresh[T](c &Cache, ctx context.Context, key string, created i64, stale time.Duration, f fn (ctx context.Context) !T, mut guard Guarded) {
	mut held := c.lock('laravel:flexible:lock:' + key, if stale > time.second {
		stale
	} else {
		time.second
	})
	defer {
		if msg := recover() {
			guard.panicked = msg.str()
			held.release(ctx) or { false }
		}
	}
	acquired := held.acquire(ctx) or {
		guard.failed = err
		return
	}
	if !acquired {
		return
	}
	refresh_held[T](c, ctx, key, created, stale, f) or { guard.failed = err }
	held.release(ctx) or {
		if guard.failed == none {
			guard.failed = err
		}
		false
	}
}

fn refresh_held[T](c &Cache, ctx context.Context, key string, created i64, stale time.Duration, f fn (ctx context.Context) !T) ! {
	current, _ := c.get[i64](ctx, flexible_created(key))!
	if current != created {
		return
	}
	value := f(ctx)!
	c.put_flexible[T](ctx, key, value, stale)!
}

// put_flexible stores a value flexible computed, with when it did.
fn (c &Cache) put_flexible[T](ctx context.Context, key string, value T, stale time.Duration) ! {
	c.put[T](ctx, key, value, stale)!
	c.put[i64](ctx, flexible_created(key), date.now(ctx).unix_milli(), stale)!
}

// flexible_created is the key that holds when flexible computed the key's
// value, in Unix milliseconds.
fn flexible_created(key string) string {
	return 'laravel:flexible:created:' + key
}

// forget deletes the key.
pub fn (c &Cache) forget(ctx context.Context, key string) ! {
	cc := c.in(ctx)
	defer {
		cc.forget_memo(ctx, key)
	}
	mut ops := cc.ops()
	ops.forget(ctx, cc.prefix + key)!
}

// flush removes every value of the store, whatever its key's prefix.
pub fn (c &Cache) flush(ctx context.Context) ! {
	cc := c.in(ctx)
	defer {
		cc.forget_memos(ctx)
	}
	mut ops := cc.ops()
	ops.flush(ctx)!
}

// prune deletes the expired values and locks at once when the store keeps
// them until told (a PruningStore), and reports whether it does.
// DatabaseStore also prunes by itself about once an hour.
pub fn (c &Cache) prune(ctx context.Context) !bool {
	cc := c.in(ctx)
	mut store := cc.store
	if mut store is PruningStore {
		store.prune(ctx)!
		return true
	}
	return false
}

// force_release_lock deletes the named lock, whoever holds it.
pub fn (c &Cache) force_release_lock(ctx context.Context, name string) ! {
	cc := c.in(ctx)
	mut store := cc.store
	store.release_lock(ctx, cc.prefix + name, '')!
}

// decoded returns the key's value as a T, and false when the key has no
// value or it doesn't decode as a T, which remember and flexible treat as
// missing.
fn (c &Cache) decoded[T](ctx context.Context, key string) !(T, bool) {
	raw, found := c.read(ctx, key, none)!
	if !found {
		return zero[T](), false
	}
	value := decode[T](key, raw) or { return zero[T](), false }
	return value, true
}

// check_decodes refuses a value that doesn't decode as a T, for the span
// of the read that found it.
fn check_decodes[T](key string, raw []u8) ! {
	decode[T](key, raw)!
}

fn decode[T](key string, raw []u8) !T {
	return json2.decode[T](raw.bytestr()) or {
		return DecodeError{
			message: "cache: the value of ${key} isn't a ${typeof[T]().name}: ${err.msg().all_before('\n')}"
		}
	}
}

fn encode[T](key string, value T) ![]u8 {
	text := jsontext.encode(value) or { return error('cache: encoding the value of ${key}: ${err.msg()}') }
	return text.bytes()
}

// incremented returns value, an integer's text, plus by.
fn incremented(value []u8, by i64) !([]u8, i64) {
	n := strconv.parse_int(value.bytestr(), 10, 64) or { return not_integer }
	total := n + by
	return total.str().bytes(), total
}

// owner_token returns a random lock owner, 26 characters of base32 as Go's
// rand.Text writes.
fn owner_token() string {
	alphabet := 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567'
	bytes := rand.bytes(26) or { panic(err) }
	mut out := []u8{len: 26}
	for i, b in bytes {
		out[i] = alphabet[b & 31]
	}
	return out.bytestr()
}

fn zero[T]() T {
	return []T{len: 1}[0]
}

// trace_summary describes the failure without the value.
pub fn (e DecodeError) trace_summary() tracing.TraceSummary {
	return tracing.TraceSummary{'decode', 'cache decode failed'}
}
