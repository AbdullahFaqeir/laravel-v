# Logging

- [Introduction](#introduction)
- [Configuration](#configuration)
    - [Available Channels](#available-channels)
    - [Log Levels](#log-levels)
- [Writing Log Messages](#writing-log-messages)
    - [Contextual Information](#contextual-information)
    - [Hidden Context](#hidden-context)
    - [Package Loggers](#package-loggers)
- [What the Framework Logs](#what-the-framework-logs)
- [Customizing the Handler](#customizing-the-handler)

<a name="introduction"></a>
## Introduction

To help you learn more about what's happening within your application,
Laravel for V logs with `laravel.log`, a port of Go's `log/slog`, which
the Go port logs with: the same levels, attributes, groups, and text and
JSON handlers, writing the same bytes.

<a name="configuration"></a>
## Configuration

| Variable | Default | What it sets |
| --- | --- | --- |
| `LOG_CHANNEL` | `stderr` | Where logs go, comma-separated |
| `LOG_LEVEL` | `info` | The lowest level written |
| `LOG_FORMAT` | `text` | `text` or `json` |
| `LOG_DAILY_DAYS` | `14` | How many daily files to keep; `0` keeps them all |
| `LOG_<CHANNEL>_LEVEL`, `LOG_<CHANNEL>_FORMAT` | | A channel's own level and format |

<a name="available-channels"></a>
### Available Channels

| Channel | Where |
| --- | --- |
| `stderr` | Standard error |
| `stdout` | Standard output |
| `daily` | A file a day in `storage/logs`, such as `laravel-2026-11-12.log` |
| `laravel-cloud-socket` | Laravel Cloud's log socket |

```ini
LOG_CHANNEL=stderr,daily
LOG_DAILY_LEVEL=warning
LOG_DAILY_FORMAT=json
```

JSON lines have UTC times, lowercase levels and a `message`, with the
context's values under `context`, as Laravel writes them.

<a name="log-levels"></a>
### Log Levels

The levels are `debug`, `info`, `warning` (or `warn`) and `error`.
Laravel's other names are read as the nearest: `notice` as `info`, and
`critical`, `alert` and `emergency` as `error`. Levels for packages follow
a comma, matched by a package's full path or its last segments:
`LOG_LEVEL=info,sms=debug`.

<a name="writing-log-messages"></a>
## Writing Log Messages

`log.from(ctx)` is the application's logger. Each method takes the
context, a message and attributes:

```v
log.from(r).info(r, 'Order placed.', log.attr('order', order.id), log.group('customer',
	log.attr('id', user.id)))
log.from(r).warn(r, 'Stock is low.', log.attr('sku', sku))
log.from(r).error(r, 'Payment failed.', log.err('error', err))
log.from(r).debug(r, 'Cache miss.', log.duration('elapsed', elapsed))
```

`log.attr` takes any value; `log.duration` writes a duration as Go does
(`1.5s`), and `log.err` an error's message.

<a name="contextual-information"></a>
## Contextual Information

`log.with` returns a context whose every log line carries more values,
which is how a request's lines carry its `request_id`:

```v
ctx := log.with(r, log.attr('tenant', 'acme'))
log.from(ctx).info(ctx, 'Imported.') // ... tenant=acme
```

The values travel with the context into queued jobs and background
work, so a job's lines carry the values of the request that dispatched
it. A command's lines carry `command=<name>`, and a worker's the job and
its ID.

<a name="hidden-context"></a>
### Hidden Context

Hidden values travel the same way but never appear in logs, such as who is
impersonating a user:

```v
ctx := log.with_hidden(r, 'impersonator', admin.id)
// later, in a job:
impersonator := log.hidden[i64](ctx, 'impersonator') or { 0 }
```

<a name="package-loggers"></a>
### Package Loggers

`in_package` names the package a logger's lines come from, which a
level per package in `LOG_LEVEL` matches:

```v
logger := log.from(ctx).in_package('app/sms')
logger.debug(ctx, 'Sending.') // written when LOG_LEVEL=info,sms=debug
```

The framework's own lines come from packages such as `laravel/db`, so
`LOG_LEVEL=info,db=debug` logs every statement with its SQL and duration.

<a name="what-the-framework-logs"></a>
## What the Framework Logs

- Each request with its status and duration: at the info level on a
  `local` terminal, and at debug elsewhere, where the platform's access
  log already has it.
- Server errors and failed commands, at the error level with their type.
- Each statement, cache operation and outgoing HTTP attempt at the debug
  level.
- Queue retries as warnings, and a job's last failure as an error.

<a name="customizing-the-handler"></a>
## Customizing the Handler

`log_handler` wraps the application's handler, to send logs elsewhere as
well:

```v
laravel.Options{
	log_handler: fn (next log.Handler, env &config.Env) log.Handler {
		return log.new_multi_handler(next, tracker_handler(env))
	}
}
```

`Options.logger` replaces the logger altogether, and a provider wraps the
handler with `app.log_handler`.
