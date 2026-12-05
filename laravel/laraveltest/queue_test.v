// The queue in an application, as the Go port's queue_test.go checks it,
// on SQLite: the sync connection, the database driver and its worker,
// retries, backoff, retry_for, rate limits, failed jobs and the queue
// commands, middleware, attempts and the fake.
module laraveltest

import context
import math
import os
import sync
import time
import laravel
import laravel.config
import laravel.db
import laravel.db.sqlite
import laravel.event
import laravel.log
import laravel.mail
import laravel.mail.resend
import laravel.mailtest
import laravel.queue
import laravel.queuetest
import laravel.rate
import laravel.tracing

// Notes are what the test jobs write down, by key.
@[heap]
struct Notes {
mut:
	mu &sync.Mutex = sync.new_mutex()
	m  map[string][]string
}

const notes = &Notes{}

// note writes down what happened under a key, and returns how many times
// it has.
fn note(key string, what string) int {
	mut n := notes
	n.mu.lock()
	defer {
		n.mu.unlock()
	}
	mut list := n.m[key] or { []string{} }
	list << what
	n.m[key] = list
	return list.filter(it == what).len
}

fn noted(key string) []string {
	mut n := notes
	n.mu.lock()
	defer {
		n.mu.unlock()
	}
	return (n.m[key] or { []string{} }).clone()
}

struct NoteJob {
	key  string
	note string
	fail int
}

fn (j NoteJob) handle(ctx context.Context) ! {
	if note(j.key, j.note) <= j.fail {
		return error('${j.note} failed')
	}
}

fn (j NoteJob) failed(ctx context.Context, err IError) ! {
	note(j.key, 'failed: ' + err.msg())
}

struct RetriedJob {
	key  string
	fail int
}

fn (j RetriedJob) job_options() queue.Options {
	return queue.Options{
		tries: 3
	}
}

fn (j RetriedJob) handle(ctx context.Context) ! {
	if note(j.key, 'ran') <= j.fail {
		return error('the service timed out')
	}
}

fn (j RetriedJob) failed(ctx context.Context, err IError) ! {
	note(j.key, 'failed')
}

struct TriedJob {
	key   string
	tries int
}

fn (j TriedJob) job_options() queue.Options {
	return queue.Options{
		tries: j.tries
	}
}

fn (j TriedJob) handle(ctx context.Context) ! {
	note(j.key, 'ran')
	return error('the service timed out')
}

struct WaitingJob {
	key string
}

fn (j WaitingJob) job_options() queue.Options {
	return queue.Options{
		tries:   2
		backoff: [time.hour]
	}
}

fn (j WaitingJob) handle(ctx context.Context) ! {
	note(j.key, 'ran')
	return error('not yet')
}

// OptionsJob carries its options' lengths of time in its fields, in
// seconds.
struct OptionsJob {
	key       string
	tries     int
	backoff   int
	retry_for int
}

fn (j OptionsJob) job_options() queue.Options {
	return queue.Options{
		tries:     j.tries
		backoff:   if j.backoff > 0 { [time.Duration(j.backoff) * time.second] } else { [] }
		retry_for: time.Duration(j.retry_for) * time.second
	}
}

fn (j OptionsJob) handle(ctx context.Context) ! {
	note(j.key, 'ran')
	return error('not yet')
}

struct UploadJob {
	uploaded bool
	gone     bool
}

fn (j UploadJob) handle(ctx context.Context) ! {
	if j.gone {
		return queue.delete()
	}
	if !j.uploaded {
		return queue.release(30 * time.second)
	}
}

struct SlowJob {}

fn (j SlowJob) job_options() queue.Options {
	return queue.Options{
		timeout: 20 * time.millisecond
	}
}

fn (j SlowJob) handle(ctx context.Context) ! {
	mut c := ctx
	for _ in 0 .. 500 {
		err := c.err()
		if err !is none {
			return err
		}
		time.sleep(10 * time.millisecond)
	}
}

struct NumberJob {
	key string
}

fn (j NumberJob) handle(ctx context.Context) ! {
	attempt := queue.attempt_of(ctx)
	note(j.key, 'run ${attempt.number} of ${attempt.name} on ${attempt.connection}:${attempt.queue}')
}

struct GuardedJob {
	key  string
	skip bool
}

fn (j GuardedJob) middleware() []queue.Middleware {
	key, skip := j.key, j.skip
	around := fn [key] (name string) queue.Middleware {
		return fn [key, name] (ctx context.Context, next fn (ctx context.Context) !) ! {
			if name == 'outer' {
				note(key, 'middleware for ' + config.from(ctx).app.name)
			}
			note(key, 'before ' + name)
			next(ctx) or {
				note(key, 'after ' + name)
				return err
			}
			note(key, 'after ' + name)
		}
	}
	skipping := fn [skip] (ctx context.Context, next fn (ctx context.Context) !) ! {
		if skip {
			return queue.delete()
		}
		next(ctx)!
	}
	return [around('outer'), skipping, around('inner')]
}

fn (j GuardedJob) handle(ctx context.Context) ! {
	note(j.key, 'handle')
}

struct PollJob {
	key string
}

fn (j PollJob) job_options() queue.Options {
	return queue.Options{
		retry_for: time.hour
	}
}

fn (j PollJob) handle(ctx context.Context) ! {
	note(j.key, 'polled')
	return queue.release(time.minute)
}

struct LimitedJob {
	key   string
	brief bool
}

fn (j LimitedJob) job_options() queue.Options {
	return queue.Options{
		retry_for: if j.brief { 30 * time.second } else { time.hour }
	}
}

fn (j LimitedJob) middleware() []queue.Middleware {
	key := j.key
	return [
		queue.Middleware(fn [key] (ctx context.Context, next fn (ctx context.Context) !) ! {
			rate.attempt(ctx, key, rate.per_minute(1))!
			next(ctx)!
		}),
	]
}

fn (j LimitedJob) handle(ctx context.Context) ! {
	note(j.key, 'ran')
}

struct PanickingJob {
	key string
}

fn (j PanickingJob) handle(ctx context.Context) ! {
	note(j.key, 'ran')
	panic('the disk is full')
}

