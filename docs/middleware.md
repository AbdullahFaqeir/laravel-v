# Middleware

- [Introduction](#introduction)
- [Defining Middleware](#defining-middleware)
    - [Before and After Middleware](#before-and-after-middleware)
    - [Middleware From a Function](#middleware-from-a-function)
- [Registering Middleware](#registering-middleware)
    - [Global Middleware](#global-middleware)
    - [Middleware Groups](#middleware-groups)
    - [Assigning Middleware to Routes](#assigning-middleware-to-routes)
    - [Excluding Middleware](#excluding-middleware)
- [Middleware Parameters](#middleware-parameters)
- [Built-in Middleware](#built-in-middleware)
- [Trusted Proxies](#trusted-proxies)

<a name="introduction"></a>
## Introduction

Middleware inspect and filter the requests entering your application,
and see the responses on their way out. For example, `auth.Authenticate`
sends a guest to the login page, and `ValidateCSRFToken` refuses a
cross-site form without its token. Laravel for V includes the middleware
of Laravel's skeleton, and you can write your own.

<a name="defining-middleware"></a>
## Defining Middleware

A middleware is any type with a `handle` method that receives the request
and the next step, and returns a response:

```v
module middleware

import laravel.web

pub struct EnsureTokenIsValid {}

pub fn (m EnsureTokenIsValid) handle(mut r web.Request, next web.Next) web.Response {
	if r.input('token') != 'my-secret-token' {
		return web.redirect('/home')
	}
	return next(mut r)
}
```

If the token doesn't match, the middleware answers with a redirect and
the request never reaches the handler; otherwise `next` passes it on.
`next` always returns a finished response: a failure or a panic further
in is already an error response by then.

<a name="before-and-after-middleware"></a>
### Before and After Middleware

Work before calling `next` happens before the handler; work after it
sees the response:

```v
pub fn (m AddServerTiming) handle(mut r web.Request, next web.Next) web.Response {
	started := time.now()
	res := next(mut r)
	return res.with_header('Server-Timing', 'app;dur=${time.since(started).milliseconds()}')
}
```

A middleware may also pass values to the handler through the request's
context with `r.with_value(key, value)`, read back with `r.value(key)`.

<a name="middleware-from-a-function"></a>
### Middleware From a Function

`web.middleware_func` turns a plain function into a middleware:

```v
stamp := web.middleware_func(fn (mut r web.Request, next web.Next) web.Response {
	return next(mut r).with_header('X-Stamp', 'v1')
})
```

<a name="registering-middleware"></a>
## Registering Middleware

The `middleware` option receives the middleware lists to change:

```v
laravel.Options{
	middleware: fn (mut m laravel.Middleware, _ &config.Config) {
		m.global << web.Middleware(AddServerTiming{})
		m.web << auth.Session[models.User]{}
		m.api << middleware.throttle_per_minute(60)
	}
}
```

<a name="global-middleware"></a>
### Global Middleware

`m.global` runs on every request, before routing. It starts with
`SecurityHeaders`, `TrustHosts`, `HandleCORS`,
`PreventRequestsDuringMaintenance`, `SpoofMethods`, `TrimStrings` and
`ConvertEmptyStrings`.

<a name="middleware-groups"></a>
### Middleware Groups

`m.web` runs on the routes of `routes/web.v`, and starts with
`EncryptCookies`, `StartSession` and `ValidateCSRFToken`. `m.api` runs on
the routes of `routes/api.v`, and starts empty.

Change a default middleware's settings with `replace`, which swaps every
middleware of the same type, in whichever lists have it; `remove` takes
middleware of a type out:

```v
middleware: fn (mut m laravel.Middleware, _ &config.Config) {
	m.replace(middleware.TrimStrings{
		except: ['name']
	})
	m.replace(middleware.EncryptCookies{
		except: ['appearance']
	})
	m.remove(middleware.ConvertEmptyStrings{})
}
```

<a name="assigning-middleware-to-routes"></a>
### Assigning Middleware to Routes

A router's `middleware` returns a router whose routes run them, in order,
and a route's own `middleware` run after its router's:

```v
mut users := route.middleware(web.Middleware(auth.Authenticate{}))
users.get('/profile', profile.show)
users.post('/messages', messages.store).middleware(middleware.throttle_per_minute(10))
```

<a name="excluding-middleware"></a>
### Excluding Middleware

`without` skips middleware of a type on a route or a router, wherever it
was attached, whatever its fields hold:

```v
route.post('/webhooks/stripe', stripe_webhook).without(middleware.ValidateCSRFToken{})
```

<a name="middleware-parameters"></a>
## Middleware Parameters

Middleware take their parameters as fields:

```v
pub struct EnsureUserHasRole {
	role string
}

pub fn (m EnsureUserHasRole) handle(mut r web.Request, next web.Next) web.Response {
	user := auth.user[models.User](r) or { return web.abort(401) }
	if user.role != m.role {
		return web.abort(403)
	}
	return next(mut r)
}

// route.middleware(web.Middleware(EnsureUserHasRole{role: 'editor'}))
```

<a name="built-in-middleware"></a>
## Built-in Middleware

The `laravel.middleware` module has these, besides the defaults:

| Middleware | What it does |
| --- | --- |
| `Throttle` | Limits requests per user or address; see [Rate Limiting](rate-limiting.md) |
| `CacheHeaders` | Sets `Cache-Control` and ETags on successful `GET` answers |
| `ValidateSignature` | Lets only signed, unexpired URLs through; see [URL Generation](urls.md) |
| `PreventStaleDatabaseReads` | Reads from the writer for a moment after a person's write |
| `RequireFeature` | Lets a request through only when a feature is active |
| `HandleCORS` | CORS, by default for `api/*` |

The `auth` module adds `Authenticate`, `RedirectIfAuthenticated`,
`RequireVerifiedEmail`, `RequirePassword` and `Session[User]`; see
[Authentication](authentication.md).

```v
route.middleware(web.Middleware(middleware.CacheHeaders{
	public:  true
	max_age: time.hour
	etag:    true
})).get('/pricing', pricing.show)
```

`HandleCORS` takes the settings of the rs/cors library the Go port uses:
`paths`, `allowed_origins`, `allowed_methods`, `allowed_headers`,
`exposed_headers`, `max_age` and `allow_credentials`:

```v
m.replace(middleware.HandleCORS{
	paths:           ['api/*']
	allowed_origins: ['https://app.example.com']
})
```

`TrustHosts` trusts `APP_URL`'s host and the ones its `hosts` lists, and
answers any other `Host` with a 400 outside the `local` and `testing`
environments.

<a name="trusted-proxies"></a>
## Trusted Proxies

Behind a load balancer, list the proxies whose `X-Forwarded-For`,
`-Proto` and `-Host` headers the application believes, as addresses,
networks or `*` for whichever proxy calls it:

```v
middleware: fn (mut m laravel.Middleware, _ &config.Config) {
	m.proxies = ['10.0.0.0/8', '192.168.1.1']
}
```

The visitor's address, `r.ip`, is then the last address in the chain
that isn't a trusted proxy, and forwarded headers from anyone else are
removed. On Laravel Cloud (`LARAVEL_CLOUD=true`) Cloud's proxies are
trusted for you.
