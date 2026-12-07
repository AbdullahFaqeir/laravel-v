# Request Lifecycle

- [Introduction](#introduction)
- [Lifecycle Overview](#lifecycle-overview)
    - [First Steps](#first-steps)
    - [Building the Application](#building-the-application)
    - [The Kernel](#the-kernel)
    - [Middleware Groups](#middleware-groups)
    - [Routing and Handlers](#routing-and-handlers)
    - [Finishing Up](#finishing-up)
- [The Context](#the-context)
- [Units of Work](#units-of-work)

<a name="introduction"></a>
## Introduction

When using any tool in the "real world", you feel more confident if you
understand how that tool works. This page gives a high-level overview of
how Laravel for V answers a request, so the rest of the documentation
has a frame to hang on.

<a name="lifecycle-overview"></a>
## Lifecycle Overview

<a name="first-steps"></a>
### First Steps

Every run of your application starts in `main.v`, which hands the
application's options to `laravel.run`:

```v
fn main() {
	laravel.run(bootstrap.options())
}
```

`laravel.run` builds the application and runs the command line it was
given. With no command, or with `serve`, it starts the HTTP server; any
other word names a console command, such as `migrate` or `queue:work`.

<a name="building-the-application"></a>
### Building the Application

`laravel.new(options)` builds the application in this order:

1. The root directory is found by walking up from the working directory
   to the `v.mod` file, unless `Options.root` names it.
2. `.env` is read and the configuration is built from the environment.
3. Each service provider's `config` function runs, then the
   application's own `configure`.
4. Each service provider's `register` function runs, then the
   application's own `register`, so the application can replace what a
   package registered.
5. Routes, middleware, commands, migrations, listeners, jobs and the
   schedule are put together and checked.
6. Each provider's `boot` runs, then the application's `booted`.

Every problem found along the way is collected. If there are any, the
application prints them all and exits with status 1, before it serves a
request.

<a name="the-kernel"></a>
### The Kernel

The server hands each request to the kernel, which:

1. trusts the forwarded headers of the proxies you listed, and works out
   the visitor's address, scheme and host;
2. keeps the request's `X-Request-Id` if it is reasonable, or makes one;
3. trims a trailing slash, unless the path is a directory of `public/`;
4. answers the health route, such as `/up`, before any middleware runs;
5. runs the global middleware, then the route's group and its own
   middleware, then the handler;
6. renders any error as an error page or JSON, logs the request with its
   status and duration, and sends the response with its request ID.

<a name="middleware-groups"></a>
### Middleware Groups

The global middleware runs on every request:

| Middleware | What it does |
| --- | --- |
| `SecurityHeaders` | Sets `X-Frame-Options` and `X-Content-Type-Options` |
| `TrustHosts` | Refuses a `Host` that isn't `APP_URL`'s, outside local and testing |
| `HandleCORS` | Answers CORS for `api/*` |
| `PreventRequestsDuringMaintenance` | Answers 503 while the application is down |
| `SpoofMethods` | Reads `_method` from a form, for `PUT`, `PATCH` and `DELETE` |
| `TrimStrings` | Trims the input's strings |
| `ConvertEmptyStrings` | Makes empty strings null |

Routes in `routes/web.v` also run the `web` group:

| Middleware | What it does |
| --- | --- |
| `EncryptCookies` | Encrypts and decrypts cookies |
| `StartSession` | Loads and saves the session |
| `ValidateCSRFToken` | Refuses cross-site writes without the session's token |

Routes in `routes/api.v` run the `api` group, which is empty by default,
under the `/api` prefix. See [Middleware](middleware.md) to change the
groups.

<a name="routing-and-handlers"></a>
### Routing and Handlers

The router picks the most specific route: a literal segment beats a
`{param}`, which beats a `{wildcard...}`. A path with routes for other
methods answers 405 with an `Allow` header; a path with no route serves a
file from `public/`, then the fallback route, then a 404.

A handler is a function from a request to a response:

```v
fn show(mut r web.Request) web.Response {
	return web.text('Hello')
}
```

Handlers run on a thread of their own, under the route's timeout (30
seconds by default); a handler that takes longer is answered with a 503.

<a name="finishing-up"></a>
### Finishing Up

After the response has been sent, the request's `on_finish` cleanups
run, and work handed to `laravel.background` starts. A stopping server
waits up to `SERVER_SHUTDOWN_TIMEOUT` seconds for requests and
background work in progress.

<a name="the-context"></a>
## The Context

The request is a `context.Context`. It carries the application, so
everything the framework offers is reached through it, with no globals:

```v
fn store(mut r web.Request) web.Response {
	cfg := config.from(r)                        // the configuration
	users := db.table('users').count(r) or { return web.fail(err) }
	cache.put(r, 'users', users, time.hour) or { return web.fail(err) }
	log.from(r).info(r, 'Counted.', log.attr('users', users))
	return web.text('${cfg.app.name}: ${users} users')
}
```

Jobs, commands, scheduled tasks and test clients get a context that
carries the application in the same way, so the same functions work
everywhere. A context also carries the request's ID, the values you log
with `log.with`, the current database transaction and the current trace
span.

<a name="units-of-work"></a>
## Units of Work

A request, a job's attempt, a command, a scheduled task and a test
client's context are each a *unit of work*. Some things last for exactly
one: `cache.memo()` remembers reads for the rest of it, feature flags
remember what they read, and `laravel.once` runs its function at most
once in it.