const test_jobs = [queue.job[NoteJob](), queue.job[RetriedJob](), queue.job[TriedJob](),
	queue.job[WaitingJob](), queue.job[OptionsJob](), queue.job[UploadJob](),
	queue.job[SlowJob](), queue.job[NumberJob](), queue.job[GuardedJob](),
	queue.job[PollJob](), queue.job[LimitedJob](), queue.job[PanickingJob](),
	queue.job[TenantJob]()]

// queued_listener_options is queue_options with a listener that queues
// a ReceiptJob for each QueuedOrder.
fn queued_listener_options(env map[string]string, listener laravel.QueuedListener) laravel.Options {
	return laravel.Options{
		...queue_options(env)
		listeners: [laravel.Listener(listener)]
	}
}

fn queue_key(name string) string {
	return '${name}-${time.now().unix_nano()}'
}

fn queue_options(env map[string]string) laravel.Options {
	mut all := {
		'APP_ENV':  'testing'
		'APP_NAME': 'Queued'
	}
	for k, v in env {
		all[k] = v
	}
	return laravel.Options{
		root:       '/nonexistent-laravel-root'
		drivers:    [sqlite.driver]
		jobs:       test_jobs
		migrations: [
			db.Migration{
				name: '0001_01_01_000002_create_jobs_table'
				run:  queue.create_tables
			},
		]
		env:        all
	}
}

fn sync_client() &Client {
	return new(queue_options({}), Setup{})
}

// queue_client is an application whose jobs go to the database
// connection, with its tables.
fn queue_client() &Client {
	return new(queue_options({
		'QUEUE_CONNECTION': 'database'
	}), refresh_database: true)
}

fn test_the_sync_connection_runs_a_job_and_returns_its_error() {
	q := queue.from(sync_client().context())
	key := queue_key('sync')
	ctx := sync_client().context()

	q.dispatch(ctx, NoteJob{
		key:  key
		note: 'first'
	})!
	q.dispatch(ctx, NoteJob{
		key:  key
		note: 'second'
		fail: 1
	}) or { assert err.msg() == 'second failed', 'dispatch returned ${err.msg()}, want the job\'s error' }

	assert noted(key) == ['first', 'second', 'failed: second failed']
}

fn test_delays_reports_whether_a_connections_jobs_wait_for_a_worker() {
	connections := {
		'inline': queue.Connection{
			driver: queue.SyncDriver{}
		}
		'later':  queue.Connection{
			driver: queue.DiscardDriver{}
		}
	}
	app := laravel.new(laravel.Options{
		root:              os.temp_dir()
		env:               {
			'APP_ENV': 'production'
		}
		queue_connections: connections
	})!
	q := queue.from(app.context())
	for connection, want in {
		'':        false
		'sync':    false
		'inline':  false
		'later':   true
		'discard': true
	} {
		assert q.delays(connection) == want, connection
	}
	in_tests := queue.from(new(laravel.Options{
		root:              os.temp_dir()
		env:               {
			'APP_ENV': 'testing'
		}
		queue_connections: connections
	}, Setup{}).context())
	assert !in_tests.delays('later'), 'in testing the job goes to the default, sync, connection'
}

struct Unlisted {}

fn (u Unlisted) handle(ctx context.Context) ! {}

fn test_a_job_type_that_isnt_listed_doesnt_dispatch() {
	queue.dispatch(sync_client().context(), Unlisted{}) or {
		assert err.msg().contains('add queue.job[laraveltest.Unlisted]() to laravel.Options.jobs'), err.msg()
		return
	}
	assert false, 'an unlisted job dispatched'
}

fn test_queue_configuration_mistakes_stop_the_application() {
	problem := queue_startup_problem(laravel.Options{
		root:      os.temp_dir()
		env:       {
			'QUEUE_CONNECTION': 'database'
		}
		configure: fn (mut cfg config.Config, mut _ config.Env) {
			cfg.queue.connections['beanstalkd'] = config.QueueConnection{
				driver: 'beanstalkd'
			}
		}
		jobs:      [queue.job[NoteJob](), queue.job[NoteJob]()]
	})
	for want in ['QUEUE_CONNECTION is set to database, but the application has no database',
		'the queue connection beanstalkd has the driver "beanstalkd"'] {
		assert problem.contains(want), problem
	}
}

fn queue_startup_problem(opts laravel.Options) string {
	try_new(opts, Setup{}) or { return err.msg() }
	return ''
}

fn test_the_worker_runs_the_jobs_on_a_database_queue() {
	c := queue_client()
	key := queue_key('database')
	ids := queue.bulk(c.context(), [NoteJob{
		key:  key
		note: 'a'
	}, NoteJob{
		key:  key
		note: 'b'
	}, NoteJob{
		key:  key
		note: 'c'
	}])!
	assert ids.len == 3
	assert noted(key).len == 0, 'the jobs ran at dispatch'
	c.assert_database_count('jobs', 3)

	c.command('queue:work --stop-when-empty').assert_successful().assert_error_output_contains('Processing jobs from `database:default`.').assert_error_output_contains('laraveltest.NoteJob')

	assert noted(key) == ['a', 'b', 'c']
	c.assert_database_count('jobs', 0)
}

fn test_delayed_bulk_jobs_wait_out_their_delay() {
	c := queue_client()
	key := queue_key('delayed')
	queue.delay(time.hour).bulk(c.context(), [NoteJob{
		key:  key
		note: 'a'
	}, NoteJob{
		key:  key
		note: 'b'
	}])!

	c.command('queue:work --stop-when-empty').assert_successful()
	assert noted(key).len == 0, 'the worker ran the jobs before the delay passed'

	c.travel(time.hour + time.minute)
	c.command('queue:work --stop-when-empty').assert_successful()
	assert noted(key) == ['a', 'b']
}

fn test_delay_until_waits_until_a_time_on_the_applications_clock() {
	c := sync_client()
	fake := queuetest.new(c.context())
	now := time.unix(1_898_845_200) // 2030-03-04 09:00 UTC
	c.travel_to(now)
	ctx := c.context()

	queue.delay_until(now.add(2 * time.hour)).dispatch(ctx, NoteJob{
		note: 'later'
	})!
	queue.delay_until(now.add(-time.hour)).dispatch(ctx, NoteJob{
		note: 'passed'
	})!

	fake.assert_pushed_matching(fn (job queuetest.Job[NoteJob]) bool {
		return job.job.note == 'later' && job.delay == 2 * time.hour
	})
	fake.assert_pushed_matching(fn (job queuetest.Job[NoteJob]) bool {
		return job.job.note == 'passed' && job.delay == 0
	})
}

