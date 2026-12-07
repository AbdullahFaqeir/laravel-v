module queue

import context
import sync.stdatomic
import time
import laravel.cache
import laravel.date
import laravel.db
import laravel.log
import laravel.tracing

const errors_ttl = 24 * time.hour

// JobInfo says which job a worker settled.
pub struct JobInfo {
pub:
	id         string
	name       string
	connection string
	queue      string
	attempt    int
}

// JobProcessed is a job a worker settled, however it ended.
pub struct JobProcessed {
pub:
	job      JobInfo
	outcome  Outcome
	duration time.Duration
}

// JobFailed is a job that failed for good.
pub struct JobFailed {
pub:
	job JobInfo
	err IError
}

// Worker runs the jobs of one connection.
pub struct Worker {
	q          Queue
	connection string
mut:
	driver Driver
}

// worker returns a worker for a connection.
pub fn (q Queue) worker(connection string) !Worker {
	conn := q.shared.connections[connection] or {
		return error('queue: there is no queue connection named "${connection}"')
	}
	return Worker{
		q:          q
		connection: connection
		driver:     conn.driver
	}
}

// reserve takes the next job from the first of the queues that has one.
pub fn (mut w Worker) reserve(ctx context.Context, queues []string) !(Reserved, bool) {
	return w.driver.reserve(ctx, queues)
}

// Processed is how a worker settled a job.
pub struct Processed {
pub:
	name     string
	outcome  Outcome
	duration time.Duration
	err      ?IError
}

struct Place {
	connection string
	queue      string
	number     int
}

// process runs a reserved job and settles it: deletes it when it ends,
// releases it to run again, or fails it, keeping it with the failed jobs.
// It fails only when the job couldn't be settled.
pub fn (mut w Worker) process(ctx context.Context, mut job Reserved) !Processed {
	tctx := db.track_writes(ctx)
	started := time.now()
	p := decode_payload(job.payload()) or { return w.unreadable(tctx, mut job, err, started) }
	pctx := p.restore(tctx) or { return w.unreadable(tctx, mut job, err, started) }
	pl := Place{
		connection: w.connection
		queue:      job.queue()
		number:     job.attempts()
	}
	options := w.q.options(p.job, p.data)
	counted := if options.max_errors > 0 {
		?ErrorCount(ErrorCount{
			q:   w.q
			max: options.max_errors
			id:  p.id
		})
	} else {
		none
	}
	sctx, mut span := start_span(pctx, p, pl, messaging_system(job))
	mut res, exhausted := w.exhausted(pctx, job, p, options, counted)
	if !exhausted {
		mut beating := start_heartbeat(w.q, pctx, job)
		res = w.q.attempt(sctx, p, pl, options)
		beating.stop()
		if c := counted {
			c.finished(pctx)
		}
		res = res.wait_for_limit(pctx, p, options).within_retry_for(pctx, p, options,
			job.attempts())
	}
	outcome := w.settle(pctx, sctx, mut job, p, pl, options, counted, res) or {
		end_span(mut span, res)
		return err
	}
	if outcome !in [.released, .retrying] {
		// A unique job that ended gives back its lock.
		w.q.release_unique(pctx, p, options)
	}
	end_span(mut span, res)
	processed := Processed{
		name:     p.job
		outcome:  outcome
		duration: time.since(started)
		err:      if res.kind == .failed { res.err } else { none }
	}
	w.q.emit_processed(pctx, JobProcessed{
		job:      info(p, pl)
		outcome:  outcome
		duration: processed.duration
	})
	return processed
}

fn (w &Worker) exhausted(ctx context.Context, job Reserved, p &Payload, options Options, counted ?ErrorCount) (RunResult, bool) {
	if expires_within(ctx, p, options, 0) {
		return failure(error('queue: ${p.job} has run past its retry_for'), false), true
	}
	if options.retry_for == 0 && job.attempts() > options.tries() {
		return failure(error('queue: ${p.job} has been attempted more than its ${options.tries()} tries allow'),
			false), true
	}
	c := counted or { return RunResult{}, false }
	if c.started(ctx) {
		return RunResult{}, false
	}
	w.q.shared.logger.warn(ctx, 'the worker running this job stopped before it finished, which counts as an error')
	if c.exceeded(ctx) {
		return failure(error('queue: ${p.job} stopped its worker, and that was the last of its ${c.max} max_errors'),
			false), true
	}
	return RunResult{}, false
}

