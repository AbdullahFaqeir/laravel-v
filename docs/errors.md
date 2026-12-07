# Error Handling

- [Introduction](#introduction)
- [Configuration](#configuration)
- [Failing a Request](#failing-a-request)
    - [HTTP Exceptions](#http-exceptions)
    - [Errors With a Status](#errors-with-a-status)
- [Reporting Errors](#reporting-errors)
    - [Ignoring Errors](#ignoring-errors)
    - [Reporting Errors Yourself](#reporting-errors-yourself)
- [Rendering Errors](#rendering-errors)
    - [Errors That Render Themselves](#errors-that-render-themselves)
    - [Custom Error Pages](#custom-error-pages)
- [Panics](#panics)

<a name="introduction"></a>
## Introduction

When something goes wrong in a handler, Laravel for V renders it for the
visitor, as an error page or as JSON for a client that expects it, and
logs and reports the errors that are the application's fault. Errors are
V's ordinary errors: a function that can fail returns a result, and a
handler passes a failure on with `web.fail(err)`.

<a name="configuration"></a>
## Configuration

`APP_DEBUG` decides how much an error shows. In debug mode a server
error's page and JSON show its message. Otherwise visitors see "Server
Error", and the message goes to the log with the request's ID, which the
response carries in `X-Request-Id`.

> [!WARNING]
> Keep `APP_DEBUG` off in production: error messages can hold secrets.

<a name="failing-a-request"></a>
## Failing a Request

`web.fail` turns any error into a response:

```v
pub fn show(mut r web.Request) web.Response {
	post := model.find[models.Post](r, r.path_value('post')) or { return web.fail(err) }
	return web.json(post)
}
```

An error that has an HTTP status keeps it: a missing model is a 404, a
validation failure a 422, an authorization denial a 403, a rate limit a
429. Any other error is a 500, which is logged and reported.

<a name="http-exceptions"></a>
### HTTP Exceptions

`web.abort` stops a request with a status, and `abort_with` with a
message the visitor may read:

```v
return web.abort(404)
return web.abort_with(403, 'You may not edit this post.')
```

The error behind them is a `web.HttpError`, which a function deeper down
may return too:

```v
fn find_order(ctx context.Context, id i64) !Order {
	return db.table('orders').where_eq('id', id).first[Order](ctx) or {
		return web.HttpError{
			status:  404
			message: 'No such order.'
		}
	}
}
```

<a name="errors-with-a-status"></a>
### Errors With a Status

Any error type chooses its status with a `code()` method that returns an
HTTP error status. An error with `response_headers()` adds headers to the
response that renders it, as a rate limit adds `Retry-After`.

```v
struct PaymentRequired {
	Error
}

fn (e PaymentRequired) msg() string {
	return 'Your trial has ended.'
}

fn (e PaymentRequired) code() int {
	return 402
}
```

Client errors (4xx) are never reported; their message is what the visitor
reads.

<a name="reporting-errors"></a>
## Reporting Errors

Server errors are logged at the error level with the request's method,
path and ID, and passed to the `report` hook, which sends them to an error
tracker:

```v
laravel.Options{
	errors: web.Errors{
		report: fn (ctx context.Context, err IError) {
			tracker.capture(ctx, err)
		}
	}
}
```

Reports come from everywhere the application runs: requests, failed jobs,
scheduled tasks, commands, background work and work after a commit.

<a name="ignoring-errors"></a>
### Ignoring Errors

`ignore` keeps an error out of the log and the report hook:

```v
errors: web.Errors{
	ignore: fn (err IError) bool {
		return err is CardDeclined
	}
}
```

<a name="reporting-errors-yourself"></a>
### Reporting Errors Yourself

Report an error you handled, so it still reaches the log and the
tracker:

```v
charge(ctx, order) or {
	laravel.report(ctx, err)
	return web.redirect('/checkout/retry')
}
```

<a name="rendering-errors"></a>
## Rendering Errors

`render` gives an error a response of its own, and `respond` sees every
error response, defaults included, to change it; return `none` to keep
the default:

```v
errors: web.Errors{
	render:  fn (_ &web.Request, err IError) ?web.Response {
		if web.status_of(err) == 410 {
			return web.text('It left.').with_status(410)
		}
		return none
	}
	respond: fn (_ &web.Request, res web.Response, _ IError) ?web.Response {
		return res.with_header('X-Error', 'yes')
	}
}
```

A provider's hooks combine with the application's: every `ignore` and
`report` runs, the application's `render` comes first and its `respond`
last.

<a name="errors-that-render-themselves"></a>
### Errors That Render Themselves

An error type with a `respond` method renders its own response:

```v
fn (e PaymentRequired) respond(r &web.Request) ?web.Response {
	return web.redirect('/billing')
}
```

<a name="custom-error-pages"></a>
### Custom Error Pages

Error pages are views named for their status, `errors/404.html`, or
`errors/4xx.html` and `errors/5xx.html` for the statuses without one. See
[Views](views.md#error-pages). An [Inertia](inertia.md) application may
name an `error_page` component instead.

<a name="panics"></a>
## Panics

A panic in a handler, a job or a command is recovered, logged with its
message and reported as a `web.PanicError`, and the request answers 500.
Panics are for programmer errors, such as calling a function that needs
the application's context without one; their messages say how to fix the
call.
