module workflow

import context
import sync
import time
import x.json2
import laravel.date
import laravel.log
import laravel.tracing

// default_tries is how many times a step runs before it fails for good,
// unless it sets tries.
const default_tries = 3

// inbox_reads is how many times a run may read one inbox, since every read
// replays on every advance.
const inbox_reads = 1000

// default_backoff is how long a step waits before each retry, unless it
// sets backoff. The last wait repeats.
const default_backoff = [10 * time.second, time.minute]

// Suspended is the error an operation returns when it suspended the run:
// for a sleep, a token, or a step's retry. handle passes it on with `!`,
// and the advance ends, so a later job resumes the run from that point.
// An `or` block that handles an operation's error must pass a Suspended
// on, and once the run suspended or must end, every operation returns
// one. The Go port ends the goroutine instead.
pub struct Suspended {
	Error
}

pub fn (e Suspended) msg() string {
	return 'workflow: the run suspended'
}

// is_suspended reports whether err is a Suspended.
pub fn is_suspended(err IError) bool {
	return err is Suspended
}

// Run represents a single advance of a workflow run passed to the
// workflow's handle method. Perform all durable operations through it:
// step, Run.do, task, Run.sleep, Run.sleep_until, wait_for, wait_within
// and inbox.
//
// Each advance calls handle from the top. Operations already recorded in
// the run's journal return their saved results immediately without
// re-executing, while the first unrecorded operation performs its work.
// When an operation must wait for a sleep, a token, or a retry backoff, it
// suspends the run and returns a Suspended error, which handle passes on,
// and the advance ends so a later worker job resumes from that point.
//
// Run is a context.Context with the application and the context values
// captured when the run started, so handle can pass run to helpers such
// as services.from(run). Perform I/O inside step functions using the
// context passed to each step.
@[heap]
pub struct Run {
pub:
	// ctx is the advance's context.
	ctx context.Context
mut:
	id           RunID
	lease        Lease
	workflow     string
	started_at   time.Time
	store        Store
	logger       ?&log.Logger
	replacements map[string]string
	// tasks are the threads that task started.
	tasks &sync.WaitGroup = sync.new_waitgroup()
	mu    &sync.Mutex     = sync.new_mutex()
	// journal holds the entries by kind and name.
	journal map[string]Entry
	// reached are the operations this advance has reached, to catch a name
	// used twice.
	reached map[string]bool
	// sleeps and tokens number the unnamed sleeps and the generated tokens
	// in the order the advance reaches them.
	sleeps int
	tokens int
	// outstanding counts the tasks that task started and nothing has
	// waited for, while which numbering an operation could change on a
	// replay.
	outstanding int
	// suspended is set once an operation suspended the run, and wake_at is
	// the earliest time such an operation has something to do.
	suspended  bool
	wake_at    time.Time
	ending     Ending
	attributes map[string]string
}

// Ending is why an advance ends however handle goes on.
struct Ending {
	kind EndingKind
	err  string
}

enum EndingKind {
	none
	// broken means the run broke a rule the runtime checks, or its journal
	// doesn't decode: it fails.
	broken
	// store_failed means the store couldn't be read or written: the
	// advance fails, and the queue retries it.
	store_failed
	// lost means the advance lost its lease, because the run was cancelled
	// or another worker claimed it.
	lost
}

fn entry_key(kind Kind, name string) string {
	return '${kind}\x00${name}'
}

fn new_run(ctx context.Context, w &Workflows, record RunRecord, lease Lease, entries []Entry, replacements map[string]string) &Run {
	mut journal := map[string]Entry{}
	for entry in entries {
		journal[entry_key(entry.kind, entry.name)] = entry
	}
	return &Run{
		ctx:          ctx
		id:           record.id
		lease:        lease
		workflow:     record.workflow
		started_at:   record.created_at
		store:        w.store
		logger:       w.logger
		replacements: replacements.clone()
		journal:      journal
		attributes:   record.attributes.clone()
	}
}

// The context.Context methods, so a run passes as its context.

pub fn (r &Run) deadline() ?time.Time {
	return r.ctx.deadline()
}

pub fn (r &Run) value(key context.Key) ?context.Any {
	return r.ctx.value(key)
}

pub fn (mut r Run) done() chan int {
	mut ctx := r.ctx
	return ctx.done()
}