fn expires_within(ctx context.Context, p &Payload, options Options, d time.Duration) bool {
	return options.retry_for > 0
		&& p.dispatched_at + i64(options.retry_for / time.second) <= date.now(ctx).add(d).unix()
}

// Heartbeat renews a running job's reservation in a thread of its own.
@[heap]
struct Heartbeat {
mut:
	stopped &stdatomic.AtomicVal[bool] = stdatomic.new_atomic(false)
	thread  ?thread
}

fn start_heartbeat(q Queue, ctx context.Context, job Reserved) &Heartbeat {
	mut h := &Heartbeat{}
	quiet := db.without_cancel(ctx)
	h.thread = spawn fn [q, quiet, job, mut h] () {
		mut reserved := job
		mut waited := time.Duration(0)
		for !h.stopped.load() {
			time.sleep(50 * time.millisecond)
			waited += 50 * time.millisecond
			if waited < heartbeat {
				continue
			}
			waited = 0
			held := reserved.renew(quiet) or {
				q.shared.logger.warn(quiet, "the job's reservation couldn't be renewed", log.err('error',
					err))
				continue
			}
			if !held {
				q.shared.logger.warn(quiet, 'another worker took over this job after its reservation lapsed, so it may run twice')
				return
			}
		}
	}()
	return h
}

fn (mut h Heartbeat) stop() {
	h.stopped.store(true)
	if t := h.thread {
		t.wait()
	}
}

fn (mut w Worker) settle(ctx context.Context, sctx context.Context, mut job Reserved, p &Payload, pl Place, options Options, counted ?ErrorCount, res RunResult) !Outcome {
	uctx := db.without_cancel(ctx)
	match res.kind {
		.released {
			job.release(uctx, res.delay)!
			return .released
		}
		.failed {
			if res.retry && !w.out_of_retries(uctx, job, options, counted) {
				wait := options.backoff(job.attempts())
				w.q.warn_retry(sctx, res.error(), log.int_attr('attempt', pl.number), log.attr('retry_in',
					duration_text(wait)))
				job.release(uctx, wait)!
				return .retrying
			}
			held, kept := remove(uctx, mut job, res.error())!
			if held {
				if !kept {
					w.q.record_failed(uctx, FailedJob{
						id:         p.id
						connection: pl.connection
						queue:      pl.queue
						payload:    job.payload()
						error:      res.error().msg()
						failed_at:  date.now(uctx)
					})
				}
				w.q.fail_for_good(sctx, p, pl, options, res.error())
			}
			if c := counted {
				c.forget(uctx)
			}
			return .failed
		}
		else {}
	}
	job.delete(uctx)!
	if c := counted {
		c.forget(uctx)
	}
	return res.kind.outcome()
}

fn (w &Worker) out_of_retries(ctx context.Context, job Reserved, options Options, counted ?ErrorCount) bool {
	if options.retry_for == 0 && job.attempts() >= options.tries() {
		return true
	}
	c := counted or { return false }
	return c.exceeded(ctx)
}

// unreadable fails a job whose payload can't be read.
fn (mut w Worker) unreadable(ctx context.Context, mut job Reserved, err IError, started time.Time) !Processed {
	stored, stored_id := stored_name(job.payload())
	name := first(stored, 'an unreadable job')
	jctx := log.with_entry(ctx, log.attr('job', name))
	held, kept := remove(jctx, mut job, err)!
	if held && !kept {
		w.q.record_failed(jctx, FailedJob{
			id:         first(stored_id, new_id())
			connection: w.connection
			queue:      job.queue()
			payload:    job.payload()
			error:      err.msg()
			failed_at:  date.now(jctx)
		})
	}
	if held {
		w.q.report_failure(jctx, err)
	}
	return Processed{
		name:     name
		outcome:  .failed
		duration: time.since(started)
		err:      err
	}
}

fn (q Queue) fail_for_good(ctx context.Context, p &Payload, pl Place, options Options, err IError) {
	q.fail_chain_and_batch(ctx, p, err)
	q.run_failed(ctx, p, pl, options, err)
	q.emit_failed(ctx, JobFailed{
		job: info(p, pl)
		err: err
	})
	q.report_failure(ctx, err, log.int_attr('attempt', pl.number))
}

fn (q Queue) warn_retry(ctx context.Context, err IError, attrs ...log.Attr) {
	q.shared.logger.warn(log.with_logged_error(ctx, err), 'the job failed and will be retried: ' + err.msg(), ...attrs)
}

