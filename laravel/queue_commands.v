module laravel

import context
import os
import sync
import sync.stdatomic
import time
import laravel.cache
import laravel.console
import laravel.date
import laravel.crypt
import laravel.queue
import laravel.queue.sqsqueue
import laravel.str
import laravel.terminal

const restart_key = 'laravel:queue-restart'
const all_paused_key = 'laravel:queues-paused'
const signals_kept_on = 10 * 365 * 24 * time.hour
const max_error_wait = time.minute

fn paused_key(connection string, name string) string {
	return 'laravel:queue-paused:' + connection + ':' + name
}

fn queue_builtins() []Builtin {
	return [
		Builtin{'queue:work', 'Process jobs on the queue (CONNECTION; --queue=high,default, --concurrency, --sleep, --max-jobs, --max-time, --stop-when-empty)'},
		Builtin{'queue:clear', 'Delete all jobs on a queue (CONNECTION; --queue)'},
		Builtin{'queue:restart', 'Restart the queue workers'},
		Builtin{'queue:pause', 'Pause a queue (QUEUE as connection:queue; --all)'},
		Builtin{'queue:continue', 'Continue a paused queue (QUEUE as connection:queue; --all)'},
		Builtin{'queue:failed', 'List failed queue jobs'},
		Builtin{'queue:retry', 'Retry failed queue jobs (IDs, all, or a Laravel Cloud URL)'},
		Builtin{'queue:forget', 'Delete a failed queue job (ID)'},
		Builtin{'queue:flush', 'Delete failed queue jobs (--hours)'},
		Builtin{'queue:retry-batch', 'Retry the failed jobs of batches (IDs)'},
		Builtin{'queue:prune-batches', 'Delete old batches (--hours=24, --unfinished, --cancelled)'},
	]
}

fn (mut a Application) queue_command(name string, ctx context.Context, mut c console.Console) int {
	match name {
		'queue:work' { a.work_queue(ctx, mut c) or { return fail_command(mut c, err) } }
		'queue:clear' { clear_queue(ctx, mut c) or { return fail_command(mut c, err) } }
		'queue:restart' { a.restart_queue(ctx, mut c) or { return fail_command(mut c, err) } }
		'queue:pause' { a.pause_queue(ctx, mut c, false) or { return fail_command(mut c, err) } }
		'queue:continue' { a.pause_queue(ctx, mut c, true) or { return fail_command(mut c, err) } }
		'queue:failed' { list_failed(ctx, mut c) or { return fail_command(mut c, err) } }
		'queue:retry' { return a.retry_failed(ctx, mut c) or { fail_command(mut c, err) } }
		'queue:forget' { forget_failed(ctx, mut c) or { return fail_command(mut c, err) } }
		'queue:flush' { flush_failed(ctx, mut c) or { return fail_command(mut c, err) } }
		'queue:retry-batch' { return retry_batches(ctx, mut c) or { fail_command(mut c, err) } }
		'queue:prune-batches' { prune_batches(ctx, mut c) or { return fail_command(mut c, err) } }
		else {}
	}
	return 0
}

fn fail_command(mut c console.Console, err IError) int {
	c.error(err.msg())
	return 1
}

// int_option reads an option as a whole number, or fails with a usage
// message.
fn int_option(c &console.Console, name string, fallback int) !int {
	text := c.option(name, fallback.str())
	n := text.int()
	if n.str() != text {
		return error('invalid value `${text}` for `--${name}`\nexpected a number')
	}
	return n
}

