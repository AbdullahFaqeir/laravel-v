module workflow

import context
import time
import laravel.date
import laravel.log
import laravel.queue
import laravel.tracing

// lease_duration is how long an advance holds its run before another may
// take it, unless the advance renews it.
const lease_duration = 60 * time.second

// held_retry is how long a wake-up waits before it tries again when
// another advance holds the run.
const held_retry = 10 * time.second

// Advanced is how one advance of a run ended.
struct Advanced {
	// held reports that another advance holds the run, so this one did
	// nothing.
	held bool
	// wake_at is when the run's next advance must be queued, on the queue
	// of record, or the zero time when none must be: the run ended, waits
	// only for a resume, or has its wake-up queued already.
	wake_at time.Time
	record  RunRecord
	// failure is the message of the error the run failed with for good, or
	// ''.
	failure string
}

// advance executes a single advance of the run id in the current process
// without enqueueing its next wake-up. Any step name present in
// replacements records the given JSON directly instead of calling the
// step function. workflowtest uses it to drive runs in tests. It returns
// an error only if the backing Store fails.
pub fn (mut w Workflows) advance(ctx context.Context, id RunID, replacements map[string]string) ! {
	w.advance_run(ctx, id, replacements)!
}

fn (mut w Workflows) advance_run(ctx context.Context, id RunID, replacements map[string]string) !Advanced {
	claim := w.store.claim(ctx, id, lease_duration)!
	match claim.state {
		.held {
			return Advanced{
				held: true
			}
		}
		.ended {
			return Advanced{}
		}
		.claimed {}
	}
	record := claim.run
	// Every advance runs with the context values the run started with,
	// tagged with the workflow's name and run ID for log lines.
	mut rctx := restore_context(ctx, record.context)
	rctx = log.with_entry(rctx, log.attr('workflow', record.workflow), log.attr('workflow_run',
		id))
	mut tracer := tracing.tracer_of(rctx) or {
		return w.advance_claimed(rctx, record, claim.lease, claim.entries, replacements)
	}
	sctx, mut span := tracer.start(rctx, 'workflow ' + record.workflow, .internal, time.now(),
		[
		tracing.Attr{'workflow.run', id},
		tracing.Attr{'workflow.name', record.workflow},
	])
	advanced := w.advance_claimed(sctx, record, claim.lease, claim.entries, replacements) or {
		span.end(err)
		return err
	}
	span.end(if advanced.failure != '' { ?IError(error(advanced.failure)) } else { none })
	return advanced
}

fn (mut w Workflows) advance_claimed(ctx context.Context, record RunRecord, lease Lease, entries []Entry, replacements map[string]string) !Advanced {
	d := w.definition_named(record.workflow) or {
		return w.fail(ctx, record, lease, none, error("the workflow ${record.workflow} isn't one the application knows: add its definition to laravel.Options.workflows"))
	}
	mut base := ctx
	mut run_ctx, cancel_lease := context.with_cancel(mut base)
	defer {
		cancel_lease()
	}
	mut run := new_run(run_ctx, w, record, lease, entries, replacements)
	mut renewal := w.renewing(ctx, record.id, lease, fn [mut run, cancel_lease] () {
		run.end(.lost, lease_lost())
		cancel_lease()
	})
	driven := drive(mut run, d, record.input)
	renewal.stop()

	run.mu.lock()
	ending := run.ending
	suspended := run.suspended
	wake_at := run.wake_at
	attributes := run.attributes.clone()
	run.mu.unlock()
	now := date.now(ctx)
	if attributes != record.attributes && (ending.kind == .none || ending.kind == .broken) {
		w.store.set_attributes(ctx, record.id, lease, attributes) or {
			if err is LeaseLostError {
				return Advanced{}
			}
			return w.retry_later(ctx, record.id, lease, now, err)
		}
	}

	if ending.kind == .store_failed {
		return w.retry_later(ctx, record.id, lease, now, error(ending.err))
	}
	if ending.kind == .lost {
		return Advanced{}
	}
	if ending.kind == .broken {
		return w.fail(ctx, record, lease, d, error(ending.err))
	}
	if driven.suspended && suspended {
		w.store.release(ctx, record.id, lease, Outcome{
			status:  .waiting
			wake_at: wake_at
		}, now) or { return unless_lost(err) }
		// A wake-up is already queued when an earlier advance suspended
		// until the same time.
		if record.wake_at == wake_at && record.wake_at > now {
			return Advanced{}
		}
		return Advanced{
			wake_at: wake_at
			record:  record
		}
	}
	if driven.suspended {
		return w.fail(ctx, record, lease, d, error('the handle of the workflow ${record.workflow} returned a workflow.Suspended, but no operation suspended the run: return the errors of the run\'s operations as they are'))
	}
	if cause := driven.err {
		return w.fail(ctx, record, lease, d, cause)
	}
	w.store.release(ctx, record.id, lease, Outcome{
		status: .completed
		output: driven.output
	}, now) or { return unless_lost(err) }
	emit(ctx, RunCompleted{
		run_id:   record.id
		workflow: record.workflow
	})
	return Advanced{}
}