pub fn (mut r Run) err() IError {
	mut ctx := r.ctx
	return ctx.err()
}

// id returns the run's stable RunID, which stays the same across every
// advance and can be combined with a step name as an idempotency key.
pub fn (r &Run) id() RunID {
	return r.id
}

// started_at returns the timestamp when the run started, which stays the
// same across every advance.
pub fn (r &Run) started_at() time.Time {
	return r.started_at
}

// attributes returns a copy of the run's labels from its start and
// set_attribute.
pub fn (mut r Run) attributes() map[string]string {
	r.mu.lock()
	defer {
		r.mu.unlock()
	}
	return r.attributes.clone()
}

// set_attribute sets a label on the run, such as its current phase, for
// filtering with workflow:list --attribute and viewing in workflow:show.
// Setting the same name again replaces the previous value:
//
//	run.set_attribute('phase', 'shipping')
//
// Changed attributes are persisted when the advance ends (whether it
// suspends, completes, or fails). Replaying the same assignments produces
// no extra write.
pub fn (mut r Run) set_attribute(name string, value string) {
	r.mu.lock()
	r.attributes[name] = value
	r.mu.unlock()
}

// now returns the time on the application's clock, which journal entries
// use, so a test can move it.
fn (r &Run) now() time.Time {
	return date.now(r.ctx)
}

// StepConfig configures retry and timeout behavior for step, Run.do and
// task:
//
//	receipt := workflow.step[Receipt](mut run, 'charge card', o.charge_card, tries: 5, timeout: 30 * time.second)!
@[params]
pub struct StepConfig {
pub:
	// tries is the maximum number of attempts, at least 1, defaulting to
	// 3.
	tries int = default_tries
	// backoff is the delay before each retry, in order, repeating the last
	// once the list runs out. The default is 10 seconds, then 1 minute.
	backoff []time.Duration = default_backoff
	// timeout caps how long a single attempt may run before its context is
	// cancelled and the attempt fails, or 0 for none.
	timeout time.Duration
}

// step executes work once and records its return value under name,
// which must be unique within the run. On later advances, step returns
// the recorded value without running work again:
//
//	receipt := workflow.step[Receipt](mut run, 'charge card', o.charge_card, tries: 5)!
//
// Values round-trip through JSON on every advance, including the first,
// so T must encode and decode cleanly with x.json2.
//
// Failed attempts retry up to three times by default (10 seconds, then 1
// minute apart, unless overridden by retry_after, retry_at, tries, or
// backoff). The run suspends between retries without holding a worker.
// Returning a fatal error or exhausting tries records a StepFailedError
// that is replayed on later advances so error-handling branches stay
// deterministic.
pub fn step[T](mut run Run, name string, work fn (ctx context.Context) !T, config StepConfig) !T {
	reached := run.reach(.step, name)!
	return run_step[T](mut run, name, reached, work, config)
}

// run_step runs a step that the run has reached, and decodes its value.
fn run_step[T](mut run Run, name string, reached Reached, work fn (ctx context.Context) !T, config StepConfig) !T {
	output := run.step(name, reached, fn [work] [T](ctx context.Context) !string {
		value := work(ctx)!
		return json2.encode(value)
	}, config)!
	return json2.decode[T](output) or {
		return run.end(.broken, error('the step `${name}` of the workflow ${run.workflow} recorded a value that doesn\'t decode as ${typeof[T]().name}: ${decode_message(err)}'))
	}
}

// do runs work once like step for a step that returns only an error:
//
//	run.do('send welcome email', o.send_welcome_email)!
pub fn (mut r Run) do(name string, work fn (ctx context.Context) !, config StepConfig) ! {
	reached := r.reach(.step, name)!
	r.step(name, reached, fn [work] (ctx context.Context) !string {
		work(ctx)!
		return 'null'
	}, config)!
}

