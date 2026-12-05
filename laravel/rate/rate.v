// Module rate caps how often an action can happen in a window of time,
// such as how many messages a user can send a minute or how many times
// someone can guess a password.
//
// attempt records an attempt for a key and checks it falls within a Limit.
// To count only some attempts, such as failed logins, use check, hit and
// clear. Counts live in the application's default cache, so the servers
// that share its store share the limits. Pass the request or the
// application's context to each function:
//
//	rate.attempt(r, 'messages:' + user_id, rate.per_minute(5)) or { return web.fail(err) }
//
// Limits are token buckets rather than counts that reset at once: a client
// can use its whole allowance at once, then gets capacity back steadily.
// With 60 attempts a minute, a client that makes 60 in a few seconds gets
// its next attempt about a second later; one that uses per_hour(1) gets its
// next an hour later. A refused attempt takes no capacity, so retrying
// doesn't lengthen the wait.
//
// A key keeps one bucket for each span of time it's limited over. When a
// key's limit over a span changes, such as when a team upgrades its plan,
// the share of the limit it used carries over.
//
// To throttle routes, add middleware.Throttle.
module rate

import context
import crypto.sha256
import math
import rand
import time
import laravel.cache
import laravel.date
import laravel.validation
import laravel.web

// Limit is how many attempts a span of time allows. Make one with
// per_second, per_minute, per_hour, per_day or per.
pub struct Limit {
	max  int
	span time.Duration
}

// per_second returns a Limit of max attempts a second. It panics when max
// is below 1.
pub fn per_second(max int) Limit {
	return per(max, time.second)
}

// per_minute returns a Limit of max attempts a minute.
pub fn per_minute(max int) Limit {
	return per(max, time.minute)
}

// per_hour returns a Limit of max attempts an hour.
pub fn per_hour(max int) Limit {
	return per(max, time.hour)
}

// per_day returns a Limit of max attempts in 24 hours.
pub fn per_day(max int) Limit {
	return per(max, 24 * time.hour)
}

// per returns a Limit of max attempts in span, such as
// per(100, 5 * time.minute). It cuts span to whole milliseconds, and panics
// when max is below 1 or span is shorter than a millisecond.
pub fn per(max int, span time.Duration) Limit {
	if max < 1 {
		panic('rate: a limit must allow at least one attempt, but it was given ${max}')
	}
	if span < time.millisecond {
		panic('rate: a limit\'s span must be at least a millisecond, but it was given ${span}')
	}
	return Limit{
		max:  max
		span: time.Duration(i64(span) / i64(time.millisecond) * i64(time.millisecond))
	}
}

// str writes the limit as "max/span", such as "60/1m0s".
pub fn (l Limit) str() string {
	return '${l.max}/${go_duration(l.span)}'
}

// interval is how long the limit takes to give one attempt back.
fn (l Limit) interval() i64 {
	n := i64(l.span) / l.max
	return if n < 1 { 1 } else { n }
}

// Quota is what a Limit has left after an attempt.
pub struct Quota {
pub:
	limit     int // the attempts the limit allows
	remaining int // the attempts allowed now
}

// TooManyAttempts is the error of an attempt over its Limit. Given to
// web.fail, it answers 429 Too Many Requests with Retry-After and
// X-RateLimit headers.
pub struct TooManyAttempts {
	Error
pub:
	limit       int           // the attempts the limit allows
	retry_after time.Duration // how long until the next attempt is allowed
	// refused is when the limit refused the attempt, on the application's
	// clock; none for the computer's clock now.
	refused ?time.Time
}

pub fn (e TooManyAttempts) msg() string {
	return 'Too Many Attempts.'
}

pub fn (e TooManyAttempts) code() int {
	return 429
}

// on turns the refusal into an input error on a field, so a form goes back
// with the visitor's input instead of to a 429 page. ":seconds" in message
// becomes the wait in whole seconds, rounded up:
//
//	rate.attempt(r, key, rate.per_minute(3)) or {
//		if err is rate.TooManyAttempts {
//			return web.fail(err.on('body', "You're commenting too often. Try again in :seconds seconds."))
//		}
//		return web.fail(err)
//	}
pub fn (e TooManyAttempts) on(field string, message string) web.InputError {
	return web.InputError{
		fields: validation.Errors([
			validation.FieldError{
				field:    field
				messages: [message.replace(':seconds', e.seconds().str())]
			},
		])
	}
}