fn test_a_job_logs_each_retry_as_a_warning_and_only_its_last_failure_as_an_error() {
	mut logs := &QueueLogs{}
	c := new(laravel.Options{
		...queue_options({
			'QUEUE_CONNECTION': 'database'
		})
		logger: log.new(log.new_text_handler(logs, level: log.level_info))
	}, refresh_database: true)
	queue.dispatch(c.context(), TriedJob{
		key:   queue_key('logged')
		tries: 3
	})!

	c.command('queue:work --stop-when-empty').assert_successful()

	mut warned, mut reported := 0, 0
	for line in logs.all().split_into_lines() {
		if !line.contains('the service timed out') {
			continue
		}
		if line.contains('level=WARN') && line.contains('will be retried') {
			warned++
		} else if line.contains('level=ERROR') {
			reported++
		}
	}
	assert warned == 2 && reported == 1, 'logged ${warned} warnings and ${reported} errors with the job\'s error, want 2 and 1:\n${logs.all()}'
}

fn test_a_job_that_runs_out_of_its_retry_for_keeps_its_last_error() {
	c := queue_client()
	key := queue_key('retry_for')
	c.travel_to(time.unix(1_898_845_200))
	queue.dispatch(c.context(), OptionsJob{
		key:       key
		retry_for: 3600
		backoff:   40 * 60
	})!

	c.command('queue:work --stop-when-empty').assert_successful()
	c.assert_database_count('failed_jobs', 0)

	c.travel(41 * time.minute)
	c.command('queue:work --stop-when-empty').assert_successful().assert_error_output_contains("has run out of its retry_for, so it won't be retried: not yet")
	c.assert_database_count('failed_jobs', 1)
	c.assert_database_has('failed_jobs', {
		'error': db.Value("queue: laraveltest.OptionsJob has run out of its retry_for, so it won't be retried: not yet")
	})
}

fn test_retry_for_counts_on_the_applications_clock() {
	c := queue_client()
	key := queue_key('poll')
	c.travel_to(time.unix(1_898_845_200))
	queue.dispatch(c.context(), PollJob{
		key: key
	})!

	c.command('queue:work --stop-when-empty').assert_successful()
	c.travel(30 * time.minute)
	c.command('queue:work --stop-when-empty').assert_successful()
	c.assert_database_count('failed_jobs', 0)

	c.travel(31 * time.minute)
	c.command('queue:work --stop-when-empty').assert_successful().assert_error_output_contains('has run past its retry_for')

	assert noted(key).len == 2, 'the job polled ${noted(key).len} times, want 2 within its hour'
	c.assert_database_count('failed_jobs', 1)
}

fn test_a_rate_limited_job_waits_for_the_limit_until_its_retry_for_ends() {
	c := new(queue_options({
		'QUEUE_CONNECTION': 'database'
		'CACHE_STORE':      'memory'
	}), refresh_database: true)
	key := queue_key('limited')
	q := queue.from(c.context())
	queue.bulk(c.context(), [LimitedJob{
		key: key
	}, LimitedJob{
		key: key
	}])!

	c.command('queue:work --stop-when-empty').assert_successful().assert_error_output_contains('LimitedJob released').assert_error_output_missing('Too Many Attempts')

	assert noted(key).len == 1, 'the jobs ran ${noted(key).len} times, want once within the limit'
	c.assert_database_count('failed_jobs', 0)
	sizes, ok := q.sizes(c.context(), 'database', 'default')!
	assert ok && sizes.pending == 0 && sizes.delayed == 1 && sizes.reserved == 0, 'sizes ${sizes}, want the limited job waiting for the limit'

	brief := key + '-brief'
	queue.bulk(c.context(), [LimitedJob{
		key:   brief
		brief: true
	}, LimitedJob{
		key:   brief
		brief: true
	}])!
	c.command('queue:work --stop-when-empty').assert_successful().assert_error_output_contains('LimitedJob failed')
	c.assert_database_has('failed_jobs', {
		'error': db.Value("queue: laraveltest.LimitedJob has run out of its retry_for, so it won't be retried: Too Many Attempts.")
	})
	assert noted(brief).len == 1

	quiet := key + '-quiet'
	queue.bulk(c.context(), [LimitedJob{
		key:   quiet
		brief: true
	}, LimitedJob{
		key:   quiet
		brief: true
	}])!
	c.command('queue:work --stop-when-empty --quiet').assert_successful().assert_output_missing('LimitedJob')
	assert noted(quiet).len == 1
}

fn test_an_attempt_over_its_rate_limit_is_released_as_the_worker_releases_it() {
	c := sync_client()
	ctx := c.context()
	job := LimitedJob{
		key: queue_key('attempt-limited')
	}

	queuetest.attempt(ctx, job, 1).assert_succeeded()
	limited := queuetest.attempt(ctx, job, 1).assert_released()
	assert limited.delay > 0 && limited.delay <= time.minute, 'released for ${limited.delay}, want the limit\'s wait of up to a minute'

	brief := LimitedJob{
		key:   queue_key('attempt-brief')
		brief: true
	}
	queuetest.attempt(ctx, brief, 1).assert_succeeded()
	assert !queuetest.attempt(ctx, brief, 1).assert_failed().retryable, 'the attempt past its retry_for is retryable, but the worker fails it for good'
}

fn test_a_job_retries_then_fails_for_good_and_queue_retry_runs_it_again() {
	c := queue_client()
	key := queue_key('retried')
	id := queue.dispatch(c.context(), RetriedJob{
		key:  key
		fail: 3
	})!

	c.command('queue:work --stop-when-empty').assert_successful().assert_error_output_contains('RetriedJob retrying').assert_error_output_contains('RetriedJob failed').assert_error_output_contains('the service timed out')

	assert noted(key) == ['ran', 'ran', 'ran', 'failed']
	c.assert_database_count('jobs', 0)
	c.assert_database_has('failed_jobs', {
		'job_id':     db.Value(id)
		'connection': db.Value('database')
		'queue':      db.Value('default')
		'error':      db.Value('the service timed out')
	})

	c.command('queue:failed').assert_successful().assert_output_contains(id)
	c.command('queue:retry all').assert_successful().assert_error_output_contains('Failed job `${id}` retried.')
	c.assert_database_count('failed_jobs', 0)

	c.command('queue:work --stop-when-empty').assert_successful()
	got := noted(key)
	assert got.len == 5 && got[4] == 'ran', 'noted ${got}, want the retry to run the job with all its tries'
	c.assert_database_count('jobs', 0)
	c.command('queue:retry ${id}').assert_failed().assert_error_output_contains('no failed job has the ID `${id}`')
}