// step runs a step that the run has reached, with what the journal holds
// for it, and returns its value, as JSON.
fn (mut r Run) step(name string, reached Reached, work fn (ctx context.Context) !string, config StepConfig) !string {
	tries_allowed := if config.tries < 1 { 1 } else { config.tries }
	mut tried := 0
	mut started_at := r.now()
	if reached.found {
		recorded := reached.entry
		match recorded.status {
			.completed {
				return if recorded.output == '' { 'null' } else { recorded.output }
			}
			.failed {
				return StepFailedError{
					step: name
					err:  recorded.error
				}
			}
			else {}
		}
		if recorded.wake_at > started_at {
			return r.suspend(recorded.wake_at)
		}
		tried = recorded.tries
		started_at = recorded.started_at
	}

	mut entry := Entry{
		kind:       .step
		name:       name
		status:     .completed
		tries:      tried + 1
		started_at: started_at
	}
	mut output := ''
	mut failure := ?IError(none)
	if replacement := r.replacements[name] {
		output = replacement
		entry.tries = tried
	} else {
		output = r.attempt(name, entry.tries, config.timeout, work) or {
			failure = err
			''
		}
	}
	if r.is_lost() {
		return lease_lost()
	}

	failed := failure or {
		entry.output = output
		entry.finished_at = r.now()
		r.record(entry)!
		return output
	}
	entry.error = failed.msg()
	if failed is FatalError || entry.tries >= tries_allowed {
		entry.status = .failed
		entry.finished_at = r.now()
		r.record(entry)!
		return StepFailedError{
			step: name
			err:  entry.error
		}
	}

	entry.status = .pending
	entry.wake_at = next_try(failed, config.backoff, entry.tries, r.now())
	r.record(entry)!
	if mut logger := r.logger {
		logger.warn(r.ctx, 'a workflow step failed and will be tried again', log.attr('step',
			name), log.attr('attempt', entry.tries), log.attr('error', failed.msg()))
	} else {
		log.from(r.ctx).in_package('laravel/workflow').warn(r.ctx, 'a workflow step failed and will be tried again', log.attr('step',
			name), log.attr('attempt', entry.tries), log.attr('error', failed.msg()))
	}
	return r.suspend(entry.wake_at)
}

// next_try returns when a step that failed its tries-th try with failure
// tries again: when retry_after or retry_at says, or else after its
// backoff, whose last wait repeats once the list runs out.
fn next_try(failure IError, backoff []time.Duration, tries int, now time.Time) time.Time {
	if failure is RetryError {
		if !is_zero(failure.at) {
			return failure.at
		}
		return now.add(failure.after)
	}
	if backoff.len == 0 {
		return now
	}
	i := if tries - 1 < backoff.len - 1 { tries - 1 } else { backoff.len - 1 }
	return now.add(backoff[i])
}

// Attempt describes the currently executing attempt of a workflow step,
// as current_step returns it.
pub struct Attempt {
pub:
	// key uniquely identifies this step within this run
	// ("<run ID>:<step name>") and stays identical across retries. Pass it
	// as an API idempotency key so retries after a crash do not duplicate
	// side effects.
	key string
	// step is the step's name.
	step string
	// number is the 1-based attempt number.
	number int
}

const attempt_key = 'laravel.workflow.attempt'

// current_step returns the Attempt of the running step, with a stable
// idempotency key:
//
//	fn (o Checkout) charge_card(ctx context.Context) !Receipt {
//		return payments.charge(ctx, o.order_id, workflow.current_step(ctx).key)
//	}
//
// current_step panics if ctx is not the context passed to a step function
// (for example, if called with the run inside handle).
pub fn current_step(ctx context.Context) Attempt {
	if v := ctx.value(attempt_key) {
		if v is Attempt {
			return v
		}
	}
	panic("workflow.current_step needs the ctx that a step's work receives, but ctx isn't one: call it inside the work of a step")
}

// StepResult is what one try of a step's work returned.
struct StepResult {
	output string
	err    string
	failed bool
	fatal  bool
	retry  RetryError
	is_retry bool
}

// attempt tries a step's work once, within its timeout, and returns its
// value as JSON. A panic in the work counts as a failed try.
fn (mut r Run) attempt(name string, number int, timeout time.Duration, work fn (ctx context.Context) !string) !string {
	mut ctx := log.with_entry(r.ctx, log.attr('step', name), log.attr('attempt', number))
	ctx = context.with_value(ctx, attempt_key, context.Any(Attempt{
		key:    '${r.id}:${name}'
		step:   name
		number: number
	}))
	mut cancellable, cancel := context.with_cancel(mut ctx)
	defer {
		cancel()
	}
	mut span := ?tracing.Span(none)
	if mut tracer := tracing.child(cancellable) {
		sctx, started := tracer.start(cancellable, 'step ' + name, .internal, time.now(), [
			tracing.Attr{'workflow.run', r.id},
			tracing.Attr{'workflow.name', r.workflow},
			tracing.Attr{'workflow.step', name},
			tracing.int_attr('workflow.attempt', number),
		])
		cancellable = sctx
		span = started
	}
	output := r.try_work(cancellable, cancel, timeout, work) or {
		if mut s := span {
			s.end(err)
		}
		return err
	}
	if mut s := span {
		s.end(none)
	}
	return output
}