// report_failure reports err as the failure of a job, as the application
// ctx carries reports the errors that are its fault, or logs it when ctx
// carries none.
fn (q Queue) report_failure(ctx context.Context, err IError, attrs ...log.Attr) {
	mut all := attrs.clone()
	all << log.attr('type', err.type_name())
	log.report(ctx, q.shared.logger, err, ...all)
}

fn (q Queue) record_failed(ctx context.Context, job FailedJob) {
	mut failed := q.shared.cfg.failed or { return }
	failed.record(ctx, job) or {
		q.shared.logger.error(log.with_logged_error(ctx, err), "a failed job couldn't be kept: " + err.msg())
	}
}

fn (q Queue) run_failed(ctx context.Context, p &Payload, pl Place, options Options, err IError) {
	d := q.shared.by_name[p.job] or { return }
	rctx, cancel := q.run_context(ctx, p, pl, options)
	defer {
		cancel()
	}
	decoded := d.decode(rctx, p.data, true) or { return }
	if isnil(decoded.failed) {
		return
	}
	mut outcome := Ran{}
	run_failed_safely(decoded.failed, rctx, err, mut outcome)
	if hook_err := outcome.err {
		q.shared.logger.error(log.with_logged_error(rctx, hook_err), "the job's failed method failed: " + hook_err.msg())
	}
}

fn (q Queue) run_context(ctx context.Context, p &Payload, pl Place, options Options) (context.Context, context.CancelFn) {
	timeout := options.timeout()
	mut parent := ctx
	tctx, cancel := context.with_timeout_cause(mut parent, timeout, TimeoutError{
		timeout: timeout
	})
	mut rctx := context.with_value(tctx, attempt_key, context.Any(&Attempt{
		id:         p.id
		name:       p.job
		connection: pl.connection
		queue:      pl.queue
		number:     pl.number
		batch:      p.batch
		q:          q
	}))
	if !isnil(q.shared.cfg.unit) {
		unit := q.shared.cfg.unit
		rctx = unit(rctx)
	}
	return rctx, cancel
}

// attempt runs one attempt of the job: its middleware and handle, then
// the rest of its chain and its batch's bookkeeping. A job of a cancelled
// batch is skipped.
fn (q Queue) attempt(ctx context.Context, p &Payload, pl Place, options Options) RunResult {
	mut cancelled := false
	if p.batch != '' {
		if store := q.shared.cfg.batches {
			cancelled = store.cancelled(ctx, p.batch) or { return failure(err, true) }
		}
	}
	mut res := RunResult{
		kind: .skipped
	}
	mut a := ?&Attempt(none)
	if !cancelled {
		res, a = q.run(ctx, p, pl, options)
	}
	match res.kind {
		.skipped, .debounced, .missing_models {
			if p.batch != '' {
				q.record_member(ctx, p, member_skipped, p.chain.member_ids(), []string{},
					none) or { return failure(err, true) }
			}
		}
		.succeeded, .deleted {
			if found := a {
				q.continue_chain(ctx, p, found) or { return failure(err, true) }
			}
		}
		else {}
	}
	return res
}

// continue_chain dispatches the rest of a job's chain, with what the job
// added to it, and records the job's success in its batch.
fn (q Queue) continue_chain(ctx context.Context, p &Payload, a &Attempt) ! {
	mut held := unsafe { a }
	held.mu.lock()
	mut jobs := held.prepended.clone()
	jobs << p.chain.jobs
	jobs << held.appended
	added := held.added.clone()
	cancel := held.cancel
	held.mu.unlock()
	rest := ChainSpec{
		...p.chain
		group: p.group
		jobs:  jobs
	}
	if p.batch == '' {
		q.dispatch_chain(ctx, rest, '', 0)!
		return
	}
	store := q.batches()!
	if cancel {
		store.cancel(ctx, p.batch)!
	}
	mut added_members := []ChainSpec{}
	mut joined := []string{}
	for l in added {
		if _ := l.batch {
			return error("queue: a batch can't hold another batch")
		}
		added_members << ChainSpec{
			jobs:       [l]
			connection: p.chain.connection
			queue:      p.chain.queue
			group:      p.group
		}
		joined << l.member_id()
	}
	original := p.chain.member_ids()
	for l in rest.jobs {
		if _ := l.batch {
			return error("queue: a chain in a batch can't hold another batch")
		}
		if l.member_id() !in original {
			joined << l.member_id()
		}
	}
	q.record_member(ctx, p, member_succeeded, original, joined, none)!
	added_members << rest
	for m in added_members {
		q.dispatch_chain(ctx, m, p.batch, 0)!
	}
}