fn test_each_job_runs_with_its_own_options() {
	c := queue_client()
	key := queue_key('own')
	once, thrice := key + '/once', key + '/thrice'
	queue.bulk(c.context(), [TriedJob{
		key:   once
		tries: 1
	}, TriedJob{
		key:   thrice
		tries: 3
	}])!

	c.command('queue:work --stop-when-empty').assert_successful()
	assert noted(once).len == 1
	assert noted(thrice).len == 3
}

fn test_a_job_carries_options_with_lengths_of_time_in_its_fields() {
	c := queue_client()
	key := queue_key('durations')
	q := queue.from(c.context())
	q.dispatch(c.context(), OptionsJob{
		key:     key
		tries:   2
		backoff: 3600
	})!

	c.command('queue:work --stop-when-empty').assert_successful()

	assert noted(key).len == 1, 'the job ran ${noted(key).len} times, want once before its backoff'
	sizes, ok := q.sizes(c.context(), 'database', 'default')!
	assert ok && sizes.delayed == 1 && sizes.pending == 0 && sizes.reserved == 0
}

fn test_queue_flush_counts_hours_on_the_applications_clock() {
	c := queue_client()
	queue.dispatch(c.context(), RetriedJob{
		key:  queue_key('flushed')
		fail: 3
	})!
	c.command('queue:work --stop-when-empty').assert_successful()

	c.travel(23 * time.hour)
	c.command('queue:flush --hours=24').assert_successful()
	c.assert_database_count('failed_jobs', 1)

	c.travel(2 * time.hour)
	c.command('queue:flush --hours=24').assert_successful()
	c.assert_database_count('failed_jobs', 0)
}

fn test_a_failed_job_waits_out_its_backoff() {
	c := queue_client()
	key := queue_key('backoff')
	q := queue.from(c.context())
	q.dispatch(c.context(), WaitingJob{
		key: key
	})!

	c.command('queue:work --stop-when-empty').assert_successful().assert_error_output_contains('WaitingJob retrying')

	assert noted(key).len == 1
	sizes, ok := q.sizes(c.context(), 'database', 'default')!
	assert ok && sizes.delayed == 1 && sizes.total() == 1
}

fn test_each_job_runs_once_when_workers_race() {
	c := queue_client()
	key := queue_key('race')
	mut jobs := []NoteJob{}
	for i in 0 .. 30 {
		jobs << NoteJob{
			key:  key
			note: i.str()
		}
	}
	queue.bulk(c.context(), jobs)!

	mut workers := []thread{}
	for _ in 0 .. 3 {
		workers << spawn fn [c] () {
			c.command('queue:work --stop-when-empty --concurrency=3').assert_successful()
		}()
	}
	workers.wait()

	mut got := noted(key)
	got.sort()
	mut want := []string{}
	for i in 0 .. 30 {
		want << i.str()
	}
	want.sort()
	assert got == want, 'the workers ran ${got}, want each job once'
}

fn test_a_paused_queue_keeps_its_jobs_until_it_continues() {
	c := queue_client()
	key := queue_key('paused')
	queue.dispatch(c.context(), NoteJob{
		key:  key
		note: 'ran'
	})!

	c.command('queue:pause database:default').assert_successful().assert_error_output_contains('Queue `database:default` paused.')
	c.command('queue:work --stop-when-empty').assert_successful()
	assert noted(key).len == 0, "a paused queue's job ran"

	c.command('queue:continue default').assert_successful().assert_error_output_contains('Queue `database:default` resumed.')
	c.command('queue:work --stop-when-empty').assert_successful()
	assert noted(key) == ['ran']
}

fn test_queue_commands_report_what_they_could_not_do() {
	c := queue_client()
	c.command('queue:pause').assert_failed().assert_error_output_contains('missing required argument `<QUEUE>`')
	c.command('queue:pause default --all').assert_failed().assert_error_output_contains('give a queue or `--all`, not both')
	c.command('queue:work --concurrency=0').assert_failed().assert_error_output_contains('invalid value `0` for `--concurrency`\nexpected a number from 1 to 65535')

	discarding := new(laravel.Options{
		...queue_options({
			'QUEUE_CONNECTION': 'database'
		})
		configure: fn (mut cfg config.Config, mut _ config.Env) {
			cfg.queue.failed.discard = true
		}
	}, refresh_database: true)
	for command in ['queue:retry 7', 'queue:forget 7'] {
		discarding.command(command).assert_exit_code(1).assert_error_output_contains("failed jobs aren't kept; ")
	}
	for command in ['queue:failed', 'queue:flush'] {
		discarding.command(command).assert_successful().assert_error_output_contains("Failed jobs aren't kept. ")
	}
}

fn test_a_restart_signal_stops_the_worker() {
	c := new(queue_options({
		'QUEUE_CONNECTION': 'database'
		'CACHE_STORE':      'memory'
	}), refresh_database: true)
	worker := spawn fn [c] () CommandResult {
		return c.command('queue:work --sleep=0')
	}()
	time.sleep(100 * time.millisecond)
	c.command('queue:restart').assert_successful().assert_error_output_contains('Restart signal sent.')
	result := worker.wait()
	result.assert_successful().assert_error_output_contains('Restart signal received.')
}

fn test_job_middleware_wraps_handle_in_order() {
	c := sync_client()
	key := queue_key('middleware')
	queue.dispatch(c.context(), GuardedJob{
		key: key
	})!
	assert noted(key) == ['middleware for Queued', 'before outer', 'before inner', 'handle',
		'after inner', 'after outer']

	skipped := key + '-skipped'
	queue.dispatch(c.context(), GuardedJob{
		key:  skipped
		skip: true
	})!
	assert noted(skipped) == ['middleware for Queued', 'before outer', 'after outer']
}