// seconds is the wait in whole seconds, rounded up and at least 1.
fn (e TooManyAttempts) seconds() i64 {
	n := (i64(e.retry_after) + i64(time.second) - 1) / i64(time.second)
	return if n < 1 { 1 } else { n }
}

// response_headers returns the rate limit's response headers: Retry-After
// in whole seconds (at least 1), X-RateLimit-Limit, X-RateLimit-Remaining,
// and X-RateLimit-Reset, the Unix time of the next allowed attempt.
pub fn (e TooManyAttempts) response_headers() map[string]string {
	seconds := e.seconds()
	refused := e.refused or { time.now() }
	return {
		'Retry-After':           seconds.str()
		'X-Ratelimit-Limit':     e.limit.str()
		'X-Ratelimit-Remaining': '0'
		'X-Ratelimit-Reset':     (refused.unix() + seconds).str()
	}
}

// attempt records an attempt for key when it falls within limit and each of
// the more limits, and returns the Quota left, or fails with
// TooManyAttempts when a limit refuses it. Give that error to web.fail for
// a 429.
//
// An attempt under several limits, such as per_minute(10) and
// per_day(100), counts against all of them or none. The Quota is the one
// with the fewest attempts left, and a refusal has the longest wait. Give
// each limit on a key a span of its own. A failing cache fails attempt;
// a ctx without the application panics.
pub fn attempt(ctx context.Context, key string, limit Limit, more ...Limit) !Quota {
	mut limits := [limit]
	limits << more
	return count(ctx, cache_of(ctx, 'rate.attempt'), key, limits, .if_allowed)
}

// check reports whether an attempt for key would fall within limit,
// without recording one: it returns the Quota left, or fails with
// TooManyAttempts when none is left. hit records the attempt.
pub fn check(ctx context.Context, key string, limit Limit) !Quota {
	return count(ctx, cache_of(ctx, 'rate.check'), key, [limit], .never)
}

// hit records an attempt for key, even past limit.
pub fn hit(ctx context.Context, key string, limit Limit) ! {
	count(ctx, cache_of(ctx, 'rate.hit'), key, [limit], .always) or {
		if err is TooManyAttempts {
			return
		}
		return err
	}
}

// clear forgets the attempts recorded for key, such as after a login that
// worked.
pub fn clear(ctx context.Context, key string) ! {
	cache_of(ctx, 'rate.clear').forget(ctx, cache_key(key))!
}

// cache_of returns the application's default cache. function names the
// function that needed it, for the panic.
fn cache_of(ctx context.Context, function string) &cache.Cache {
	return cache.default_of(ctx, function)
}

// tries is how many times a count is tried when other attempts keep
// changing it at the same moment.
const tries = 100

enum Take {
	if_allowed
	never
	always
}

// cache_key is where the cache keeps a key's buckets. The limits aren't
// part of it, so a key keeps its count when its limit changes.
fn cache_key(key string) string {
	hash := sha256.sum256(key.bytes())
	return 'rate_limit:' + hash[..16].hex()
}

// Bucket is a key's count over one span. full is when the bucket is full
// again, in Unix nanoseconds: each attempt moves it a limit's interval
// later, and an attempt is allowed while that time is at most a span away.
// A key keeps a bucket for each span it's limited over, in order of span,
// so one compare and swap counts an attempt against all of them.
struct Bucket {
mut:
	span i64
	full i64
}

// count takes an attempt for key from a bucket for each limit, as take
// says, and returns the quota left or the refusal.
fn count(ctx context.Context, c &cache.Cache, given string, limits []Limit, take Take) !Quota {
	key := cache_key(given)
	for lost in 0 .. tries {
		now := date.now(ctx).unix_nano()
		stored, found := c.get[[]Bucket](ctx, key)!
		buckets, quota, refused := tally(stored, limits, now, take != .never)
		if take == .always || (take == .if_allowed && refused == none) {
			old := if found { ?[]Bucket(stored) } else { ?[]Bucket(none) }
			swapped := c.compare_and_swap[[]Bucket](ctx, key, old, buckets, lifetime(buckets,
				now))!
			if !swapped {
				back_off(lost)
				continue
			}
		}
		if r := refused {
			return r
		}
		return quota
	}
	return error('rate: the count ${key} kept changing while it was counted')
}