// try_safely runs work and sends how it ended, counting a panic as a
// failed try.
fn try_safely(work fn (ctx context.Context) !string, ctx context.Context, done chan StepResult) {
	defer {
		if msg := recover() {
			done <- StepResult{
				err:    'the step panicked: ${msg}'
				failed: true
			}
		}
	}
	output := work(ctx) or {
		done <- StepResult{
			err:      err.msg()
			failed:   true
			fatal:    err is FatalError
			retry:    if err is RetryError { err } else { RetryError{} }
			is_retry: err is RetryError
		}
		return
	}
	done <- StepResult{
		output: output
	}
}

// try_work runs work in a thread of its own, and gives up on it once
// timeout has passed, when timeout isn't 0.
fn (mut r Run) try_work(cancellable context.Context, cancel context.CancelFn, timeout time.Duration, work fn (ctx context.Context) !string) !string {
	done := chan StepResult{cap: 1}
	spawn try_safely(work, cancellable, done)
	mut result := StepResult{}
	if timeout > 0 {
		began := time.now()
		select {
			got := <-done {
				result = got
			}
			timeout {
				cancel()
				return error('the step ran longer than its timeout of ${go_duration(timeout)}')
			}
		}
		// Work that gave up as its context ended at the timeout ran out of
		// time too.
		if result.failed && time.since(began) >= timeout {
			return error('the step ran longer than its timeout of ${go_duration(timeout)}')
		}
	} else {
		result = <-done
	}
	if !result.failed {
		return result.output
	}
	if result.fatal {
		return FatalError{
			message: result.err
		}
	}
	if result.is_retry {
		return result.retry
	}
	return error(result.err)
}

// go_duration writes d as Go's time.Duration writes itself, such as 30s,
// 1m0s or 1.5s.
fn go_duration(d time.Duration) string {
	if d == 0 {
		return '0s'
	}
	mut out := ''
	mut left := i64(d)
	if left < 0 {
		out = '-'
		left = -left
	}
	if left < i64(time.second) {
		if left < i64(time.microsecond) {
			return out + '${left}ns'
		}
		if left < i64(time.millisecond) {
			return out + trim_float(f64(left) / f64(time.microsecond)) + 'µs'
		}
		return out + trim_float(f64(left) / f64(time.millisecond)) + 'ms'
	}
	hours := left / i64(time.hour)
	left -= hours * i64(time.hour)
	minutes := left / i64(time.minute)
	left -= minutes * i64(time.minute)
	seconds := trim_float(f64(left) / f64(time.second)) + 's'
	if hours > 0 {
		return out + '${hours}h${minutes}m' + seconds
	}
	if minutes > 0 {
		return out + '${minutes}m' + seconds
	}
	return out + seconds
}

fn trim_float(f f64) string {
	s := '${f:.9f}'.trim_right('0')
	return s.trim_right('.')
}

// fatal marks a step failure as permanent so the step fails immediately
// without retrying, such as for a declined card:
//
//	return workflow.fatal(err)
pub fn fatal(err IError) IError {
	return FatalError{
		message: err.msg()
	}
}

// FatalError is a step failure that fatal marked permanent.
pub struct FatalError {
	Error
pub:
	message string
}

pub fn (e FatalError) msg() string {
	return e.message
}

// retry_after marks a step failure to schedule the step's next attempt
// after wait instead of the configured backoff, such as when honoring an
// API rate-limit header. The failed attempt still counts toward tries:
//
//	return workflow.retry_after(time.minute, error('the CRM is busy'))
pub fn retry_after(wait time.Duration, err IError) IError {
	return RetryError{
		message: err.msg()
		after:   wait
	}
}