fn test_attempt_reports_how_a_job_ended() {
	ctx := sync_client().context()
	queuetest.attempt(ctx, UploadJob{
		uploaded: true
	}, 1).assert_succeeded()
	queuetest.attempt(ctx, UploadJob{}, 1).assert_released_after(30 * time.second)
	queuetest.attempt(ctx, UploadJob{
		gone: true
	}, 1).assert_deleted()
	queuetest.attempt(ctx, SlowJob{}, 1).assert_failed_with('queue: the job ran longer than its 20ms timeout')
	key := queue_key('number')
	queuetest.attempt(ctx, NumberJob{
		key: key
	}, 3).assert_succeeded()
	assert noted(key) == ['run 3 of laraveltest.NumberJob on sync:default']
	queuetest.attempt(ctx, PanickingJob{
		key: key
	}, 1).assert_failed_with('queue: the job panicked: the disk is full')
}

fn test_the_fake_records_jobs_without_running_them() {
	c := sync_client()
	fake := queuetest.new(c.context())
	key := queue_key('faked')

	queue.on_queue('notes').dispatch(c.context(), NoteJob{
		key:  key
		note: 'recorded'
	})!
	assert noted(key).len == 0, 'the fake ran the job'
	fake.assert_pushed[NoteJob]()
	fake.assert_pushed_times[NoteJob](1)
	fake.assert_not_pushed[RetriedJob]()
	fake.assert_pushed_matching(fn (job queuetest.Job[NoteJob]) bool {
		return job.job.note == 'recorded' && job.queue == 'notes' && job.connection == 'sync'
	})

	only := sync_client()
	selective := queuetest.new(only.context(), only: [queuetest.name_of[RetriedJob]()])
	queue.dispatch(only.context(), NoteJob{
		key:  key
		note: 'ran'
	})!
	assert noted(key) == ['ran'], 'a job the fake leaves alone runs'
	selective.assert_nothing_pushed()
}

fn test_a_panicking_job_fails_for_good_on_the_worker() {
	c := queue_client()
	key := queue_key('panic')
	queue.dispatch(c.context(), PanickingJob{
		key: key
	})!
	c.command('queue:work --stop-when-empty').assert_successful().assert_error_output_contains('PanickingJob failed').assert_error_output_contains('queue: the job panicked: the disk is full')
	c.assert_database_count('failed_jobs', 1)
	assert noted(key) == ['ran']
}

fn test_an_unknown_job_on_the_queue_fails_for_good() {
	c := queue_client()
	db.table('jobs').insert(c.context(), {
		'queue':        db.Value('default')
		'payload':      db.Value('{"version":1,"id":"01","job":"app.Renamed","data":{},"dispatched_at":0}')
		'attempts':     db.Value(0)
		'available_at': db.Value(time.unix(0))
		'created_at':   db.Value(time.unix(0))
	})!
	db.table('jobs').insert(c.context(), {
		'queue':        db.Value('default')
		'payload':      db.Value('not json')
		'attempts':     db.Value(0)
		'available_at': db.Value(time.unix(0))
		'created_at':   db.Value(time.unix(0))
	})!
	c.command('queue:work --stop-when-empty').assert_successful().assert_error_output_contains('no job type is named app.Renamed').assert_error_output_contains("a queued job couldn't be read")
	c.assert_database_count('jobs', 0)
	c.assert_database_count('failed_jobs', 2)
}

// QueueLogs collects what a logger writes.
@[heap]
struct QueueLogs {
mut:
	mu   sync.Mutex
	text string
}

fn (mut l QueueLogs) write(buf []u8) !int {
	l.mu.lock()
	l.text += buf.bytestr()
	l.mu.unlock()
	return buf.len
}

fn (mut l QueueLogs) all() string {
	l.mu.lock()
	defer {
		l.mu.unlock()
	}
	return l.text
}

// Queued email, as the Go port's queued_mail_test.go checks it.

struct ShippedNotice {
	order int
}

fn (m ShippedNotice) build() mail.Message {
	return mail.Message{
		subject: 'Order shipped'
		text:    'Your order has shipped'
	}
}

// QueueOutbox keeps what it's given, or fails with err.
@[heap]
struct QueueOutbox {
	err ?IError
mut:
	mu     &sync.Mutex = sync.new_mutex()
	emails []&mail.Email
}

fn (mut o QueueOutbox) send(_ context.Context, email &mail.Email) ! {
	if err := o.err {
		return err
	}
	o.mu.lock()
	o.emails << email
	o.mu.unlock()
}

fn (mut o QueueOutbox) sent() []&mail.Email {
	o.mu.lock()
	defer {
		o.mu.unlock()
	}
	return o.emails.clone()
}

fn queued_mail_client(transports map[string]mail.Transport, env map[string]string, logger &log.Logger) &Client {
	mut all := {
		'QUEUE_CONNECTION': 'database'
		'APP_KEY':          'base64:AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE='
	}
	for k, v in env {
		all[k] = v
	}
	return new(laravel.Options{
		...queue_options(all)
		mailers: transports
		logger:  logger
	}, refresh_database: true)
}

fn test_a_queued_email_is_encrypted_and_the_worker_sends_it() {
	mut sent := &QueueOutbox{}
	mut written := &QueueLogs{}
	c := queued_mail_client({
		'log': mail.Transport(sent)
	}, {}, log.new(log.new_text_handler(written, level: log.level_debug)))

	mail.to(mail.addr('taylor@laravel.com')).queue(c.context(), ShippedNotice{
		order: 42
	})!
	assert sent.sent().len == 0, 'queue sent the email at once'
	payloads := db.table('jobs').pluck[string](c.context(), 'payload')!
	assert payloads.len == 1
	for plain in ['Order shipped', 'taylor@laravel.com'] {
		assert !payloads[0].contains(plain), "the job's payload holds ${plain} in plain text: ${payloads[0]}"
	}
	assert payloads[0].contains('"mailable":"ShippedNotice"'), "the job's payload doesn't name the mailable: ${payloads[0]}"

	c.command('queue:work --stop-when-empty').assert_successful()
	emails := sent.sent()
	assert emails.len == 1 && emails[0].subject == 'Order shipped' && emails[0].has_to('taylor@laravel.com')
	c.assert_database_count('jobs', 0)
	assert written.all().contains('msg="mail sent" mailer=log id=${emails[0].id} mailable=ShippedNotice'), "the worker's log doesn't name the mailable:\n${written.all()}"
}