// tally returns a copy of the stored buckets, with one for each limit and
// the attempt counted in each when take is true. It also returns the quota
// with the fewest attempts left, and the refusal with the longest wait, or
// none when every limit allows the attempt.
fn tally(stored []Bucket, limits []Limit, now i64, take bool) ([]Bucket, Quota, ?TooManyAttempts) {
	// A bucket that's full again is the same as none.
	mut buckets := stored.filter(it.full > now)
	mut fewest := Quota{}
	mut refused := ?TooManyAttempts(none)
	for i, limit in limits {
		span := i64(limit.span) / i64(time.millisecond)
		mut at := 0
		for at < buckets.len && buckets[at].span < span {
			at++
		}
		if at == buckets.len || buckets[at].span != span {
			buckets.insert(at, Bucket{
				span: span
				full: now
			})
		}
		full, wait := limit.decide(buckets[at].full, now)
		if wait > 0 {
			longer := if r := refused { wait > r.retry_after } else { true }
			if longer {
				refused = TooManyAttempts{
					limit:       limit.max
					retry_after: wait
					refused:     time.unix_nanosecond(now / 1_000_000_000, int(now % 1_000_000_000))
				}
			}
		}
		if take {
			buckets[at].full = full
		}
		quota := limit.quota(buckets[at].full, now)
		if i == 0 || quota.remaining < fewest.remaining {
			fewest = quota
		}
	}
	return buckets, fewest, refused
}

// decide returns when a bucket full again at stored is full again after
// one more attempt, and how long the attempt must wait, zero when it's
// allowed.
fn (l Limit) decide(stored i64, now i64) (i64, time.Duration) {
	full := (if stored > now { stored } else { now }) + l.interval()
	latest := now + i64(l.span)
	if full <= latest {
		return full, 0
	}
	return full, time.Duration(full - latest)
}

// quota returns the attempts left in a bucket full again at full.
fn (l Limit) quota(full i64, now i64) Quota {
	used := if full - now > 0 { full - now } else { 0 }
	left := (i64(l.span) - used) / l.interval()
	remaining := math.min(math.max(left, i64(0)), i64(l.max))
	return Quota{
		limit:     l.max
		remaining: int(remaining)
	}
}

// lifetime keeps a key's buckets in the cache until the last of them is
// full again, when no buckets mean the same.
fn lifetime(buckets []Bucket, now i64) time.Duration {
	mut latest := buckets[0].full
	for b in buckets {
		if b.full > latest {
			latest = b.full
		}
	}
	d := latest - now
	return if d > i64(time.millisecond) { time.Duration(d) } else { time.millisecond }
}

// back_off waits a random time that grows with each lost race, so
// attempts that collide spread out.
fn back_off(lost int) {
	longest := i64(1) << (if lost < 6 { lost } else { 6 }) * i64(time.millisecond)
	time.sleep(time.Duration(rand.i64_in_range(0, longest) or { 0 }))
}

// go_duration writes a duration as Go's Duration.String does, such as
// 1m0s or 1h0m0s.
fn go_duration(d time.Duration) string {
	mut n := i64(d)
	if n == 0 {
		return '0s'
	}
	if n < i64(time.second) {
		if n % i64(time.millisecond) == 0 {
			return '${n / i64(time.millisecond)}ms'
		}
		if n % i64(time.microsecond) == 0 {
			return '${n / i64(time.microsecond)}µs'
		}
		return '${n}ns'
	}
	hours := n / i64(time.hour)
	n -= hours * i64(time.hour)
	minutes := n / i64(time.minute)
	n -= minutes * i64(time.minute)
	secs := n / i64(time.second)
	frac := n % i64(time.second)
	mut s := if frac == 0 {
		'${secs}s'
	} else {
		'${secs}.' + '${frac:09}'.trim_right('0') + 's'
	}
	if hours > 0 {
		return '${hours}h${minutes}m' + s
	}
	if minutes > 0 {
		return '${minutes}m' + s
	}
	return s
}
