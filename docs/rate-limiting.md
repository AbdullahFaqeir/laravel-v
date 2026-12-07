# Rate Limiting

- [Introduction](#introduction)
- [Limits](#limits)
- [Limiting Attempts](#limiting-attempts)
    - [Counting Only Some Attempts](#counting-only-some-attempts)
    - [Several Limits at Once](#several-limits-at-once)
- [Limiting Routes](#limiting-routes)
    - [Segmenting Limits](#segmenting-limits)

<a name="introduction"></a>
## Introduction

Laravel for V includes a simple to use rate limiting abstraction which,
in conjunction with your application's cache, provides an easy way to
limit any action during a specified window of time. Limits are token
buckets: a client can use its whole allowance at once, then gets capacity
back steadily. Counts live in the application's default cache, so the
servers that share it share the limits.

<a name="limits"></a>
## Limits

```v
rate.per_second(10)
rate.per_minute(60)
rate.per_hour(1000)
rate.per_day(10_000)
rate.per(100, 5 * time.minute)
```

<a name="limiting-attempts"></a>
## Limiting Attempts

`rate.attempt` records an attempt for a key when it falls within the
limit, and returns what is left. Over the limit it fails with
`rate.TooManyAttempts`, which `web.fail` answers with `429 Too Many
Requests`, `Retry-After` and the `X-RateLimit` headers:

```v
pub fn send_message(mut r web.Request) web.Response {
	user := auth.user[models.User](r) or { return web.abort(401) }
	quota := rate.attempt(r, 'send-message:${user.id}', rate.per_minute(5)) or {
		return web.fail(err)
	}
	// Send the message... quota.remaining attempts are left.
	_ = quota
	return web.no_content()
}
```

A refused attempt takes no capacity, so retrying doesn't lengthen the
wait. A job that fails with a 429 is released until the limit allows it.

<a name="counting-only-some-attempts"></a>
### Counting Only Some Attempts

To count only some attempts, such as failed logins, `check` asks without
recording, `hit` records, and `clear` forgets. The starter's login does
this:

```v
key := 'login:' + form.email.to_lower() + '|' + r.ip
rate.check(r, key, login_limit) or {
	if err is rate.TooManyAttempts {
		return web.fail(err.on('email', 'Too many login attempts. Please try again in :seconds seconds.'))
	}
	return web.fail(err)
}
auth.attempt(mut r, form.email, form.password, form.remember) or {
	rate.hit(r, key, login_limit) or { return web.fail(err) }
	return web.fail(err)
}
rate.clear(r, key) or { return web.fail(err) }
```

`on(field, message)` turns the refusal into a validation error on a
field, so a form goes back with the visitor's input.

<a name="several-limits-at-once"></a>
### Several Limits at Once

An attempt under several limits counts against all of them or none:

```v
rate.attempt(r, 'export:${user.id}', rate.per_minute(10), rate.per_day(100)) or {
	return web.fail(err)
}
```

<a name="limiting-routes"></a>
## Limiting Routes

The `Throttle` middleware limits how many requests each client makes to a
route or a group. A logged-in user counts by ID, across devices; a guest
by IP address:

```v
mut limited := route.middleware(middleware.throttle_per_minute(60))
limited.post('/messages', messages.store)

route.post('/uploads', uploads.store).middleware(middleware.Throttle{
	limit: rate.per_minute(10)
	and:   [rate.per_day(500)]
})
```

Every response gets `X-RateLimit-Limit` and `X-RateLimit-Remaining`. On a
route with a request guard (`auth.Via`), add `Throttle` after it.

<a name="segmenting-limits"></a>
### Segmenting Limits

Routes with the same limits share a client's count unless their throttles
name a `bucket`. `by` counts under a key of your own, such as a team, and
`global` shares one count between every client:

```v
middleware.Throttle{
	limit:  rate.per_minute(100)
	bucket: 'search'
	global: true
}
```