fn test_a_queued_email_fails_for_good_only_when_the_provider_rejects_it_for_good() {
	for status in [422, 429, 503] {
		mut rejecting := &QueueOutbox{
			err: mail.RejectedError{
				status:  status
				message: 'refused'
			}
		}
		c := queued_mail_client({
			'log': mail.Transport(rejecting)
		}, {}, log.discard())
		mail.to(mail.addr('taylor@laravel.com')).queue(c.context(), ShippedNotice{})!
		c.command('queue:work --stop-when-empty').assert_successful()
		permanent := status == 422
		c.assert_database_count('failed_jobs', if permanent { 1 } else { 0 })
		c.assert_database_count('jobs', if permanent { 0 } else { 1 })
	}
}

fn test_a_queued_email_through_the_failover_mailer_retries_while_a_mailer_may_still_send_it() {
	for second in [503, 422] {
		c := new(laravel.Options{
			...queue_options({
				'QUEUE_CONNECTION': 'database'
				'MAIL_MAILER':      'failover'
				'APP_KEY':          'base64:AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE='
			})
			configure: fn (mut cfg config.Config, mut _ config.Env) {
				cfg.mail.failover = ['resend', 'ses']
			}
			mailers:   {
				'resend': mail.Transport(&QueueOutbox{
					err: mail.RejectedError{
						status:  403
						message: 'resend: the API key is suspended'
					}
				})
				'ses':    mail.Transport(&QueueOutbox{
					err: mail.RejectedError{
						status:  second
						message: 'ses: SES refused the email'
					}
				})
			}
			logger:  log.discard()
		}, refresh_database: true)
		mail.to(mail.addr('taylor@laravel.com')).queue(c.context(), ShippedNotice{})!
		c.command('queue:work --stop-when-empty').assert_successful()
		c.assert_database_count('failed_jobs', if second == 422 { 1 } else { 0 })
		c.assert_database_count('jobs', if second == 422 { 0 } else { 1 })
	}
}

fn test_the_mail_fake_records_queued_email_with_where_it_went() {
	c := new(queue_options({
		'MAIL_QUEUE': 'mail'
	}), Setup{})
	fake := mailtest.new(c.context())
	ctx := c.context()
	mailer := mail.to(mail.addr('taylor@laravel.com'))

	mailer.delay(10 * time.minute).queue(ctx, ShippedNotice{
		order: 42
	})!
	mailer.on_connection('sync').on_queue('priority').queue(ctx, ShippedNotice{
		order: 7
	})!

	fake.assert_queued_matching(fn (m ShippedNotice, email mail.QueuedEmail) bool {
		return m.order == 42 && email.queue == 'mail' && email.connection == ''
			&& email.delay == 10 * time.minute && email.email.has_to('taylor@laravel.com')
	})
	fake.assert_queued_matching(fn (m ShippedNotice, email mail.QueuedEmail) bool {
		return m.order == 7 && email.queue == 'priority' && email.connection == 'sync'
			&& email.delay == 0
	})
	fake.assert_queued_times[ShippedNotice](2)
	fake.assert_sent_times[ShippedNotice](0)
}

fn test_the_mail_fake_records_queued_email_through_the_failover_mailer() {
	c := new(laravel.Options{
		...queue_options({
			'MAIL_MAILER': 'failover'
		})
		configure: fn (mut cfg config.Config, mut _ config.Env) {
			cfg.mail.failover = ['resend', 'log']
		}
	}, Setup{})
	fake := mailtest.new(c.context())
	mail.to(mail.addr('taylor@laravel.com')).queue(c.context(), ShippedNotice{
		order: 42
	})!
	fake.assert_queued_matching(fn (m ShippedNotice, email mail.QueuedEmail) bool {
		return m.order == 42 && email.mailer == 'failover'
	})
}

struct WelcomeJob {
	email string
}

fn (j WelcomeJob) handle(ctx context.Context) ! {
	mail.to(mail.addr(j.email)).send(ctx, ShippedNotice{
		order: 7
	})!
}

fn test_mail_is_sent_from_a_job_and_a_tests_context() {
	c := new(laravel.Options{
		...queue_options({})
		jobs: [queue.job[WelcomeJob]()]
	}, Setup{})
	fake := mailtest.new(c.context())

	queuetest.attempt(c.context(), WelcomeJob{
		email: 'taylor@laravel.com'
	}, 1).assert_succeeded()
	mail.to(mail.addr('abigail@laravel.com')).queue(c.context(), ShippedNotice{
		order: 8
	})!

	fake.assert_sent_matching(fn (m ShippedNotice, email &mail.Email) bool {
		return m.order == 7 && email.has_to('taylor@laravel.com')
	})
	fake.assert_queued_matching(fn (m ShippedNotice, email mail.QueuedEmail) bool {
		return m.order == 8 && email.email.has_to('abigail@laravel.com')
	})
}

fn test_a_queued_email_keeps_its_attachments_and_transport_options() {
	mut sent := &QueueOutbox{}
	c := queued_mail_client({
		'log': mail.Transport(sent)
	}, {}, log.discard())
	mail.to(mail.addr('taylor@laravel.com')).queue(c.context(), mail.Message{
		subject:     'Your contract'
		text:        'Attached.'
		attachments: [mail.attach_data('%PDF-1.7 signed'.bytes(), 'Contract.pdf')]
		headers:     {
			'X-Campaign': 'fall'
		}
		tags:        {
			'category': 'contracts'
		}
		options:     [mail.TransportOption(resend.Topic{
			id: 'legal'
		})]
	})!
	c.command('queue:work --stop-when-empty').assert_successful()
	emails := sent.sent()
	assert emails.len == 1, 'the worker sent ${emails.len} emails, want the contract'
	attachment := emails[0].attachments[0]
	data := attachment.read(c.context())!
	assert data.bytestr() == '%PDF-1.7 signed' && attachment.name() == 'Contract.pdf'
		&& attachment.content_type() == 'application/pdf'
	assert emails[0].headers == {
		'X-Campaign': 'fall'
	} && emails[0].tags == {
		'category': 'contracts'
	}
	topic, found := emails[0].option[resend.Topic]()!
	assert found && topic.id == 'legal'
}

// TenantJob notes the context values it runs with, and fails when fail is
// set, as the Go port's tenantJob.
struct TenantJob {
	key  string
	fail bool
}

