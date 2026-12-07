# Queues

- [Introduction](#introduction)
    - [Connections and Queues](#connections-and-queues)
    - [Driver Notes and Prerequisites](#driver-notes-and-prerequisites)
- [Creating Jobs](#creating-jobs)
    - [Generating Job Classes](#generating-job-classes)
    - [Job Structure](#job-structure)
    - [Registering Jobs](#registering-jobs)
    - [Models in Jobs](#models-in-jobs)
    - [Unique Jobs](#unique-jobs)
    - [Debounced Jobs](#debounced-jobs)
- [Job Middleware](#job-middleware)
- [Dispatching Jobs](#dispatching-jobs)
    - [Delayed Dispatching](#delayed-dispatching)
    - [Synchronous Dispatching](#synchronous-dispatching)
    - [Jobs and Database Transactions](#jobs-and-database-transactions)
    - [Customizing the Queue and Connection](#customizing-the-queue-and-connection)
    - [Retries, Backoff and Timeouts](#retries-backoff-and-timeouts)
    - [Releasing, Deleting and Failing a Job](#releasing-deleting-and-failing-a-job)
- [Job Chaining](#job-chaining)
- [Job Batching](#job-batching)
- [Running the Queue Worker](#running-the-queue-worker)
- [Dealing With Failed Jobs](#dealing-with-failed-jobs)
- [Job Events](#job-events)
- [Testing](#testing)

<a name="introduction"></a>
## Introduction

While building your web application, you may have some tasks, such as
sending an email or processing an upload, that take too long to perform
during a typical web request. Queues let you create jobs that run in the
background, so your application answers at once.

<a name="connections-and-queues"></a>
### Connections and Queues

`QUEUE_CONNECTION` picks the default connection:

| Connection | What it does |
| --- | --- |
| `database` | Keeps jobs in the `jobs` table (the default with a database) |
| `redis` | Keeps jobs in Redis, `REDIS_QUEUE_CONNECTION` and `REDIS_QUEUE` |
| `sqs` | Keeps jobs on Amazon SQS, `SQS_PREFIX`, `SQS_QUEUE` and `SQS_SUFFIX` |
| `cloud` | Laravel Cloud's managed queues, from `LARAVEL_CLOUD_MANAGED_QUEUES_CONFIG` |
| `sync` | Runs the job at once and returns its error (the default without a database) |
| `discard` | Drops every job |

Each connection has queues: named lists of jobs. `DB_QUEUE` (`default`)
names the database connection's default queue.

<a name="driver-notes-and-prerequisites"></a>
### Driver Notes and Prerequisites

The database connection needs its tables; the starter's migrations make
them, with the failed jobs and batches tables:

```v
fn create_jobs_table(ctx context.Context) ! {
	queue.create_tables(ctx)!
}
```

A queue on SQS named `*.fifo` keeps each group's jobs in order and refuses
delays; a delay longer than SQS's 15 minutes is sent in hops, and
`SQS_OVERFLOW_ENABLED=true` keeps a payload over 1 MiB in the cache.

<a name="creating-jobs"></a>
## Creating Jobs

<a name="generating-job-classes"></a>
### Generating Job Classes

`make:job` writes a job into `jobs/` and adds it to `jobs.all()`:

```sh
v run . make:job ProcessPodcast
```

<a name="job-structure"></a>
### Job Structure

A job is a struct whose fields are its data, written as JSON when it's
queued, with a `handle` method:

```v
module jobs

import context
import time
import laravel.queue

pub struct ProcessPodcast {
pub:
	podcast_id i64
}

pub fn (j ProcessPodcast) job_options() queue.Options {
	return queue.Options{
		tries:   3
		backoff: [10 * time.second, time.minute]
	}
}

pub fn (j ProcessPodcast) handle(ctx context.Context) ! {
	// Process the uploaded podcast...
}
```

The context carries the application, so `handle` queries, caches and
logs as a handler does. It carries the values the dispatching request
logged with (and its hidden ones), and continues its trace.

A job may also have:

- `job_options()`: its queue, tries, backoff, timeout and the other
  options below;
- `failed(ctx, err)`: called when the job fails for good;
- `middleware()`: job middleware;
- `job_name()`: its name in the queue, by default its type's name with
  its module, such as `jobs.ProcessPodcast`;
- `should_queue()`: false to skip queueing it.

<a name="registering-jobs"></a>
### Registering Jobs

A worker runs only the job types it knows, so list each one:

```v
pub fn all() []queue.Definition {
	return [
		queue.job[ProcessPodcast](),
	]
}
```

`queue.job[T]()` finds a job's optional methods when the program
compiles.

<a name="models-in-jobs"></a>
### Models in Jobs

A field marked `@[laravel.queue.Model]` holds a model (or an option of
one, or a list): the queue stores its key, and reads the row again before
each attempt, so the job works on fresh data:

```v
pub struct SendInvoice {
pub:
	order models.Order @[laravel.queue.Model]
}
```

A job whose model is gone is deleted, or failed with
`fail_when_missing_models: true`. `@[laravel.queue.Model(connection:
'reporting')]` reads it from another connection.

<a name="unique-jobs"></a>
### Unique Jobs

A job with a `unique_id` method is queued only while no job of its type
with that ID is queued or running:

```v
pub fn (j UpdateSearchIndex) unique_id() string {
	return j.product_id.str()
}

pub fn (j UpdateSearchIndex) job_options() queue.Options {
	return queue.Options{
		unique_for:              time.hour
		unique_until_processing: true
	}
}
```

The lock lives in the cache (`unique_via` names another store). A
dispatch that finds it held queues nothing and dispatches a
`queue.UniqueJobSkipped` event.

<a name="debounced-jobs"></a>
### Debounced Jobs

With `debounce_for` and a `debounce_id` method, only the latest of quick
dispatches runs, once no other has come for that long (or after
`max_wait`):

```v
pub fn (j ReindexUser) debounce_id() string {
	return j.user_id.str()
}

pub fn (j ReindexUser) job_options() queue.Options {
	return queue.Options{
		debounce_for: 10 * time.second
		max_wait:     time.minute
	}
}
```

<a name="job-middleware"></a>
## Job Middleware

Job middleware wrap each attempt, such as to rate limit it:

```v
pub fn (j ProcessPodcast) middleware() []queue.Middleware {
	return [
		fn (ctx context.Context, next fn (ctx context.Context) !) ! {
			rate.attempt(ctx, 'podcasts', rate.per_minute(10))!
			next(ctx)!
		},
	]
}
```

A job that fails with a 429 and a `Retry-After`, such as
`rate.TooManyAttempts`, is released until the limit allows it.

<a name="dispatching-jobs"></a>
## Dispatching Jobs

```v
pub fn store(mut r web.Request) web.Response {
	podcast := create_podcast(mut r) or { return web.fail(err) }
	queue.dispatch(r, jobs.ProcessPodcast{
		podcast_id: podcast.id
	}) or { return web.fail(err) }
	return web.redirect('/podcasts')
}
```

`dispatch` returns the job's ID. `bulk` queues several jobs of one type at
once.

<a name="delayed-dispatching"></a>
### Delayed Dispatching

```v
queue.delay(10 * time.minute).dispatch(r, job)!
queue.delay_until(tomorrow).dispatch(r, job)!
```

<a name="synchronous-dispatching"></a>
### Synchronous Dispatching

`dispatch_sync` runs the job at once, in the current process, and returns
its error.

<a name="jobs-and-database-transactions"></a>
### Jobs and Database Transactions

A job dispatched inside a database transaction is queued once the
transaction commits, and not at all if it rolls back, so a worker never
looks for a row that isn't there yet.

<a name="customizing-the-queue-and-connection"></a>
### Customizing the Queue and Connection

```v
queue.on_queue('podcasts').dispatch(r, job)!
queue.on_connection('sqs').on_queue('orders.fifo').on_group('customer-7').dispatch(r, job)!
```

A job's `job_options` may name its queue too.

<a name="retries-backoff-and-timeouts"></a>
### Retries, Backoff and Timeouts

| Option | What it does |
| --- | --- |
| `tries` | Attempts before the job fails for good (1 by default) |
| `backoff` | Waits before each retry; the last repeats |
| `timeout` | How long an attempt may run; past it its context is cancelled |
| `retry_for` | Retry for this long instead of a number of tries |
| `max_errors` | With `retry_for`, fail after this many errors |

`queue.attempt_of(ctx).number` says which attempt runs.

<a name="releasing-deleting-and-failing-a-job"></a>
### Releasing, Deleting and Failing a Job

`handle` decides how an attempt ends by what it returns:

```v
pub fn (j ProcessPodcast) handle(ctx context.Context) ! {
	if !ready(ctx, j.podcast_id)! {
		return queue.release(30 * time.second) // try again later
	}
	if gone(ctx, j.podcast_id)! {
		return queue.delete() // nothing to do
	}
	transcode(ctx, j.podcast_id) or { return queue.fail(err) } // fail for good
}
```

Any other error is retried while tries remain. A panic fails the attempt.

<a name="job-chaining"></a>
## Job Chaining

A chain runs jobs one after another, stopping at one that fails for good.
V's lists hold one type, so each job goes in through `queue.step`, and
each callback through `queue.callback`:

```v
queue.chain(queue.step(ProcessPodcast{
	podcast_id: 7
}), queue.step(OptimizePodcast{
	podcast_id: 7
}), queue.step(ReleasePodcast{
	podcast_id: 7
})).catch(queue.callback(NotifyFailure{
	podcast_id: 7
})).dispatch(r)!
```

A callback is a type listed with `queue.job` that has `catch(ctx, batch,
err)` in place of `handle`.

<a name="job-batching"></a>
## Job Batching

A batch runs jobs at once and tracks them together:

```v
id := queue.batch(queue.step(ImportCsv{
	part: 1
}), queue.step(ImportCsv{
	part: 2
})).name('Import').then(queue.callback(ImportDone{})).catch(queue.callback(ImportFailed{})).finally(queue.callback(Tidy{})).allow_failures().dispatch(r)!
```

`then` runs once every job succeeded, `catch` at the first failure, and
`finally` once all have ended; a failure cancels the batch unless it
allows failures. A chain can be a member of a batch (`chain.step()`), and
a batch a step of a chain.

Inside `handle`, `queue.attempt_of(ctx)` can `prepend_to_chain`,
`append_to_chain`, `add_to_batch` and `cancel_batch`. `queue.find_batch`
reads a batch's progress, and `queue:retry-batch` and
`queue:prune-batches` manage them.

<a name="running-the-queue-worker"></a>
## Running the Queue Worker

```sh
v run . queue:work
v run . queue:work redis --queue=high,default --concurrency=4
v run . queue:work --max-jobs=1000 --max-time=3600
v run . queue:work --stop-when-empty
```

A worker claims each job once, renews its reservation while it runs,
logs each retry as a warning and the last failure as an error, and runs
the application's [ticks](background.md#ticks). A stopping worker lets
running jobs finish, for up to `SERVER_SHUTDOWN_TIMEOUT` seconds.

After a deploy, `queue:restart` asks every worker to stop once its jobs
finish, so your process manager starts the new code. `queue:pause` and
`queue:continue` pause a queue.

<a name="dealing-with-failed-jobs"></a>
## Dealing With Failed Jobs

A job that fails for good goes to the `failed_jobs` table:

```sh
v run . queue:failed                 # list them
v run . queue:retry 5                # put one back on its queue
v run . queue:retry all
v run . queue:forget 5
v run . queue:flush                  # delete them all
```

<a name="job-events"></a>
## Job Events

Workers dispatch `queue.JobProcessed` and `queue.JobFailed` as
[events](events.md).

<a name="testing"></a>
## Testing

`queuetest.new` records dispatched jobs in place of queueing them:

```v
fn test_podcasts_are_processed() {
	client := tests.new(laraveltest.Setup{})
	jobs_fake := queuetest.new(client.context())

	client.post('/podcasts', {
		'title': 'Hello'
	})

	jobs_fake.assert_pushed[jobs.ProcessPodcast]()
	jobs_fake.assert_pushed_matching[jobs.ProcessPodcast](fn (j jobs.ProcessPodcast) bool {
		return j.podcast_id > 0
	})
	jobs_fake.assert_not_pushed[jobs.OptimizePodcast]()
}
```

`queuetest.attempt` runs one attempt of a job and says how it ended,
`assert_chained` and `assert_batched` check chains and batches, and
`queuetest.test_driver` checks a driver of your own against the queue's
contract.