// record_member records a member's status in its batch, and runs the
// callbacks that are due.
fn (q Queue) record_member(ctx context.Context, p &Payload, to string, rest []string, joined []string, failure ?IError) ! {
	store := q.batches()!
	due, ok := store.record(ctx, p.batch, p.id, to, rest, joined)!
	if !ok {
		return
	}
	found, _ := store.find(ctx, p.batch)!
	if due.catch {
		q.call_batch(ctx, due.options.catch, 'catch', found, failure)
	}
	if due.then {
		q.call_batch(ctx, due.options.then, 'then', found, none)
	}
	if due.finally {
		q.call_batch(ctx, due.options.finally, 'finally', found, none)
		if !due.cancelled {
			q.continue_after(ctx, due.options)!
		}
	}
}

// fail_chain_and_batch calls the chain's catch callbacks, and records the
// job as failed in its batch.
fn (q Queue) fail_chain_and_batch(ctx context.Context, p &Payload, err IError) {
	q.call_batch(ctx, p.chain.catch, 'catch', none, err)
	if p.batch == '' {
		return
	}
	q.record_member(ctx, p, member_failed, p.chain.member_ids(), []string{}, err) or {
		q.shared.logger.error(log.with_logged_error(ctx, err), "the job's failure couldn't be recorded in its batch: " +
			err.msg(), log.attr('batch', p.batch))
	}
}

fn (q Queue) run(ctx context.Context, p &Payload, pl Place, options Options) (RunResult, ?&Attempt) {
	d := q.shared.by_name[p.job] or {
		return failure(UnknownJobError{
			job: p.job
		}, false), none
	}
	if q.superseded(ctx, p) {
		return RunResult{
			kind: .debounced
		}, none
	}
	rctx, cancel := q.run_context(ctx, p, pl, options)
	defer {
		cancel()
	}
	a := attempt_in(rctx)
	decoded := d.decode(rctx, p.data, true) or { return q.unrestorable(rctx, options, err), none }
	if isnil(decoded.handle) {
		return failure(error('queue: ${p.job} is a callback, not a job'), false), none
	}
	mut next := decoded.handle
	if options.unique_until_processing && p.unique_key != '' {
		// The lock goes once the middleware lets the job run.
		handle := next
		next = fn [q, p, options, handle] (ctx context.Context) ! {
			q.release_unique(ctx, p, options)
			handle(ctx)!
		}
	}
	for i := decoded.middleware.len - 1; i >= 0; i-- {
		m := decoded.middleware[i]
		inner := next
		next = fn [m, inner] (ctx context.Context) ! {
			m(ctx, inner)!
		}
	}
	mut outcome := Ran{}
	run_safely(next, rctx, mut outcome)
	mut failed := outcome.err
	if failed != none {
		mut c := rctx
		if c.err() !is none {
			cause := context.cause(rctx)
			if cause is TimeoutError {
				failed = cause
			}
		}
	}
	if found := a {
		mut held := unsafe { found }
		held.mu.lock()
		errs := held.errs.clone()
		held.mu.unlock()
		if failed == none && errs.len > 0 {
			failed = errs[0]
		}
	}
	return ended(failed), a
}

// unrestorable is how a job ends when it couldn't be read back: deleted
// when its models are gone, unless its options ask to fail, failed for
// good when they're gone or its data doesn't decode, and retried when a
// query failed.
fn (q Queue) unrestorable(ctx context.Context, options Options, err IError) RunResult {
	if err is MissingModelsError && !options.fail_when_missing_models {
		q.shared.logger.info(ctx, 'deleted a queued job whose models are gone', log.err('error',
			err))
		return RunResult{
			kind: .missing_models
		}
	}
	if err is MissingModelsError || err is UndecodableError {
		return failure(err, false)
	}
	return failure(err, true)
}

// Ran is how a job's code ended: recover() only works directly in a
// defer block, so a run writes its outcome here.
struct Ran {
mut:
	err ?IError
}

fn run_safely(work fn (ctx context.Context) !, ctx context.Context, mut out Ran) {
	defer {
		if msg := recover() {
			out.err = PanicError{
				value: msg.str()
			}
		}
	}
	work(ctx) or { out.err = err }
}

