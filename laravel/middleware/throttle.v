module middleware

import time
import laravel.auth
import laravel.rate
import laravel.web

// Throttle limits how many requests each client makes to a route or a
// group, counting them in the application's cache with rate.attempt:
//
//	route.middleware(middleware.Throttle{limit: rate.per_minute(60)}).post('/messages', messages.store)
//
// A signed-in user counts by user ID, across devices and addresses; a
// guest by IP address. The user comes from auth.Session or auth.Via, so on
// a route with a request guard, add Throttle after auth.Via.
//
// A request over the limit doesn't reach the handler: it gets 429 Too Many
// Requests with Retry-After. Every response has X-RateLimit-Limit and
// X-RateLimit-Remaining. Routes with the same limits share a client's
// count, unless their throttles name buckets of their own.
pub struct Throttle {
pub:
	// limit is each client's limit; 60 requests a minute when left zero.
	limit rate.Limit
	// and lists more limits every request must also be within, such as
	// rate.per_day(1000) beside a limit a minute. A request over any of
	// them takes nothing from any.
	and []rate.Limit
	// bucket gives the route or group a count of its own instead of the
	// one routes with the same limits share. The bucket's name, not its
	// limits, names the count, so it carries over when a client's limit
	// changes, such as on a plan upgrade.
	bucket string
	// by counts under a key of your own instead of the user or the
	// address, such as "team:42" for a limit the whole team shares.
	by string
	// global shares one count between every client, over by. Give a global
	// throttle a bucket, so unrelated global throttles don't share one.
	global bool
}

// throttle_per_second returns a Throttle of max requests a second.
pub fn throttle_per_second(max int) Throttle {
	return Throttle{
		limit: rate.per_second(max)
	}
}

// throttle_per_minute returns a Throttle of max requests a minute.
pub fn throttle_per_minute(max int) Throttle {
	return Throttle{
		limit: rate.per_minute(max)
	}
}

// throttle_per_hour returns a Throttle of max requests an hour.
pub fn throttle_per_hour(max int) Throttle {
	return Throttle{
		limit: rate.per_hour(max)
	}
}

// throttle_per_day returns a Throttle of max requests a day.
pub fn throttle_per_day(max int) Throttle {
	return Throttle{
		limit: rate.per_day(max)
	}
}

// throttle_per returns a Throttle of max requests in every.
pub fn throttle_per(max int, every time.Duration) Throttle {
	return Throttle{
		limit: rate.per(max, every)
	}
}

// with_bucket returns a copy of the throttle with a count of its own.
pub fn (m Throttle) with_bucket(name string) Throttle {
	return Throttle{
		...m
		bucket: name
	}
}

// with_key returns a copy of the throttle that counts under the key by,
// instead of the user or the address.
pub fn (m Throttle) with_key(by string) Throttle {
	return Throttle{
		...m
		by: by
	}
}

// with_limits returns a copy of the throttle with more limits beside its
// own.
pub fn (m Throttle) with_limits(limits ...rate.Limit) Throttle {
	mut and := m.and.clone()
	and << limits
	return Throttle{
		...m
		and: and
	}
}

// globally returns a copy of the throttle that shares one count between
// every client.
pub fn (m Throttle) globally() Throttle {
	return Throttle{
		...m
		global: true
	}
}

// handle checks the request against the limits, fails with
// rate.TooManyAttempts when it's over one, or runs next and gives the
// response X-RateLimit-Limit and X-RateLimit-Remaining.
pub fn (m Throttle) handle(mut r web.Request, next web.Next) web.Response {
	limit := if m.limit == rate.Limit{} { rate.per_minute(60) } else { m.limit }
	quota := rate.attempt(r, m.key(r, limit), limit, ...m.and) or { return web.fail(err) }
	mut res := next(mut r)
	// An inner throttle, or the handler's own rate limit, may have left
	// fewer requests than this one, and the client should see the fewest.
	reported := res.header.get_custom('X-RateLimit-Remaining') or { '' }
	if reported != '' && reported.int().str() == reported && reported.int() <= quota.remaining {
		return res
	}
	res.header.set_custom('X-RateLimit-Limit', quota.limit.str()) or {}
	res.header.set_custom('X-RateLimit-Remaining', quota.remaining.str()) or {}
	return res
}

// key names whose requests count together.
fn (m Throttle) key(r &web.Request, limit rate.Limit) string {
	mut key := 'throttle'
	if m.bucket != '' {
		key += '|bucket:' + go_quote(m.bucket)
	} else {
		key += ':' + limit.str()
		for more in m.and {
			key += ':' + more.str()
		}
	}
	user := auth.id(r)
	if m.global {
		key += '|global'
	} else if m.by != '' {
		key += '|by:' + go_quote(m.by)
	} else if user != '' {
		key += '|user:' + user
	} else {
		key += '|ip:' + r.ip
	}
	return key
}

// go_quote quotes a string as Go's strconv.Quote does for printable text.
fn go_quote(s string) string {
	return '"' + s.replace_each(['\\', '\\\\', '"', '\\"', '\n', '\\n', '\t', '\\t']) + '"'
}