// work_queue runs the jobs of a connection's queues until it's stopped: by
// Ctrl+C, queue:restart, --max-jobs, --max-time, or --stop-when-empty.
fn (mut a Application) work_queue(ctx context.Context, mut c console.Console) ! {
	concurrency := int_option(c, 'concurrency', 1)!
	if concurrency < 1 || concurrency > 65535 {
		return error('invalid value `${concurrency}` for `--concurrency`\nexpected a number from 1 to 65535')
	}
	sleep := time.Duration(int_option(c, 'sleep', 3)!) * time.second
	max_jobs := int_option(c, 'max-jobs', 0)!
	max_time := int_option(c, 'max-time', 0)!
	stop_when_empty := c.has_option('stop-when-empty')
	q := queue.from(ctx)
	connection := if c.args.len > 0 { c.args[0] } else { q.default_connection() }
	own, defined := q.queue_of(connection)
	if !defined {
		return error("queue connection `${connection}` isn't defined")
	}
	q.check_connection(connection)!
	mut worker := q.worker(connection)!
	queues := if c.option('queue', '') != '' { c.option('queue', '').split(',') } else { [own] }
	c.info('Processing jobs from ${queues.map('`${connection}:${it}`').join(', ')}. Press Ctrl+C to stop.')

	// The worker's jobs, and its ticks, run with the worker as their host.
	host := Host{
		kind:       .worker
		connection: connection
		queues:     queues.clone()
	}
	wctx := with_host(ctx, host)
	mut ticking := a.start_ticks(host)
	defer {
		a.finish_ticks(mut ticking, host, fn [mut c] (msg string) {
			c.warn(msg)
		})
	}

	mut stop := stdatomic.new_atomic(false)
	stopper := fn [mut stop] (_ os.Signal) {
		stop.store(true)
	}
	if !c.capture {
		os.signal_opt(.int, stopper) or {}
		os.signal_opt(.term, stopper) or {}
	}
	deadline := if max_time > 0 { ?time.Time(time.now().add(time.Duration(max_time) * time.second)) } else { none }
	mut signals := new_worker_signals(wctx, cache.from(wctx), connection, queues)
	mut running := &Running{}
	mut printing := sync.new_mutex()
	mut error_wait := time.Duration(0)
	mut taken := 0
	for {
		if stop.load() || (max_jobs > 0 && taken >= max_jobs) {
			break
		}
		if until := deadline {
			if time.now() >= until {
				break
			}
		}
		for running.count() >= concurrency && !stop.load() {
			time.sleep(10 * time.millisecond)
		}
		restart, unpaused := signals.check(wctx, mut c, mut printing)
		if restart {
			printing.lock()
			c.info('Restart signal received.')
			printing.unlock()
			break
		}
		mut job, found := if unpaused.len > 0 {
			worker.reserve(wctx, unpaused) or {
				if stop_when_empty {
					running.wait()
					return err
				}
				error_wait = clamp_wait(if error_wait == 0 { sleep } else { error_wait * 2 })
				printing.lock()
				c.error("couldn't reserve a job, trying again in ${terminal.elapsed(error_wait)}: ${err.msg()}")
				printing.unlock()
				wait_or_stop(error_wait, stop)
				continue
			}
		} else {
			queue.no_job()
		}
		if !found {
			error_wait = 0
			if stop_when_empty {
				if running.count() == 0 {
					break
				}
				running.wait()
				continue
			}
			wait_or_stop(sleep, stop)
			continue
		}
		error_wait = 0
		taken++
		running.add()
		w := worker
		spawn fn [w, mut job, mut c, mut printing, mut running, wctx] () {
			mut own := w
			process_job(mut own, wctx, mut job, mut c, mut printing)
			running.done()
		}()
	}
	n := running.count()
	if n > 0 {
		printing.lock()
		c.info('Waiting for ${n} running ${str.plural('job', n)} to finish.')
		printing.unlock()
	}
	running.wait()
}

fn clamp_wait(d time.Duration) time.Duration {
	if d < time.second {
		return time.second
	}
	if d > max_error_wait {
		return max_error_wait
	}
	return d
}

fn wait_or_stop(d time.Duration, stop &stdatomic.AtomicVal[bool]) {
	mut waited := time.Duration(0)
	for waited < d && !stop.load() {
		step := if d - waited < 50 * time.millisecond { d - waited } else { 50 * time.millisecond }
		time.sleep(step)
		waited += step
	}
}

// Running counts the jobs a worker is running.
@[heap]
struct Running {
mut:
	mu &sync.Mutex = sync.new_mutex()
	n  int
}

fn (mut r Running) add() {
	r.mu.lock()
	r.n++
	r.mu.unlock()
}

fn (mut r Running) done() {
	r.mu.lock()
	r.n--
	r.mu.unlock()
}