// retry_later gives up the lease, so the queue's retry of this advance
// can take the run.
fn (mut w Workflows) retry_later(ctx context.Context, id RunID, lease Lease, now time.Time, err IError) !Advanced {
	w.store.release(ctx, id, lease, Outcome{
		status:  .waiting
		wake_at: now
	}, now) or {}
	return err
}

// unless_lost returns err, or nothing when the advance lost its lease,
// because the run was cancelled or another advance took it over.
fn unless_lost(err IError) !Advanced {
	if err is LeaseLostError {
		return Advanced{}
	}
	return err
}

// Driven is how handle returned: its output as JSON, or its error, and
// whether that error was a Suspended.
struct Driven {
	output    string
	err       ?IError
	suspended bool
}

// drive calls the workflow's handle and waits for the tasks it started. A
// panic in handle fails the run, as an error would.
fn drive(mut run Run, d Definition, input string) Driven {
	mut handled := &Handled{}
	call_handle(mut run, d, input, mut handled)
	run.tasks.wait()
	if cause := handled.err {
		if cause is Suspended {
			return Driven{
				suspended: true
			}
		}
		return Driven{
			err: cause
		}
	}
	return Driven{
		output: handled.output
	}
}

// Handled is how handle returned: recover() only works directly in a
// defer block, so call_handle writes it here.
@[heap]
struct Handled {
mut:
	output string
	err    ?IError
}

fn call_handle(mut run Run, d Definition, input string, mut out Handled) {
	defer {
		if msg := recover() {
			out.err = error('the workflow panicked: ${msg}')
		}
	}
	out.output = d.handle(input, mut run) or {
		out.err = err
		return
	}
}

// call_failed calls the workflow's failed method, and returns its error,
// counting a panic as one.
fn call_failed(ctx context.Context, d Definition, input string, cause IError) ! {
	mut out := &Handled{}
	call_failed_safely(ctx, d, input, cause, mut out)
	if err := out.err {
		return err
	}
}

fn call_failed_safely(ctx context.Context, d Definition, input string, cause IError, mut out Handled) {
	defer {
		if msg := recover() {
			out.err = error('the failed method of the workflow ${d.name} panicked: ${msg}')
		}
	}
	d.failed(ctx, input, cause) or { out.err = err }
}

// Renewal renews a run's lease until it's stopped.
@[heap]
struct Renewal {
mut:
	stop_ch chan bool
	stopped chan bool
}

// renewing renews the run's lease until stop is called, and waits for any
// renewal in flight to finish before stop returns. When the store reports
// a lost lease, it calls on_lost and stops renewing.
fn (mut w Workflows) renewing(ctx context.Context, id RunID, lease Lease, on_lost fn ()) &Renewal {
	mut r := &Renewal{
		stop_ch: chan bool{cap: 1}
		stopped: chan bool{cap: 1}
	}
	spawn renew_loop(mut w, ctx, id, lease, on_lost, mut r)
	return r
}

fn renew_loop(mut w Workflows, ctx context.Context, id RunID, lease Lease, on_lost fn (), mut r Renewal) {
	defer {
		r.stopped <- true
	}
	for {
		select {
			_ := <-r.stop_ch {
				return
			}
			lease_duration / 3 {
				w.store.renew(ctx, id, lease, lease_duration) or {
					if err is LeaseLostError {
						on_lost()
						return
					}
					report(ctx, error("workflow: the lease of the run ${id} couldn't be renewed: ${err.msg()}"))
				}
			}
		}
	}
}

