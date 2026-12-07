# Concurrency and Background Work

- [Introduction](#introduction)
- [Background Work](#background-work)
- [Ticks](#ticks)
- [Running Work Concurrently](#running-work-concurrently)
    - [Running Functions at the Same Time](#running-functions-at-the-same-time)
    - [Working Through a List](#working-through-a-list)
    - [Timeouts and Races](#timeouts-and-races)
- [Once per Unit of Work](#once-per-unit-of-work)

<a name="introduction"></a>
## Introduction

Not all work belongs on a queue. Some can run after the response without
the durability of a job, some must run again and again inside the server
and workers, and some is quicker done in parallel. Laravel for V has a
tool for each.

<a name="background-work"></a>
## Background Work

`laravel.background` runs work on a thread of its own after the request,
command or job that starts it has moved on:

```v
pub fn store(mut r web.Request) web.Response {
	post := create_post(mut r) or { return web.fail(err) }
	laravel.background(r, fn [post] (ctx context.Context) ! {
		warm_feeds(ctx, post)!
	})
	return web.redirect('/posts')
}
```

The work keeps its context's values (the request ID, logged values) but
not its cancellation or its transaction. Inside a transaction it starts
once the outermost one commits, and not at all after a rollback. Its
error or panic is reported, with the request's method and path.

A command waits for its background work before it exits. The server and
the queue workers wait when they stop, for up to
`SERVER_SHUTDOWN_TIMEOUT` seconds, then cancel what still runs with a
`web.ShutdownError`. Tests wait with `client.app.wait_background(ctx)!`.

<a name="ticks"></a>
## Ticks

Ticks are work that runs again and again in the server, each queue
worker, and each long-running command that asks for them, such as
flushing counters kept in memory:

```v
laravel.Options{
	ticks: [
		laravel.Tick{
			name:            'flush-view-counts'
			every:           10 * time.second
			jitter:          time.second
			run_on_shutdown: true
			when:            fn (h laravel.Host) bool {
				return h.is_server()
			}
			run:             fn (ctx context.Context) ! {
				counts.flush(ctx)!
			}
		},
	]
}
```

| Field | What it does |
| --- | --- |
| `name` | Names the tick in logs (`tick=<name>`) and reports |
| `every` | How often it runs |
| `jitter` | A random delay up to this long, so servers don't run it in step |
| `immediately` | Run it once when the process starts |
| `run_on_shutdown` | Run it once more when the process stops |
| `when` | Which processes run it: `is_server()`, `is_worker()`, `is_command()` |

`laravel.current_host(ctx)` says which process work runs in. A tick
without a name, with a repeated name, without an interval, or with a
jitter as long as its interval stops the application.

<a name="running-work-concurrently"></a>
## Running Work Concurrently

`laravel.task` runs functions at the same time. Each keeps the caller's
context, runs as work of its own in the caller's transaction, and returns
a panic as a `web.PanicError`.

<a name="running-functions-at-the-same-time"></a>
### Running Functions at the Same Time

`task.run` runs functions at the same time and cancels the others at the
first error; `task.both` returns two values:

```v
user, orders := task.both(r, fn [id] (ctx context.Context) !models.User {
	return model.find[models.User](ctx, id)
}, fn [id] (ctx context.Context) ![]models.Order {
	return model.query[models.Order]().where_eq('user_id', id).get(ctx)
})!
```

`task.new_group(ctx)` collects a changing set of functions with
`start`, and `wait` returns the first error. `task.start` begins work
that `wait` collects later.

<a name="working-through-a-list"></a>
### Working Through a List

`map_items` and `each` work through a list with at most `limit` calls at
once:

```v
pages := task.map_items(r, urls, 4, fn (ctx context.Context, url string) !string {
	res := httpclient.get(ctx, url)!
	return res.text()
})!
```

<a name="timeouts-and-races"></a>
### Timeouts and Races

```v
quote := task.timeout(r, 2 * time.second, fetch_quote)! // a task.TimeoutError answers 504
fastest := task.first(r, from_primary, from_mirror)!
task.sleep(r, time.second)! // pauses until the context ends
```

<a name="once-per-unit-of-work"></a>
## Once per Unit of Work

`laravel.once` makes a function that runs at most once in each unit of
work (a request, a job's try, a command, a scheduled task), sharing its
result with every caller:

```v
current_team := laravel.once[models.Team](fn (ctx context.Context) !models.Team {
	return load_team(ctx)
})

team := current_team(r)! // a query the first time, the same value after
```

Make the function once, where your services are built, and call it from
any request: each request runs it at most once.

`laravel.once_for` does the same for each key. Calls at the same time
share the first; a call that panicked or whose context ended is
forgotten.