fn (mut r Running) count() int {
	r.mu.lock()
	defer {
		r.mu.unlock()
	}
	return r.n
}

fn (mut r Running) wait() {
	for r.count() > 0 {
		time.sleep(10 * time.millisecond)
	}
}

fn process_job(mut worker queue.Worker, ctx context.Context, mut job queue.Reserved, mut c console.Console, mut printing sync.Mutex) {
	processed := worker.process(ctx, mut job) or {
		printing.lock()
		c.error("a job couldn't be settled: ${err.msg()}")
		printing.unlock()
		return
	}
	printing.lock()
	defer {
		printing.unlock()
	}
	if c.has_option('quiet') {
		return
	}
	mut line := job_label(processed.name)
	if processed.outcome != .succeeded {
		line += ' ' + processed.outcome.str()
	}
	line += '  ' + terminal.Tone.muted.paint(terminal.elapsed(processed.duration), if c.capture {
		terminal.Colors.plain
	} else {
		terminal.detect(2)
	})
	if err := processed.err {
		line += '\n' + err.msg()
	}
	match processed.outcome {
		.succeeded { c.success(line) }
		.retrying { c.warn(line) }
		.failed { c.error(line) }
		else { c.info(line) }
	}
}

fn job_label(name string) string {
	return name.trim_string_left('app/')
}

// WorkerSignals reads the restart and pause signals that queue:restart and
// queue:pause leave in the cache.
struct WorkerSignals {
	cache        &cache.Cache = unsafe { nil }
	connection   string
	queues       []string
	started_with string
mut:
	paused []bool
}

fn new_worker_signals(ctx context.Context, c &cache.Cache, connection string, queues []string) WorkerSignals {
	started, _ := c.get[string](ctx, restart_key) or { '', false }
	return WorkerSignals{
		cache:        c
		connection:   connection
		queues:       queues
		started_with: started
		paused:       []bool{len: queues.len}
	}
}

fn (mut s WorkerSignals) check(ctx context.Context, mut c console.Console, mut printing sync.Mutex) (bool, []string) {
	restart, _ := s.cache.get[string](ctx, restart_key) or { s.started_with, false }
	if restart != s.started_with {
		return true, []string{}
	}
	all := s.cache.has(ctx, all_paused_key) or { false }
	mut unpaused := []string{}
	for i, name in s.queues {
		paused := all || (s.cache.has(ctx, paused_key(s.connection, name)) or { false })
		if paused != s.paused[i] {
			s.paused[i] = paused
			printing.lock()
			c.info(if paused { 'Queue `${name}` paused.' } else { 'Queue `${name}` resumed.' })
			printing.unlock()
		}
		if !paused {
			unpaused << name
		}
	}
	return false, unpaused
}

fn clear_queue(ctx context.Context, mut c console.Console) ! {
	q := queue.from(ctx)
	connection := if c.args.len > 0 { c.args[0] } else { q.default_connection() }
	own, defined := q.queue_of(connection)
	if !defined {
		return error("queue connection `${connection}` isn't defined")
	}
	name := if c.option('queue', '') != '' { c.option('queue', '') } else { own }
	deleted := q.clear(ctx, connection, name)!
	if deleted == 0 {
		c.info('No jobs found on `${connection}:${name}`.')
	} else {
		c.success('${deleted} ${str.plural('job', int(deleted))} cleared from `${connection}:${name}`.')
	}
}

// shared_cache returns the cache that signals workers, or fails when it
// keeps nothing.
fn (a &Application) shared_cache(ctx context.Context, mut c console.Console) !&cache.Cache {
	shared := cache.from(ctx)
	kind := shared.store().type_name()
	if kind.ends_with('DiscardStore') {
		return error("cache store `${a.app.config.cache.store}` keeps nothing, so no worker would see this; set `CACHE_STORE` to a shared store, such as `database`")
	}
	if kind.ends_with('MemoryStore') {
		c.warn('Cache store `${a.app.config.cache.store}` only reaches this process. Set `CACHE_STORE` to a shared store, such as `database`.')
	}
	return shared
}