// retry_at marks a step failure to schedule the step's next attempt at
// time at instead of the configured backoff. The failed attempt still
// counts toward tries.
pub fn retry_at(at time.Time, err IError) IError {
	return RetryError{
		message: err.msg()
		at:      at
	}
}

// RetryError is a step failure that retry_after or retry_at scheduled.
pub struct RetryError {
	Error
pub:
	message string
	at      time.Time
	after   time.Duration
}

pub fn (e RetryError) msg() string {
	return e.message
}

// StepFailedError reports that a step failed permanently after
// exhausting its tries or returning a fatal error. The step returns the
// same error on later replays so compensation logic runs
// deterministically:
//
//	flight := workflow.step[Flight](mut run, 'book flight', o.book_flight)!
//	run.do('book hotel', o.book_hotel) or {
//		if workflow.is_suspended(err) {
//			return err
//		}
//		run.do('cancel flight', o.cancel_flight(flight))!
//		return err
//	}
pub struct StepFailedError {
	Error
pub:
	// step is the name of the failed step.
	step string
	// err is the error message from the step's final attempt.
	err string
}

pub fn (e StepFailedError) msg() string {
	return 'the step `${e.step}` failed: ${e.err}'
}

// Task represents a concurrent step started with task. Call Task.wait to
// retrieve its result.
@[heap]
pub struct Task[T] {
mut:
	// owner is the run, under a name of its own, since V's C backend
	// mistypes a generic struct's field called run.
	owner     &Run = unsafe { nil }
	done      chan bool
	waited    bool
	value     T
	err       ?IError
	suspended bool
	mu        &sync.Mutex = sync.new_mutex()
}

// task starts a durable step in a thread of its own so multiple steps can
// execute concurrently. Call Task.wait to collect each result:
//
//	projects := workflow.task[int](mut run, 'count projects', o.count_projects)
//	teammates := workflow.task[int](mut run, 'count teammates', o.count_teammates)
//	p := projects.wait()!
//	t := teammates.wait()!
//
// If one concurrent step suspends for a retry, sibling tasks finish their
// current attempts first and keep their recorded results for the next
// advance. Wait for all tasks before calling an unnamed Run.sleep or
// new_token, because doing so while a task is outstanding fails the run.
// The Go port calls it Run.Go; go is a V keyword.
pub fn task[T](mut run Run, name string, work fn (ctx context.Context) !T, config StepConfig) &Task[T] {
	mut t := &Task[T]{
		owner: run
		done: chan bool{cap: 1}
	}
	// Reach the step before its thread starts, so a sibling that suspends
	// the run first doesn't stop it from running.
	reached := run.reach(.step, name) or {
		run.task_started()
		t.err = err
		t.suspended = err is Suspended
		t.done <- true
		return t
	}
	run.task_started()
	run.tasks.add(1)
	spawn run_task[T](mut run, mut t, name, reached, work, config)
	return t
}

// task_started counts a task that nothing has waited for yet. Generic
// functions call it, since V's C backend can't reach the run's fields
// through a task's pointer to it.
fn (mut r Run) task_started() {
	r.mu.lock()
	r.outstanding++
	r.mu.unlock()
}

// task_waited counts a task that something has waited for.
fn (mut r Run) task_waited() {
	r.mu.lock()
	r.outstanding--
	r.mu.unlock()
}

fn run_task[T](mut run Run, mut t Task[T], name string, reached Reached, work fn (ctx context.Context) !T, config StepConfig) {
	defer {
		run.tasks.done()
	}
	value := run_step[T](mut run, name, reached, work, config) or {
		t.mu.lock()
		t.err = err
		t.suspended = err is Suspended
		t.mu.unlock()
		t.done <- true
		return
	}
	t.mu.lock()
	t.value = value
	t.mu.unlock()
	t.done <- true
}

// wait blocks until the task's step completes and returns its value or
// its error. If the step suspended the run, wait returns a Suspended,
// which handle passes on.
pub fn (mut t Task[T]) wait() !T {
	t.mu.lock()
	waited := t.waited
	t.mu.unlock()
	if !waited {
		_ := <-t.done
		t.mu.lock()
		t.waited = true
		t.mu.unlock()
		mut owner := t.owner
		owner.task_waited()
	}
	t.mu.lock()
	defer {
		t.mu.unlock()
	}
	if t.suspended {
		return Suspended{}
	}
	if err := t.err {
		return err
	}
	return t.value
}

