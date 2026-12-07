# HTTP Session

- [Introduction](#introduction)
    - [Configuration](#configuration)
    - [Driver Prerequisites](#driver-prerequisites)
- [Interacting With the Session](#interacting-with-the-session)
    - [Retrieving Data](#retrieving-data)
    - [Storing Data](#storing-data)
    - [Flash Data](#flash-data)
    - [Deleting Data](#deleting-data)
    - [Regenerating the Session ID](#regenerating-the-session-id)
- [Reading Your Own Writes](#reading-your-own-writes)
- [Adding Custom Session Drivers](#adding-custom-session-drivers)

<a name="introduction"></a>
## Introduction

Since HTTP driven applications are stateless, sessions provide a way to
store information about the user across multiple requests. The routes of
`routes/web.v` run the `StartSession` middleware, which loads the
visitor's session before the handler and saves it after.

<a name="configuration"></a>
### Configuration

`SESSION_DRIVER` picks where sessions are kept:

| Driver | Where |
| --- | --- |
| `cookie` | The whole session, encrypted, in the session cookie (the default) |
| `file` | Files in `storage/framework/sessions` |
| `database` | A table of a database connection |
| `redis` | The Redis connection `SESSION_CONNECTION` names |
| `memory` | The process's memory, for tests |

| Variable | Default | What it sets |
| --- | --- | --- |
| `SESSION_LIFETIME` | `120` | Minutes a session lasts without a request |
| `SESSION_EXPIRE_ON_CLOSE` | `false` | End the session when the browser closes |
| `SESSION_ENCRYPT` | `false` | Encrypt what a store keeps |
| `SESSION_COOKIE` | `<app name>_session` | The session cookie's name |
| `SESSION_PATH`, `SESSION_DOMAIN` | `/`, none | The cookie's path and domain |
| `SESSION_SECURE_COOKIE` | `auto` | Send the cookie only over HTTPS; `auto` follows the request |
| `SESSION_HTTP_ONLY` | `true` | Keep the cookie from JavaScript |
| `SESSION_SAME_SITE` | `lax` | The cookie's SameSite |
| `SESSION_CONNECTION`, `SESSION_TABLE` | default, `sessions` | The database or Redis connection, and the table |

Expired sessions are swept by a lottery, 2 requests in 100, from the
stores that don't expire them themselves.

<a name="driver-prerequisites"></a>
### Driver Prerequisites

The `database` driver needs its table. Make it in a migration:

```v
fn create_sessions_table(ctx context.Context) ! {
	session.create_table(ctx, 'sessions')!
}
```

<a name="interacting-with-the-session"></a>
## Interacting With the Session

<a name="retrieving-data"></a>
### Retrieving Data

`r.session()` returns the request's session. Values are read by dot path,
as a type, with `session.value`:

```v
pub fn show(mut r web.Request) web.Response {
	mut s := r.session()
	theme := session.value[string](mut s, 'settings.theme') or { 'light' }
	count := session.value[int](mut s, 'cart.count') or { 0 }
	return web.text('${theme} ${count}')
}
```

`s.has(key)` reports whether a value other than null is there,
`s.exists(key)` whether the key is there at all, `s.all()` returns every
value, and `session.pull[T]` reads a value and removes it.

`r.has_session()` reports whether the route runs the session middleware;
a route without it has no session.

<a name="storing-data"></a>
### Storing Data

```v
mut s := r.session()
session.put(mut s, 'cart.items', items)
session.put(mut s, 'settings.theme', 'dark')
```

Values are kept as JSON, so any value V's JSON writes may be stored.

<a name="flash-data"></a>
### Flash Data

Flash data lasts for the next request only, as status messages should.
Most often you flash with a redirect:

```v
return web.redirect('/profile').with('status', 'Profile updated!')
```

or on the session itself:

```v
session.flash(mut s, 'status', 'Task was successful!')
session.now(mut s, 'status', 'Only for this request')
s.reflash()         // keep all flash data for one more request
s.keep('status')    // keep some of it
```

<a name="deleting-data"></a>
### Deleting Data

```v
s.forget('cart')
s.forget('cart.items', 'cart.count')
s.flush() // everything but the CSRF token
```

<a name="regenerating-the-session-id"></a>
### Regenerating the Session ID

Regenerating the session ID prevents session fixation attacks. Logging in
with the [auth](authentication.md) functions does it for you; to do it
yourself:

```v
s.regenerate()  // a new ID and CSRF token, keeping the data
s.invalidate()  // no data, a new ID and token: logging out
```

<a name="reading-your-own-writes"></a>
## Reading Your Own Writes

With read replicas, a person who just saved something may read from a
replica that hasn't caught up. `middleware.PreventStaleDatabaseReads`,
after `StartSession`, sends the session's reads to the writer for two
seconds after a request that wrote:

```v
m.web << middleware.PreventStaleDatabaseReads{}
```

<a name="adding-custom-session-drivers"></a>
## Adding Custom Session Drivers

A store is anything with `read`, `write` and `destroy`:

```v
pub interface Store {
mut:
	read(ctx context.Context, id string) !string
	write(ctx context.Context, id string, payload string, w session.Write) !
	destroy(ctx context.Context, id string) !
}
```

Register yours by name, and set `SESSION_DRIVER` to that name:

```v
laravel.Options{
	session_stores: {
		'memcached': session.Store(MemcachedStore{})
	}
}
```

A package registers one with `app.session_store(name, store)` in its
provider. A store may also implement `collect_garbage` to be swept by the
lottery, and `destroy_others` to end a user's other sessions when their
password changes.