fn (a &Application) restart_queue(ctx context.Context, mut c console.Console) ! {
	mut shared := a.shared_cache(ctx, mut c)!
	shared.put(ctx, restart_key, time.now().format_rfc3339_nano(), signals_kept_on)!
	c.success('Restart signal sent.')
}

fn (a &Application) pause_queue(ctx context.Context, mut c console.Console, resume bool) ! {
	all := c.has_option('all')
	mut key, mut label := all_paused_key, 'All queues'
	if all && c.args.len > 0 {
		return error('give a queue or `--all`, not both')
	}
	if !all && c.args.len == 0 {
		return error('missing required argument `<QUEUE>`')
	}
	if !all {
		q := queue.from(ctx)
		mut connection, mut name := q.default_connection(), c.args[0]
		if c.args[0].contains(':') {
			connection, name = c.args[0].all_before(':'), c.args[0].all_after(':')
		}
		own, defined := q.queue_of(connection)
		if !defined {
			return error("queue connection `${connection}` isn't defined")
		}
		if name == '' {
			name = own
		}
		key, label = paused_key(connection, name), 'Queue `${connection}:${name}`'
	}
	mut shared := a.shared_cache(ctx, mut c)!
	if !resume {
		shared.put(ctx, key, true, signals_kept_on)!
		c.success(label + ' paused.')
		return
	}
	was_paused := shared.has(ctx, key)!
	shared.forget(ctx, key)!
	if all {
		c.success('All queues resumed.')
		return
	}
	if was_paused {
		c.success(label + ' resumed.')
	} else {
		c.info(label + " isn't paused.")
	}
	if shared.has(ctx, all_paused_key) or { false } {
		c.warn('All queues are still paused. Continue them with `queue:continue --all`.')
	}
}

const failed_not_kept = "Failed jobs aren't kept. The application has no database, or `config.queue.failed.discard` is set."

const error_failed_not_kept = "failed jobs aren't kept; the application has no database, or `config.queue.failed.discard` is set"

fn list_failed(ctx context.Context, mut c console.Console) ! {
	failed := queue.from(ctx).failed() or {
		c.warn(failed_not_kept)
		return
	}
	jobs := failed.all(ctx)!
	if jobs.len == 0 {
		c.info('No failed jobs found.')
		return
	}
	rows := jobs.map([it.id, it.connection + ':' + it.queue, job_label(it.name()),
		it.failed_at.local().format_ss()])
	c.table(['ID', 'Queue', 'Job', 'Failed at'], rows)
}

fn (a &Application) retry_failed(ctx context.Context, mut c console.Console) !int {
	if c.args.len == 0 {
		return error('missing required argument `<ID>`')
	}
	mut failing := false
	mut ids := []string{}
	for id in c.args {
		if !sqsqueue.is_cloud_url(id) {
			ids << id
			continue
		}
		failing = !a.retry_from_cloud(ctx, mut c, id) || failing
	}
	if ids.len == 0 {
		return if failing { 1 } else { 0 }
	}
	failed := queue.from(ctx).failed() or { return error(error_failed_not_kept) }
	mut jobs := []queue.FailedJob{}
	if ids[0] == 'all' {
		jobs = failed.all(ctx)!
		if jobs.len == 0 {
			c.info('No failed jobs found.')
		}
		jobs.reverse_in_place()
	} else {
		for id in ids {
			job, found := failed.find(ctx, id)!
			if !found {
				c.error('no failed job has the ID `${id}`')
				failing = true
				continue
			}
			jobs << job
		}
	}
	if !retry_jobs(ctx, mut c, jobs, none) || failing {
		return 1
	}
	return 0
}

