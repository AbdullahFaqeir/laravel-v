module queue

import context
import time

// A debounced job waits debounce_for after each dispatch, and runs only if
// no dispatch with the same debounce ID came after it, as the Go port's
// debounce.go: the cache keeps the ID of the latest dispatch.

const min_debounce_ttl = 5 * time.minute

fn debounce_keys(job string, id string) (string, string) {
	return 'laravel:debounce:' + job + ':' + id, 'laravel:debounce-wait:' + job + ':' + id
}

// claim_debounce records a debounced dispatch as the latest, and returns
// how long it waits, and whether it claimed the cache's latest key, which
// release_debounce gives back when the push fails. A job whose oldest
// waiting dispatch has waited max_wait runs at once, and isn't debounced.
fn (q Queue) claim_debounce(ctx context.Context, mut p Payload, options Options, wait time.Duration) !(time.Duration, bool) {
	if p.debounce_id == '' || options.debounce_for <= 0 {
		return wait, false
	}
	c := q.shared.cache
	latest, waiting_since := debounce_keys(p.job, p.debounce_id)
	ttl := if 10 * options.debounce_for > min_debounce_ttl {
		10 * options.debounce_for
	} else {
		min_debounce_ttl
	}
	c.put(ctx, latest, p.id, ttl)!
	mut waited := false
	if options.max_wait > 0 {
		now := now_of(ctx).unix()
		keep := if ttl > options.max_wait + options.debounce_for {
			ttl
		} else {
			options.max_wait + options.debounce_for
		}
		added := c.add(ctx, waiting_since, now, keep)!
		if !added {
			since, found := c.get[i64](ctx, waiting_since)!
			if found && now - since >= i64(options.max_wait / time.second) {
				c.forget(ctx, waiting_since)!
				waited = true
			}
		}
	}
	if waited {
		p.debounce_id = ''
	}
	mut held := wait
	if held == 0 && !waited {
		held = options.debounce_for
	}
	return held, true
}

// release_debounce forgets a dispatch that couldn't be pushed, when it is
// still the latest.
fn (q Queue) release_debounce(ctx context.Context, job string, debounce_id string, id string) {
	latest, _ := debounce_keys(job, debounce_id)
	current, found := q.shared.cache.get[string](ctx, latest) or { return }
	if found && current == id {
		q.shared.cache.forget(ctx, latest) or {}
	}
}

// superseded reports whether a later dispatch replaced a debounced job.
fn (q Queue) superseded(ctx context.Context, p &Payload) bool {
	if p.debounce_id == '' {
		return false
	}
	latest, waiting_since := debounce_keys(p.job, p.debounce_id)
	current, found := q.shared.cache.get[string](ctx, latest) or {
		q.shared.logger.warn(ctx, "a debounced job couldn't be checked in the cache: " + err.msg())
		return false
	}
	if found && current != p.id {
		return true
	}
	q.shared.cache.forget(ctx, waiting_since) or {}
	return false
}