// SleepConfig names a sleep, for Run.sleep and Run.sleep_until.
@[params]
pub struct SleepConfig {
pub:
	// name is the sleep's journal name, which workflow:show displays in
	// place of an automatic number such as "sleep 2":
	//
	//	run.sleep(time.hour, name: 'trial grace period')!
	name string
}

// sleep suspends the run for d without holding a worker. Unnamed sleeps
// are numbered in the order reached; give one a name to keep it stable.
pub fn (mut r Run) sleep(d time.Duration, config SleepConfig) ! {
	r.sleep_to(fn [d] (now time.Time) time.Time {
		return now.add(d)
	}, config)!
}

// sleep_until suspends the run until t without holding a worker.
pub fn (mut r Run) sleep_until(t time.Time, config SleepConfig) ! {
	r.sleep_to(fn [t] (_ time.Time) time.Time {
		return t
	}, config)!
}

fn (mut r Run) sleep_to(until fn (now time.Time) time.Time, config SleepConfig) ! {
	mut name := config.name
	if name == '' {
		r.mu.lock()
		if r.outstanding > 0 {
			err := r.end_locked(.broken, error('the workflow ${r.workflow} sleeps without a name while a task is outstanding: name the sleep, as in run.sleep(d, name: \'..\'), or wait for the task first'))
			r.mu.unlock()
			return err
		}
		r.sleeps++
		name = 'sleep ${r.sleeps}'
		r.mu.unlock()
	}

	reached := r.reach(.sleep, name)!
	if reached.found && reached.entry.status == .completed {
		return
	}
	now := r.now()
	mut entry := Entry{
		kind:       .sleep
		name:       name
		status:     .pending
		started_at: now
		wake_at:    until(now)
	}
	if reached.found {
		entry.started_at = reached.entry.started_at
		entry.wake_at = reached.entry.wake_at
	} else {
		r.record(entry)!
	}
	if entry.wake_at > now {
		return r.suspend(entry.wake_at)
	}
	entry.status = .completed
	entry.finished_at = r.now()
	r.record(entry)!
}

// Waited is what wait_within or Inbox.next_within received: the value,
// and ok false when the wait timed out.
pub struct Waited[T] {
pub:
	value T
	ok    bool
}

// wait_for suspends the run until resume delivers a value for token,
// then returns that value:
//
//	decision := workflow.wait_for(mut run, decision(o.expense_id))!
//
// Each run can wait on a given token once. Reaching the wait claims the
// token, so the run owns it until it completes, fails, or is cancelled,
// and resume gives its values only to this run. If another unfinished run
// owns the token, the run fails with an error naming the owner. To keep
// the values resumed before the run reaches the wait, claim the token at
// the start with claim_token.
pub fn wait_for[T](mut run Run, t Token[T]) !T {
	got := receive[T](mut run, .wait, t.name, t.name, 1, false, 0)!
	if !got.ok {
		return run.end(.broken, error('the wait for `${t.name}` of the workflow ${run.workflow} has no timeout, but timed out: give it the timeout it had, with workflow.wait_within'))
	}
	return got.value
}

// wait_within waits for token like wait_for, timing out after timeout,
// with ok false when no resume arrives in time:
//
//	decided := workflow.wait_within(mut run, decision(o.expense_id), 3 * 24 * time.hour)!
pub fn wait_within[T](mut run Run, t Token[T], timeout time.Duration) !Waited[T] {
	return receive[T](mut run, .wait, t.name, t.name, 1, true, timeout)
}

// new_token generates a deterministic Token scoped to the run, useful
// when only resume_url or webhook_url needs the token:
//
//	decision := workflow.new_token[Decision](mut run)
//
// Generated tokens combine the run ID with a sequence number, so every
// replay produces the same tokens in the same order. Inserting a new wait
// ahead of an existing one shifts later numbers and invalidates URLs
// already sent out; use an explicit domain token when workflow code may
// change mid-flight. Calling new_token while a task is outstanding fails
// the run.
pub fn new_token[T](mut run Run) Token[T] {
	return Token[T]{
		name: run.next_token()
	}
}