fn (mut r Renewal) stop() {
	r.stop_ch <- true
	_ := <-r.stopped
}

// fail fails the run for good, then runs the workflow's failed method and
// dispatches RunFailed. A none d is a run whose workflow can't be read.
fn (mut w Workflows) fail(ctx context.Context, record RunRecord, lease Lease, d ?Definition, cause IError) !Advanced {
	message := cause.msg()
	w.store.release(ctx, record.id, lease, Outcome{
		status: .failed
		error:  message
	}, date.now(ctx)) or { return unless_lost(err) }
	report(ctx, cause)
	if definition := d {
		if definition.failed != unsafe { nil } {
			call_failed(ctx, definition, record.input, cause) or { report(ctx, err) }
		}
	}
	emit(ctx, RunFailed{
		run_id:   record.id
		workflow: record.workflow
		error:    message
	})
	return Advanced{
		failure: message
	}
}

// retry resets a failed run to pending so it resumes from the failed step
// while keeping all previously completed steps, then enqueues its next
// advance. retry returns false if the run does not exist, is not failed,
// or had its data purged.
pub fn (mut w Workflows) retry(ctx context.Context, id RunID) !bool {
	found := w.store.find(ctx, id)!
	if !found.found {
		return false
	}
	if !w.store.retry(ctx, id, date.now(ctx))! {
		return false
	}
	w.schedule(ctx, id, found.run.connection, found.run.queue, time.Time{})!
	return true
}

// recover enqueues an advance job for every overdue run whose sleep,
// timeout, retry, resume, or expired lease was missed, such as after a
// worker crash or a cleared queue. It returns the number of runs
// scheduled.
pub fn (mut w Workflows) recover(ctx context.Context) !int {
	overdue := w.store.overdue(ctx, date.now(ctx))!
	for run in overdue {
		w.schedule(ctx, run.id, run.connection, run.queue, time.Time{})!
	}
	return overdue.len
}

// schedule queues an advance of the run, at at, or straight away when at
// has passed. A connection that runs jobs as they're dispatched can't
// delay one, so a later advance waits for a test or workflow:recover.
fn (mut w Workflows) schedule(ctx context.Context, id RunID, connection string, queue_name string, at time.Time) ! {
	now := date.now(ctx)
	due := at > now
	if due && !queue.from(ctx).delays(connection) {
		return
	}
	mut q := queue.from(ctx).connection(connection).on_queue(queue_name)
	if due {
		q = q.delay(at - now)
	}
	q.dispatch(ctx, AdvanceRun{
		run_id: id
	})!
}

// wake advances the run once, as a queued job does, and queues its next
// wake-up.
fn (mut w Workflows) wake(ctx context.Context, id RunID) ! {
	result := w.advance_run(ctx, id, map[string]string{})!
	if result.held {
		found := w.store.find(ctx, id)!
		if !found.found {
			return
		}
		w.schedule(ctx, id, found.run.connection, found.run.queue, date.now(ctx).add(held_retry))!
		return
	}
	if !is_zero(result.wake_at) {
		w.schedule(ctx, id, result.record.connection, result.record.queue, result.wake_at)!
	}
	// A failed run reported its failure, and workflow:retry retries it,
	// so the queue doesn't.
}

// AdvanceRun is the queued job that advances a run once.
pub struct AdvanceRun {
pub:
	run_id RunID
}

pub fn (j AdvanceRun) job_name() string {
	return 'laravel.workflow.advance'
}

pub fn (j AdvanceRun) job_options() queue.Options {
	// A step may run as long as its own timeout allows, and the lease
	// keeps other advances out.
	return queue.Options{
		tries:   10
		timeout: time.hour
		backoff: [time.second, 10 * time.second, time.minute]
	}
}

pub fn (j AdvanceRun) handle(ctx context.Context) ! {
	mut w := from_function(ctx, 'the workflow advance job')
	w.wake(ctx, j.run_id)!
}