fn (j TenantJob) handle(ctx context.Context) ! {
	tenant := (log.value_of(ctx, 'tenant') or { log.Value('') }).text()
	impersonator := log.hidden[i64](ctx, 'impersonator') or { 0 }
	note(j.key, 'tenant=${tenant} impersonator=${impersonator}')
	if j.fail {
		return error("the invoice couldn't be sent")
	}
}

// The Go port's context_values_test.go
// TestContextValuesCrossIntoQueuedJobsAndTheirLogLines, with two jobs in
// place of its chain.
fn test_context_values_cross_into_queued_jobs_and_their_log_lines() {
	mut logs := &QueueLogs{}
	c := new(laravel.Options{
		...queue_options({
			'QUEUE_CONNECTION': 'database'
		})
		logger: log.new(log.new_context_handler(log.new_text_handler(logs, level: log.level_info)))
	}, refresh_database: true)
	key := queue_key('tenant')
	mut ctx := log.with(c.context(), log.attr('tenant', 'acme'))
	ctx = log.with_hidden(ctx, 'impersonator', i64(7))
	queue.dispatch(ctx, TenantJob{ key: key })!
	queue.dispatch(ctx, TenantJob{ key: key, fail: true })!

	c.command('queue:work --stop-when-empty').assert_successful()

	assert noted(key) == ['tenant=acme impersonator=7', 'tenant=acme impersonator=7']
	mut failure := ''
	for line in logs.all().split_into_lines() {
		if line.contains("the invoice couldn't be sent") {
			failure = line
		}
	}
	for want in ['job=laraveltest.TenantJob job_id=', 'tenant=acme'] {
		assert failure.contains(want), 'the failure was logged as ${failure}, want it to contain ${want}\n${logs.all()}'
	}
	assert !logs.all().contains('impersonator') && !logs.all().contains('command=queue:work'), logs.all()
}

// A job on the sync connection runs in its dispatcher's context, which it
// doesn't need to carry, as in the Go port; a queued one fails to dispatch.
fn test_a_hidden_value_that_isnt_json_stops_the_dispatch() {
	ctx := log.with_hidden(queue_client().context(), 'ratio', math.nan())
	queue.dispatch(ctx, TenantJob{ key: queue_key('nan') }) or {
		assert err.msg().starts_with("queue: the job laraveltest.TenantJob can't carry its context: the hidden context value `ratio` can't be encoded as JSON")
		return
	}
	assert false, 'the job was dispatched'
}

// QueueSpans is a tracer that carries its trace in a traceparent, as an
// OpenTelemetry tracer does, and records each span with its parent.
@[heap]
struct QueueSpans {
mut:
	mu    &sync.Mutex = sync.new_mutex()
	spans []&QueueSpan
}

@[heap]
struct QueueSpan {
	id     string
	parent string
	name   string
	kind   tracing.Kind
mut:
	attrs  map[string]string
	failed string
}

fn (mut s QueueSpan) set(attr tracing.Attr) {
	s.attrs[attr.key] = attr.value
}

fn (mut s QueueSpan) end(failed ?IError) {
	if e := failed {
		s.failed = e.msg()
	}
}

const queue_span_key = 'laraveltest.queue.span'

fn (mut t QueueSpans) start(ctx context.Context, name string, kind tracing.Kind, _ time.Time, attrs []tracing.Attr) (context.Context, tracing.Span) {
	parent := ctx.value(queue_span_key) or { context.Any('') }
	t.mu.lock()
	mut span := &QueueSpan{
		id:     'span-${t.spans.len + 1}'
		parent: if parent is string { parent } else { '' }
		name:   name
		kind:   kind
	}
	for attr in attrs {
		span.attrs[attr.key] = attr.value
	}
	t.spans << span
	t.mu.unlock()
	return context.with_value(ctx, queue_span_key, context.Any(span.id)), span
}

fn (t &QueueSpans) inject(ctx context.Context) map[string]string {
	id := ctx.value(queue_span_key) or { return map[string]string{} }
	if id is string {
		return {
			'traceparent': '00-trace-${id}-01'
		}
	}
	return map[string]string{}
}

fn (t &QueueSpans) extract(ctx context.Context, carrier map[string]string) context.Context {
	if _ := ctx.value(queue_span_key) {
		return ctx
	}
	parts := carrier['traceparent'] or { return ctx }.split('-')
	if parts.len != 5 {
		return ctx
	}
	return context.with_value(ctx, queue_span_key, context.Any('${parts[2]}-${parts[3]}'))
}

fn (mut t QueueSpans) named(name string) []&QueueSpan {
	t.mu.lock()
	defer {
		t.mu.unlock()
	}
	return t.spans.filter(it.name == name)
}

// The Go port's tracing_test.go TestAJobContinuesTheTraceThatDispatchedIt:
// each job's span is a child of the span that dispatched it.
fn test_a_job_continues_the_trace_that_dispatched_it() {
	mut spans := &QueueSpans{}
	c := new(queue_options({
		'QUEUE_CONNECTION': 'database'
	}), refresh_database: true)
	traced := tracing.with_tracer(c.context(), tracing.Tracer(spans))
	mut tracer := tracing.tracer_of(traced) or { panic('no tracer') }
	rctx, mut request := tracer.start(traced, 'POST /reports', .server, time.now(), [])
	key := queue_key('traced')
	queue.dispatch(rctx, TenantJob{ key: key })!
	queue.dispatch(rctx, TenantJob{ key: key, fail: true })!
	request.end(none)

	wctx := tracing.with_tracer(c.context(), tracing.Tracer(spans))
	mut worker := queue.from(wctx).worker('database')!
	for {
		mut job, found := worker.reserve(wctx, ['default'])!
		if !found {
			break
		}
		worker.process(wctx, mut job)!
	}

	jobs := spans.named('laraveltest.TenantJob')
	assert jobs.len == 2
	for job in jobs {
		assert job.parent == 'span-1', 'the job span ${job.id} has the parent ${job.parent}, want the request'
		assert job.kind == .consumer
		assert job.attrs['messaging.system'] == 'database'
		assert job.attrs['messaging.destination.name'] == 'default'
	}
	assert jobs[0].failed == ''
	assert jobs[1].failed == "the invoice couldn't be sent"
}

