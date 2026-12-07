module cache

import context
import time
import laravel.log
import laravel.tracing

// Traced runs a cache's operations on its store, each in a span of the
// context's span when it's traced, and logs each key it reads, writes or
// removes at the debug level, without the key's prefix or its value.
struct Traced {
mut:
	store  Store
	prefix string
}

// ops returns the cache's store, with its operations traced and logged.
fn (c &Cache) ops() Traced {
	return Traced{
		store:  c.store
		prefix: c.prefix
	}
}

// ValueCheck refuses a value that a read found, such as one that doesn't
// decode as the type the read wants.
type ValueCheck = fn (key string, raw []u8) !

fn (mut t Traced) get(ctx context.Context, key string) !([]u8, bool) {
	return t.get_checked(ctx, key, none)
}

// get_checked reads key. With check, a value that it refuses fails the
// read's span with check's error, as the Go port's traced Get; only a
// traced read decodes the value an extra time.
fn (mut t Traced) get_checked(ctx context.Context, key string, check ?ValueCheck) !([]u8, bool) {
	sctx, mut span := t.start(ctx, 'cache.get', key)
	value, found := t.store.get(sctx, key) or {
		end(mut span, err)
		return err
	}
	t.log(sctx, if found { 'cache hit' } else { 'cache missed' }, key)
	if mut s := span {
		s.set(tracing.bool_attr('cache.hit', found))
		mut failed := ?IError(none)
		if found {
			if refuse := check {
				refuse(key.trim_string_left(t.prefix), value) or { failed = err }
			}
		}
		s.end(failed)
	}
	return value, found
}

// get_many reads several keys from a ManyStore in one span, as the Go
// port's traced GetMany.
fn (mut t Traced) get_many(ctx context.Context, keys []string, check ?ValueCheck) ![]Found {
	sctx, mut span := t.start(ctx, 'cache.get', '')
	mut store := t.store
	mut values := []Found{}
	if mut store is ManyStore {
		values = store.get_many(sctx, keys) or {
			end(mut span, err)
			return err
		}
	}
	mut failed := ?IError(none)
	for i, key in keys {
		t.log(sctx, if values[i].found { 'cache hit' } else { 'cache missed' }, key)
		if span != none && failed == none && values[i].found {
			if refuse := check {
				refuse(key.trim_string_left(t.prefix), values[i].value) or { failed = err }
			}
		}
	}
	end(mut span, failed)
	return values
}

// put_many writes several keys to a ManyStore in one span.
fn (mut t Traced) put_many(ctx context.Context, values map[string][]u8, ttl time.Duration) ! {
	sctx, mut span := t.start(ctx, 'cache.put', '')
	mut store := t.store
	if mut store is ManyStore {
		store.put_many(sctx, values, ttl) or {
			end(mut span, err)
			return err
		}
	}
	for key, _ in values {
		t.log(sctx, 'cache written', key)
	}
	end(mut span, none)
}

fn (mut t Traced) put(ctx context.Context, key string, value []u8, ttl time.Duration) ! {
	sctx, mut span := t.start(ctx, 'cache.put', key)
	t.store.put(sctx, key, value, ttl) or {
		end(mut span, err)
		return err
	}
	t.log(sctx, 'cache written', key)
	end(mut span, none)
}

fn (mut t Traced) compare_and_swap(ctx context.Context, key string, old ?[]u8, value []u8, ttl time.Duration) !bool {
	sctx, mut span := t.start(ctx, 'cache.put', key)
	swapped := t.store.compare_and_swap(sctx, key, old, value, ttl) or {
		end(mut span, err)
		return err
	}
	if swapped {
		t.log(sctx, 'cache written', key)
	}
	end(mut span, none)
	return swapped
}

fn (mut t Traced) increment(ctx context.Context, key string, by i64) !(i64, bool) {
	sctx, mut span := t.start(ctx, 'cache.increment', key)
	total, found := t.store.increment(sctx, key, by) or {
		end(mut span, err)
		return err
	}
	if found {
		t.log(sctx, 'cache written', key)
	}
	end(mut span, none)
	return total, found
}

fn (mut t Traced) forget(ctx context.Context, key string) ! {
	sctx, mut span := t.start(ctx, 'cache.remove', key)
	t.store.forget(sctx, key) or {
		end(mut span, err)
		return err
	}
	t.log(sctx, 'cache forgotten', key)
	end(mut span, none)
}

fn (mut t Traced) flush(ctx context.Context) ! {
	sctx, mut span := t.start(ctx, 'cache.flush', '')
	t.store.flush(sctx) or {
		end(mut span, err)
		return err
	}
	t.log(sctx, 'cache flushed', '')
	end(mut span, none)
}

// log logs a message for the key, without its prefix, on the logger of the
// application ctx carries.
fn (t &Traced) log(ctx context.Context, message string, key string) {
	logger := log.from(ctx).in_package('laravel/cache')
	if !logger.enabled(ctx, log.level_debug) {
		return
	}
	mut attrs := [log.attr('store', store_name(t.store))]
	if key != '' {
		attrs << log.attr('key', key.trim_string_left(t.prefix))
	}
	logger.debug(ctx, message, ...attrs)
}

// start starts an operation's span, or none when ctx isn't traced.
fn (t &Traced) start(ctx context.Context, operation string, key string) (context.Context, ?tracing.Span) {
	mut tracer := tracing.child(ctx) or { return ctx, none }
	mut attrs := [tracing.Attr{'cache.store', store_name(t.store)}]
	if key != '' {
		attrs << tracing.Attr{'cache.key', key.trim_string_left(t.prefix)}
	}
	sctx, span := tracer.start(ctx, operation, .client, time.now(), attrs)
	return sctx, span
}

fn end(mut span ?tracing.Span, failed ?IError) {
	if mut s := span {
		s.end(failed)
	}
}

// store_name names a store for its logs and spans: memory, database,
// failover or discard for this module's stores, and the module's name for
// another's.
fn store_name(store Store) string {
	name := store.type_name().trim_left('&')
	return match name.all_after_last('.') {
		'MemoryStore' { 'memory' }
		'DatabaseStore' { 'database' }
		'FailoverStore' { 'failover' }
		'DiscardStore' { 'discard' }
		else { name.all_before_last('.').all_after_last('.') }
	}
}
