module laravel

import context
import sync
import laravel.foundation

// OnceIds numbers the functions that once and once_for return.
@[heap]
struct OnceIds {
mut:
	mu &sync.Mutex = sync.new_mutex()
	n  u64
}

const once_ids = &OnceIds{}

fn next_once_id() u64 {
	mut ids := once_ids
	ids.mu.lock()
	defer {
		ids.mu.unlock()
	}
	ids.n++
	return ids.n
}

// OnceValue holds a value once remembers.
@[heap]
struct OnceValue[T] {
	value T
}

// once wraps work so it runs at most once in each unit of work (each
// request, job try, command, scheduled task, or test client's context).
// Later calls in the same unit return the remembered value or error, and
// calls at the same time wait for the first, so middleware and handlers
// can share one query:
//
//	const user_count = laravel.once[i64](fn (ctx context.Context) !i64 {
//		return model.query[models.User]().count(ctx)
//	})
//
// Background work started from a request shares the request's values. A
// call that panics or whose context ends isn't remembered. The function
// once returns panics when ctx carries no unit of work, or when work needs
// its own value (directly or through another such function), which would
// wait forever.
pub fn once[T](work fn (ctx context.Context) !T) fn (ctx context.Context) !T {
	id := 'once:${next_once_id()}'
	return fn [id, work] [T](ctx context.Context) !T {
		return remembered[T](foundation.once(ctx, 'laravel.once', id, fn [work] [T](ctx context.Context) !voidptr {
			value := work(ctx)!
			return voidptr(&OnceValue[T]{
				value: value
			})
		}))
	}
}

// once_for wraps work so it runs at most once for each key in each unit
// of work, remembering each key's value as once does:
//
//	const find_user = laravel.once_for[i64, models.User](fn (ctx context.Context, id i64) !models.User {
//		return model.find[models.User](ctx, id)
//	})
//
// Keys are told apart by their text, as string interpolation writes it.
pub fn once_for[K, T](work fn (ctx context.Context, key K) !T) fn (ctx context.Context, key K) !T {
	id := 'once_for:${next_once_id()}'
	return fn [id, work] [K, T](ctx context.Context, key K) !T {
		return remembered[T](foundation.once(ctx, 'laravel.once_for', '${id}:${key}', fn [work, key] [K, T](ctx context.Context) !voidptr {
			value := work(ctx, key)!
			return voidptr(&OnceValue[T]{
				value: value
			})
		}))
	}
}

fn remembered[T](r foundation.Remembered) !T {
	if err := r.err {
		return err
	}
	return unsafe { &OnceValue[T](r.value) }.value
}