fn run_failed_safely(work fn (ctx context.Context, err IError) !, ctx context.Context, failed IError, mut out Ran) {
	defer {
		if msg := recover() {
			out.err = PanicError{
				value: msg.str()
			}
		}
	}
	work(ctx, failed) or { out.err = err }
}

// run_once runs a job at once, as the sync connection does, and returns
// its error.
fn (q Queue) run_once(ctx context.Context, job Routed) ! {
	p := job.p
	pctx := p.entry(ctx)
	pl := Place{
		connection: job.connection
		queue:      job.queue
		number:     1
	}
	sctx, mut span := start_span(pctx, p, pl, 'sync')
	res := q.attempt(sctx, p, pl, job.options)
	end_span(mut span, res)
	if res.kind != .released {
		q.release_unique(sctx, p, job.options)
	}
	if res.kind != .failed {
		return
	}
	q.fail_chain_and_batch(sctx, p, res.error())
	q.run_failed(sctx, p, pl, job.options, res.error())
	return res.error()
}

fn info(p &Payload, pl Place) JobInfo {
	return JobInfo{
		id:         p.id
		name:       p.job
		connection: pl.connection
		queue:      pl.queue
		attempt:    pl.number
	}
}

fn (q Queue) emit_processed(ctx context.Context, e JobProcessed) {
	if !isnil(q.shared.cfg.processed) {
		hear := q.shared.cfg.processed
		hear(ctx, e)
	}
}

fn (q Queue) emit_failed(ctx context.Context, e JobFailed) {
	if !isnil(q.shared.cfg.failed_job) {
		hear := q.shared.cfg.failed_job
		hear(ctx, e)
	}
}

// ErrorCount counts the attempts of a job with max_errors that ended in an
// error, in the cache, with a marker for an attempt that is running, so a
// worker that died mid-run counts too.
struct ErrorCount {
	q   Queue
	max int
	id  string
}

fn (e ErrorCount) keys() (string, string) {
	return 'laravel:job-errors:' + e.id, 'laravel:job-running:' + e.id
}

fn (e ErrorCount) cache() &cache.Cache {
	return e.q.shared.cache
}

fn (e ErrorCount) started(ctx context.Context) bool {
	_, running := e.keys()
	added := e.cache().add(ctx, running, true, errors_ttl) or {
		e.warn(ctx, err)
		return true
	}
	return added
}

fn (e ErrorCount) finished(ctx context.Context) {
	_, running := e.keys()
	e.cache().forget(ctx, running) or { e.warn(ctx, err) }
}

fn (e ErrorCount) exceeded(ctx context.Context) bool {
	count, _ := e.keys()
	n := e.cache().increment_or_add(ctx, count, 1, errors_ttl) or {
		e.warn(ctx, err)
		return false
	}
	return n >= i64(e.max)
}

fn (e ErrorCount) forget(ctx context.Context) {
	count, running := e.keys()
	for key in [count, running] {
		e.cache().forget(ctx, key) or { e.warn(ctx, err) }
	}
}

fn (e ErrorCount) warn(ctx context.Context, err IError) {
	e.q.shared.logger.warn(ctx, "a job's errors couldn't be counted in the cache", log.err('error',
		err))
}

fn start_span(ctx context.Context, p &Payload, pl Place, system string) (context.Context, ?tracing.Span) {
	mut tracer := tracing.tracer_of(ctx) or { return ctx, none }
	tctx := tracing.continue_trace(ctx, p.trace)
	sctx, span := tracer.start(tctx, p.job, .consumer, time.now(), [
		tracing.str_attr('messaging.system', system),
		tracing.str_attr('messaging.operation.name', 'process'),
		tracing.str_attr('messaging.operation.type', 'process'),
		tracing.str_attr('messaging.destination.name', pl.queue),
		tracing.str_attr('messaging.message.id', p.id),
	])
	return sctx, span
}

// messaging_system names a reserved job's system for its span: database
// for the database driver's, and the module's name for another's.
fn messaging_system(job Reserved) string {
	if job is DatabaseJob {
		return 'database'
	}
	if job is MessagingSystem {
		return job.messaging_system()
	}
	return job.type_name()
}

// MessagingSystem is a reserved job that names its backend for
// OpenTelemetry's messaging.system attribute, as aws_sqs or redis.
pub interface MessagingSystem {
	messaging_system() string
}

fn end_span(mut span ?tracing.Span, res RunResult) {
	if mut s := span {
		s.end(if res.kind == .failed { res.err } else { none })
	}
}