// retry_from_cloud puts the failed jobs Laravel Cloud kept at url back on
// their queues, and reports whether every one went back.
fn (a &Application) retry_from_cloud(ctx context.Context, mut c console.Console, url string) bool {
	managed := a.app.config.queue.connections['cloud'] or {
		c.error('no failed job has the ID `${url}`')
		return false
	}
	if managed.driver != 'cloud' {
		c.error('no failed job has the ID `${url}`')
		return false
	}
	encrypter := crypt.from(ctx) or {
		c.error(err.msg())
		return false
	}
	jobs := sqsqueue.cloud_failed_jobs(ctx, url, encrypter, none) or {
		c.error(err.msg())
		return false
	}
	if jobs.len == 0 {
		c.error('no failed jobs were found at `${url}`')
		return false
	}
	logger := a.logger.in_package('laravel/queue/sqsqueue')
	return retry_jobs(ctx, mut c, jobs, fn [ctx, managed, logger] (job queue.FailedJob) {
		sqsqueue.retried(ctx, managed.cloud, logger, job)
	})
}

// retry_jobs puts each job back on its queue, calls retried with each one
// that went back, and reports whether every one did.
fn retry_jobs(ctx context.Context, mut c console.Console, jobs []queue.FailedJob, retried ?fn (queue.FailedJob)) bool {
	mut ok := true
	for job in jobs {
		queue.retry(ctx, job) or {
			c.error("failed job `${job.id}` couldn't be retried: ${err.msg()}")
			ok = false
			continue
		}
		if f := retried {
			f(job)
		}
		c.success('Failed job `${job.id}` retried.')
	}
	return ok
}

fn forget_failed(ctx context.Context, mut c console.Console) ! {
	if c.args.len == 0 {
		return error('missing required argument `<ID>`')
	}
	failed := queue.from(ctx).failed() or { return error(error_failed_not_kept) }
	if !failed.forget(ctx, c.args[0])! {
		return error('no failed job has the ID `${c.args[0]}`')
	}
	c.success('Failed job `${c.args[0]}` deleted.')
}

fn flush_failed(ctx context.Context, mut c console.Console) ! {
	failed := queue.from(ctx).failed() or {
		c.warn(failed_not_kept)
		return
	}
	hours := int_option(c, 'hours', 0)!
	before := if hours > 0 {
		?time.Time(date.now(ctx).add(-time.Duration(hours) * time.hour))
	} else {
		none
	}
	deleted := failed.flush(ctx, before)!
	if deleted == 0 {
		c.info('No failed jobs found.')
	} else {
		c.success('${deleted} failed ${str.plural('job', int(deleted))} deleted.')
	}
}

// retry_batches queues the failed jobs of batches again.
fn retry_batches(ctx context.Context, mut c console.Console) !int {
	if c.args.len == 0 {
		return error('missing required argument `<ID>`')
	}
	queue.from(ctx).failed() or { return error(error_failed_not_kept) }
	mut failing := false
	for id in c.args {
		retried := queue.from(ctx).retry_batch(ctx, id) or {
			c.error(err.msg().trim_string_left('queue: '))
			failing = true
			continue
		}
		if retried == 0 {
			c.info('Batch `${id}` has no failed jobs.')
		} else {
			c.success('${retried} failed ${str.plural('job', retried)} of batch `${id}` retried.')
		}
	}
	return if failing { 1 } else { 0 }
}

// prune_batches deletes the batches that finished more than --hours ago
// (24), and with --unfinished or --cancelled, the unfinished or cancelled
// ones created more than that many hours ago.
fn prune_batches(ctx context.Context, mut c console.Console) ! {
	finished := int_option(c, 'hours', 24)!
	unfinished := int_option(c, 'unfinished', 0)!
	cancelled := int_option(c, 'cancelled', 0)!
	for prune in [
		PruneOption{finished, .finished, 'finished'},
		PruneOption{unfinished, .unfinished, 'unfinished'},
		PruneOption{cancelled, .cancelled, 'cancelled'},
	] {
		// Only finished batches are pruned unless an option asks for more.
		if prune.hours == 0 && prune.kind != .finished {
			continue
		}
		before := date.now(ctx).add(-time.Duration(prune.hours) * time.hour)
		deleted := queue.from(ctx).prune_batches(ctx, before, prune.kind)!
		if deleted == 0 {
			c.info('No ${prune.name} batches found.')
		} else {
			c.success('${deleted} ${prune.name} ${str.plural('batch', int(deleted))} deleted.')
		}
	}
}

struct PruneOption {
	hours int
	kind  queue.Prune
	name  string
}