// QueuedOrder is the event of the queued listener tests.
struct QueuedOrder {
	order_id int
	name     string
}

// ReceiptJob is the job of a queued listener of QueuedOrder, as the Go
// port's receiptJob: names that start with Skip aren't queued, and those
// that start with Fail fail.
struct ReceiptJob {
	key      string
	order_id int
	name     string
}

fn (j ReceiptJob) should_queue() bool {
	return !j.name.starts_with('Skip')
}

fn (j ReceiptJob) job_options() queue.Options {
	return queue.Options{
		queue: 'emails'
	}
}

fn (j ReceiptJob) handle(ctx context.Context) ! {
	note(j.key, 'receipt ${j.order_id} for ${j.name}')
	if j.name.starts_with('Fail') {
		return error('the mail server is down')
	}
}

fn (j ReceiptJob) failed(ctx context.Context, err IError) ! {
	note(j.key, 'failed: ${err.msg()}')
}

fn queue_receipt(key string) laravel.QueuedListener {
	return laravel.listen_queued(fn [key] (e QueuedOrder) ReceiptJob {
		return ReceiptJob{
			key:      key
			order_id: e.order_id
			name:     e.name
		}
	})
}

// The Go port's queued_events_test.go TestAQueuedListenerRunsItsJobOnTheQueue.
fn test_a_queued_listener_runs_its_job_on_the_queue() {
	key := queue_key('receipts')
	c := new(queued_listener_options({}, queue_receipt(key)), Setup{})
	for name in ['Taylor', 'Skipped', 'Failing'] {
		event.dispatch(c.context(), QueuedOrder{42, name}) or {
			assert name == 'Failing', 'dispatching ${name} failed: ${err.msg()}'
			continue
		}
		assert name != 'Failing', "on the sync connection, the failed job's dispatch succeeded, want its error"
	}
	assert noted(key) == ['receipt 42 for Taylor', 'receipt 42 for Failing',
		'failed: the mail server is down']
}

// TestAQueuedListenerPushesToItsConnectionWithItsDelay: tests send every
// job to the default connection, so the listener's own connection shows
// outside the testing environment.
fn test_a_queued_listener_pushes_to_its_connection_with_its_delay() {
	c := new(queued_listener_options({
		'APP_ENV': 'local'
	}, queue_receipt(queue_key('delayed')).connection('discard').delay(10 * time.minute)),
		Setup{})
	fake := queuetest.new(c.context())

	event.dispatch(c.context(), QueuedOrder{7, 'Abigail'})!

	fake.assert_pushed_matching(fn (job queuetest.Job[ReceiptJob]) bool {
		return job.job.order_id == 7 && job.connection == 'discard' && job.queue == 'emails'
			&& job.delay == 10 * time.minute
	})
	fake.assert_pushed_times[ReceiptJob](1)
}

fn test_a_queued_listeners_missing_connection_stops_the_application() {
	problem := queue_startup_problem(queued_listener_options({}, queue_receipt('x').connection('reports')))
	want := 'laravel: the queued listener laraveltest.ReceiptJob can\'t push to the queue connection "reports": queue: there is no queue connection named "reports"'
	assert problem.contains(want), problem
}

// TestJobsDispatchedThroughATransactionWaitForItsCommit, without its chain
// and batch, which come with them.
fn test_jobs_dispatched_through_a_transaction_wait_for_its_commit() {
	c := new(queued_listener_options({}, queue_receipt(queue_key('committed'))),
		refresh_database: true)
	recorder := queuetest.new(c.context())
	for name in ['Taylor', 'Rolled back'] {
		before := recorder.pushed[NoteJob]().len + recorder.pushed[ReceiptJob]().len
		db.transaction(c.context(), fn [recorder, name, before] (ctx context.Context) ! {
			event.dispatch(ctx, QueuedOrder{1, name})!
			queue.dispatch(ctx, NoteJob{ note: name })!
			queue.bulk(ctx, [NoteJob{
				note: name + ' in bulk'
			}])!
			if recorder.pushed[NoteJob]().len + recorder.pushed[ReceiptJob]().len > before {
				return error('a job was pushed before the commit')
			}
			if name == 'Rolled back' {
				return error('payment declined')
			}
		}) or { assert err.msg() == 'payment declined' && name == 'Rolled back', err.msg() }
	}

	mut pushed_notes := recorder.pushed[NoteJob]().map(it.job.note)
	pushed_notes << recorder.pushed[ReceiptJob]().map('receipt for ${it.job.name}')
	assert pushed_notes == ['Taylor', 'Taylor in bulk', 'receipt for Taylor']
}

fn test_the_workers_queue_events_reach_the_applications_listeners() {
	key := queue_key('heard')
	c := new(laravel.Options{
		...queue_options({
			'QUEUE_CONNECTION': 'database'
		})
		listeners: [
			laravel.Listener(queue_receipt(key)),
			event.listen(fn [key] (_ context.Context, e queue.JobProcessed) ! {
				note(key, 'processed ${e.job.name} on ${e.job.queue}: ${e.outcome}')
			}),
			event.listen(fn [key] (_ context.Context, e queue.JobFailed) ! {
				note(key, 'job failed: ${e.err.msg()}')
			}),
		]
	}, refresh_database: true)

	for name in ['Taylor', 'Failing'] {
		event.dispatch(c.context(), QueuedOrder{3, name})!
	}
	assert noted(key).len == 0, 'the jobs ran at dispatch: ${noted(key)}'
	c.command('queue:work --queue=emails --stop-when-empty').assert_successful()

	name := 'laraveltest.ReceiptJob'
	assert noted(key) == ['receipt 3 for Taylor', 'processed ${name} on emails: succeeded',
		'receipt 3 for Failing', 'failed: the mail server is down',
		'job failed: the mail server is down', 'processed ${name} on emails: failed']
}

fn test_dispatch_sync_in_a_transaction_runs_the_job_at_once() {
	key := queue_key('at-once')
	c := new(queue_options({}), refresh_database: true)
	db.transaction(c.context(), fn [key] (ctx context.Context) ! {
		queue.dispatch_sync(ctx, NoteJob{ key: key, note: 'now', fail: 1 }) or {
			assert err.msg() == 'now failed', "dispatch_sync returned ${err.msg()}, want the job's own error"
		}
		assert noted(key) == ['now', 'failed: now failed']
	})!
}