// next_token returns the name of the run's next generated token.
fn (mut r Run) next_token() string {
	r.mu.lock()
	defer {
		r.mu.unlock()
	}
	if r.outstanding > 0 {
		r.end_locked(.broken, error('the workflow ${r.workflow} generates a token while a task is outstanding: wait for the task first'))
	}
	r.tokens++
	return '${r.id}.${r.tokens}'
}

// wait waits for the number-th value of the token, as JSON, and reports
// false once timeout has passed when timed is true.
fn (mut r Run) wait(kind Kind, name string, token string, number int, timed bool, timeout time.Duration) !Received {
	reached := r.reach(kind, name)!
	if reached.found && reached.entry.status == .completed {
		return Received{
			value: reached.entry.output
			ok:    reached.entry.output != ''
		}
	}
	now := r.now()
	mut entry := Entry{
		kind:       kind
		name:       name
		status:     .pending
		started_at: now
	}
	if timed {
		entry.wake_at = now.add(if timeout > 0 { timeout } else { 0 })
	}
	if reached.found {
		entry.started_at = reached.entry.started_at
		entry.wake_at = reached.entry.wake_at
	} else {
		r.record(entry)!
	}

	got := r.store.wait(r.ctx, r.id, r.lease, token, number) or {
		if err is TokenOwnedError {
			return r.end(.broken, error('the workflow ${r.workflow} waits for the token `${token}`, which the unfinished run ${err.owner} owns: give each run its own token, such as one with the record\'s ID'))
		}
		return r.store_error(err)
	}
	if !got.ok {
		if is_zero(entry.wake_at) || entry.wake_at > r.now() {
			return r.suspend(entry.wake_at)
		}
		r.store.stop_waiting(r.ctx, r.id, r.lease, token) or { return r.store_error(err) }
	}
	entry.status = .completed
	entry.output = got.value
	entry.finished_at = r.now()
	r.record(entry)!
	return got
}

// receive waits as wait does, and decodes the value as T.
fn receive[T](mut run Run, kind Kind, name string, token string, number int, timed bool, timeout time.Duration) !Waited[T] {
	got := run.wait(kind, name, token, number, timed, timeout)!
	if !got.ok {
		return Waited[T]{}
	}
	value := json2.decode[T](got.value) or {
		return error('the value resumed for the token `${token}` of the workflow ${run.workflow} doesn\'t decode as ${typeof[T]().name}: ${decode_message(err)}')
	}
	return Waited[T]{
		value: value
		ok:    true
	}
}

// Inbox receives an ordered stream of values delivered to a Token by
// resume. Open one with inbox and read values with Inbox.next or
// Inbox.next_within.
@[heap]
pub struct Inbox[T] {
mut:
	owner &Run = unsafe { nil }
	token Token[T]
	// reads counts the reads, and received those that returned a value
	// rather than timing out.
	reads    int
	received int
}

// inbox opens a multi-value Inbox for token to receive repeated signals
// such as votes, replies, or webhook events sent with resume:
//
//	mut votes := workflow.inbox(mut run, votes(o.expense_id))
//	for {
//		vote := votes.next_within(5 * 24 * time.hour)!
//		if !vote.ok {
//			return Outcome.expired
//		}
//		// ...
//	}
//
// The first read claims the token for the run, as wait_for does, and the
// inbox then returns every value sent to the token in order, including
// values that arrive while the run is busy with a step. To keep values
// sent before the first read, claim the token at the start with
// claim_token. A run may read an inbox at most 1,000 times.
pub fn inbox[T](mut run Run, t Token[T]) &Inbox[T] {
	return &Inbox[T]{
		owner: run
		token: t
	}
}

// next suspends the run until the inbox's next value arrives and returns
// it. Each read is recorded in the journal under "<token> #<read>", such
// as "expenses.7.votes #2".
pub fn (mut i Inbox[T]) next() !T {
	name, number := i.next_read()
	mut reader := i.owner
	got := receive[T](mut reader, .inbox, name, i.token.name, number, false, 0)!
	if !got.ok {
		return reader.end(.broken, error('the inbox read `${name}` of the workflow ${reader.workflow} has no timeout, but timed out: give it the timeout it had, with next_within'))
	}
	return got.value
}

// next_within waits up to timeout for the inbox's next value, with ok
// false if no value arrives in time. A value that arrives after a timeout
// is delivered to the next read.
pub fn (mut i Inbox[T]) next_within(timeout time.Duration) !Waited[T] {
	name, number := i.next_read()
	mut reader := i.owner
	return receive[T](mut reader, .inbox, name, i.token.name, number, true, timeout)
}

// next_read returns the journal name of the next read, and the number of
// the token's value it reads.
fn (mut i Inbox[T]) next_read() (string, int) {
	mut r := i.owner
	reads, received := r.inbox_read(i.token.name, i.reads, i.received)
	i.reads = reads
	i.received = received
	return read_name(i.token.name, i.reads), i.received + 1
}

// inbox_read counts the read after the reads an inbox for token made, of
// which received returned a value, and returns the counts that read makes.
fn (mut r Run) inbox_read(token string, reads int, received int) (int, int) {
	r.mu.lock()
	defer {
		r.mu.unlock()
	}
	mut got := received
	if reads > 0 {
		if previous := r.journal[entry_key(.inbox, read_name(token, reads))] {
			if previous.status == .completed && previous.output != '' {
				got++
			}
		}
	}
	if reads + 1 > inbox_reads {
		r.end_locked(.broken, error('the workflow ${r.workflow} reads the inbox `${token}` more than ${inbox_reads} times: hand a long conversation to a new run'))
	}
	return reads + 1, got
}

// read_name is the journal name of an inbox's read-th read.
fn read_name(token string, read int) string {
	return '${token} #${read}'
}

// Reached is what the journal holds for an operation the run reached.
struct Reached {
	entry Entry
	found bool
}

// reach checks an operation's name and returns what the journal holds
// for it. It fails the run when the name was already used. Once the run
// has suspended or its advance must end, no operation starts: reach
// returns a Suspended.
fn (mut r Run) reach(kind Kind, name string) !Reached {
	r.mu.lock()
	if r.ending.kind != .none || r.suspended {
		r.mu.unlock()
		return Suspended{}
	}
	key := entry_key(kind, name)
	if r.reached[key] {
		what := match kind {
			.step { 'the step `${name}` runs twice: give each step its own name' }
			.sleep { 'the sleep `${name}` is reached twice: give each sleep its own name' }
			.wait { 'the token `${name}` is waited for twice: give each wait its own token' }
			.inbox { 'the inbox read `${name}` is reached twice: read each token\'s inbox once' }
		}
		err := r.end_locked(.broken, error('the workflow ${r.workflow} ${what}'))
		r.mu.unlock()
		return err
	}
	r.reached[key] = true
	entry := r.journal[key] or {
		r.mu.unlock()
		return Reached{}
	}
	r.mu.unlock()
	return Reached{
		entry: entry
		found: true
	}
}

// record saves an entry. It ends the advance when the store fails or the
// advance lost its lease.
fn (mut r Run) record(entry Entry) ! {
	r.store.record(r.ctx, r.id, r.lease, entry) or { return r.store_error(err) }
	r.mu.lock()
	r.journal[entry_key(entry.kind, entry.name)] = entry
	r.mu.unlock()
}

// suspend suspends the run until wake_at, or until a resume when it's
// the zero time, and returns the Suspended that ends handle.
fn (mut r Run) suspend(wake_at time.Time) IError {
	r.mu.lock()
	r.suspended = true
	if !is_zero(wake_at) && (is_zero(r.wake_at) || wake_at < r.wake_at) {
		r.wake_at = wake_at
	}
	r.mu.unlock()
	return Suspended{}
}

// store_error ends the advance for an error from a store write: as lost
// when the advance lost its lease, and as store_failed otherwise.
fn (mut r Run) store_error(err IError) IError {
	if err is LeaseLostError {
		return r.end(.lost, lease_lost())
	}
	return r.end(.store_failed, err)
}

// end ends the advance as kind says, unless it already ends, and returns
// err for handle to see.
fn (mut r Run) end(kind EndingKind, err IError) IError {
	r.mu.lock()
	defer {
		r.mu.unlock()
	}
	return r.end_locked(kind, err)
}

fn (mut r Run) end_locked(kind EndingKind, err IError) IError {
	if r.ending.kind == .none {
		r.ending = Ending{
			kind: kind
			err:  err.msg()
		}
	}
	return err
}

fn (mut r Run) is_lost() bool {
	r.mu.lock()
	defer {
		r.mu.unlock()
	}
	return r.ending.kind == .lost
}
