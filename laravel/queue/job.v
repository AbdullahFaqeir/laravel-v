// Module queue runs jobs in the background, after the Go port's queue
// package: a job is a struct with a handle(ctx) ! method, which the
// application lists in Options.jobs with queue.job[T](), dispatches with
// queue.dispatch, and a worker (`v run . queue:work`) runs.
module queue

import context
import time
import laravel.str
import laravel.tracing

// new_id returns a new job ID, a UUIDv7.
pub fn new_id() string {
	return str.uuid7()
}

// Options are a job's queue settings, which its job_options method
// returns:
//
//	fn (j ProcessPodcast) job_options() queue.Options {
//		return queue.Options{tries: 3, backoff: [10 * time.second, time.minute]}
//	}
pub struct Options {
pub:
	// queue is the queue the job goes to when the dispatch names none.
	queue string
	// tries is how many times a worker runs the job before it fails for
	// good: 1 when it's zero. A job with retry_for retries until then.
	tries int
	// backoff is how long the job waits before each retry: the first wait,
	// the second, and the last for the rest. None waits nothing.
	backoff []time.Duration
	// timeout is how long one attempt may run before its context is
	// cancelled: 60 seconds when it's zero.
	timeout time.Duration
	// retry_for keeps retrying the job until this long after its dispatch,
	// in place of tries.
	retry_for time.Duration
	// max_errors fails the job for good after this many attempts end in an
	// error, while tries counts releases too.
	max_errors int
	// debounce_for runs only the last of the job's dispatches within this
	// long of each other.
	debounce_for time.Duration
	// max_wait runs a debounced job at the latest this long after its
	// first dispatch.
	max_wait time.Duration
	// fail_when_missing_models fails a job whose models are gone, which is
	// otherwise deleted quietly.
	fail_when_missing_models bool
	// unique_for is how long a Unique job's lock lasts at most: until the
	// job ends when it's zero.
	unique_for time.Duration
	// unique_until_processing gives back a Unique job's lock as the job
	// starts to run, so another may be queued while it runs.
	unique_until_processing bool
	// unique_via names the cache store that keeps a Unique job's lock: the
	// queue's cache when it's empty.
	unique_via string
}

const default_timeout = 60 * time.second

const payload_version = 1

fn (o Options) tries() int {
	return if o.tries > 1 { o.tries } else { 1 }
}

fn (o Options) timeout() time.Duration {
	return if o.timeout > 0 { o.timeout } else { default_timeout }
}

fn (o Options) backoff(attempt int) time.Duration {
	if o.backoff.len == 0 {
		return 0
	}
	mut i := attempt - 1
	if i < 0 {
		i = 0
	}
	if i > o.backoff.len - 1 {
		i = o.backoff.len - 1
	}
	return o.backoff[i]
}

// Middleware wraps a job's handle, such as to limit how often it runs. A
// job's middleware method returns its middleware, the first outermost.
pub type Middleware = fn (ctx context.Context, next fn (ctx context.Context) !) !

// ShouldQueue is a queued listener's job that may decide not to be
// queued, as Laravel's shouldQueue: when should_queue returns false, the
// listener queues nothing.
pub interface ShouldQueue {
	should_queue() bool
}

// Named is a job that names itself: the name its payloads carry, so a
// renamed type can keep reading the jobs queued under its old name.
pub interface Named {
	job_name() string
}

// WithOptions is a job with queue settings of its own.
pub interface WithOptions {
	job_options() Options
}

// Failing is a job with a failed method, which a worker calls once the
// job fails for good.
pub interface Failing {
	failed(ctx context.Context, err IError) !
}

// WithMiddleware is a job with middleware around its handle.
pub interface WithMiddleware {
	middleware() []Middleware
}

// Handler is a job: its handle method runs it.
pub interface Handler {
	handle(ctx context.Context) !
}

// BatchThen is a callback a batch calls once all of its jobs succeeded,
// as Laravel's then: give it to PendingBatch.then with queue.callback.
pub interface BatchThen {
	then(ctx context.Context, batch &Batch) !
}

// BatchCatch is a callback a batch calls when its first job fails, and a
// chain calls when one of its jobs fails for good, with the error; a
// chain's callback gets no batch.
pub interface BatchCatch {
	catch(ctx context.Context, batch ?&Batch, err IError) !
}

// BatchFinally is a callback a batch calls once all of its jobs ended,
// whether they succeeded or failed.
pub interface BatchFinally {
	finally(ctx context.Context, batch &Batch) !
}

// Debounced is a debounced job that says which of its dispatches replace
// each other, such as those of one user.
pub interface Debounced {
	debounce_id() string
}

// Definition is a job type the application knows, which queue.job[T]()
// makes for Options.jobs.
pub struct Definition {
pub:
	// name is the name the job's payloads carry: its type's name with its
	// module, such as jobs.ProcessPodcast, or what its job_name returns.
	name string
	// type_name is V's name of the type.
	type_name string
mut:
	// decode reads a job back; with restore, it reads its models' rows
	// again through ctx.
	decode      fn (ctx context.Context, data string, restore bool) !Decoded = unsafe { nil }
	has_options bool
	problem     string
	// models are its fields marked @[laravel.queue.Model].
	models         []ModelField
	model_problems []string
	// A callback has then, catch or finally methods in place of handle.
	callback                 bool
	fail_when_missing_models bool
}

// Decoded is a job read back from its payload, ready to run.
struct Decoded {
	handle     fn (ctx context.Context) ! = unsafe { nil }
	failed     fn (ctx context.Context, err IError) ! = unsafe { nil }
	then       fn (ctx context.Context, batch &Batch) ! = unsafe { nil }
	catch      fn (ctx context.Context, batch ?&Batch, err IError) ! = unsafe { nil }
	finally    fn (ctx context.Context, batch &Batch) ! = unsafe { nil }
	options    Options
	middleware []Middleware
}

// job defines a job type for Options.jobs: a struct with a method
// handle(ctx context.Context) !, whose fields json2 can read back from what
// jsontext writes. A job may also have job_name, job_options, failed,
// middleware and debounce_id methods.
//
// A batch's or a chain's callback is listed the same way: a struct with
// then, catch or finally methods (BatchThen, BatchCatch, BatchFinally) in
// place of handle.
pub fn job[T]() Definition {
	sample := zero[T]()
	mut name := typeof[T]().name
	$if T is Named {
		name = sample.job_name()
	}
	mut problem := ''
	if name == '' {
		problem = 'the job ${typeof[T]().name} has an empty job_name'
	}
	mut has_options := false
	$if T is WithOptions {
		has_options = true
		options := sample.job_options()
		if options.debounce_for > 0 && options.max_wait > 0 && options.max_wait < options.debounce_for {
			problem = 'the job ${typeof[T]().name} waits at most ${options.max_wait}, less than it debounces for'
		}
	}
	mut handles := false
	$if T is Handler {
		handles = true
	}
	mut calls_back := false
	$if T is BatchThen {
		calls_back = true
	}
	$if T is BatchCatch {
		calls_back = true
	}
	$if T is BatchFinally {
		calls_back = true
	}
	if problem == '' && !handles && !calls_back {
		problem = "${typeof[T]().name} isn't a job or a callback: give it a method handle(ctx context.Context) !"
	} else if problem == '' && handles && calls_back {
		problem = '${typeof[T]().name} is a job and a callback: give its then, catch or finally to a type of its own'
	}
	models, model_problems := model_fields[T]()
	return Definition{
		name:                     name
		type_name:                typeof[T]().name
		decode:                   decode_job[T]
		has_options:              has_options
		problem:                  problem
		models:                   models
		model_problems:           model_problems
		callback:                 calls_back && !handles
		fail_when_missing_models: options_of(sample).fail_when_missing_models
	}
}

fn zero[T]() T {
	return []T{len: 1}[0]
}

fn decode_job[T](ctx context.Context, data string, restore bool) !Decoded {
	job := decode_with_models[T](ctx, data, restore)!
	return decoded_of[T](job)
}

fn decoded_of[T](job T) Decoded {
	mut d := Decoded{
		options: options_of(job)
	}
	$if T is Handler {
		d = Decoded{
			...d
			handle: fn [job] [T](ctx context.Context) ! {
				job.handle(ctx)!
			}
		}
	}
	$if T is BatchThen {
		d = Decoded{
			...d
			then: fn [job] [T](ctx context.Context, batch &Batch) ! {
				job.then(ctx, batch)!
			}
		}
	}
	$if T is BatchCatch {
		d = Decoded{
			...d
			catch: fn [job] [T](ctx context.Context, batch ?&Batch, err IError) ! {
				job.catch(ctx, batch, err)!
			}
		}
	}
	$if T is BatchFinally {
		d = Decoded{
			...d
			finally: fn [job] [T](ctx context.Context, batch &Batch) ! {
				job.finally(ctx, batch)!
			}
		}
	}
	$if T is Failing {
		d = Decoded{
			...d
			failed: fn [job] [T](ctx context.Context, err IError) ! {
				job.failed(ctx, err)!
			}
		}
	}
	$if T is WithMiddleware {
		d = Decoded{
			...d
			middleware: job.middleware()
		}
	}
	return d
}

fn options_of[T](job T) Options {
	$if T is WithOptions {
		return job.job_options()
	}
	return Options{}
}

// unique_key_of is the key of a Unique job's lock, and empty for a job
// that isn't unique.
fn unique_key_of[T](name string, job T) string {
	$if T is Unique {
		return unique_key(name, job.unique_id())
	}
	return ''
}

fn debounce_id_of[T](name string, job T) string {
	$if T is Debounced {
		return job.debounce_id()
	}
	return name
}

// encode_job writes a job's fields as JSON.
fn encode_job[T](job T) !string {
	return encode_with_models(job)
}

// release ends a job's attempt and puts it back on its queue, to run again
// after delay: return queue.release(time.minute) from handle.
pub fn release(delay time.Duration) IError {
	return Released{
		delay: if delay > 0 { delay } else { 0 }
	}
}

// delete ends a job without running it again or calling it failed.
pub fn delete() IError {
	return Deleted{}
}

// fail fails a job for good, without the retries it has left.
pub fn fail(err IError) IError {
	return FailedForGood{
		cause: err
	}
}

// fail_with fails a job for good with a message.
pub fn fail_with(message string) IError {
	return FailedForGood{
		cause: error(message)
	}
}

struct Released {
	Error
	delay time.Duration
}

fn (r Released) msg() string {
	return 'queue: the job released itself for ${duration_text(r.delay)}'
}

struct Deleted {
	Error
}

fn (d Deleted) msg() string {
	return 'queue: the job deleted itself'
}

struct FailedForGood {
	Error
	cause IError
}

fn (f FailedForGood) msg() string {
	return f.cause.msg()
}

// unwrap is the error's cause.
fn (f FailedForGood) unwrap() IError {
	return f.cause
}

// TimeoutError is a job's attempt that ran past its timeout.
pub struct TimeoutError {
	Error
pub:
	timeout time.Duration
}

pub fn (e TimeoutError) msg() string {
	return 'queue: the job ran longer than its ${duration_text(e.timeout)} timeout'
}

// PanicError is a job that panicked.
pub struct PanicError {
	Error
pub:
	value string
}

pub fn (e PanicError) msg() string {
	return 'queue: the job panicked: ${e.value}'
}

// UndecodableError is a job whose fields couldn't be read back from its
// payload, such as after its type changed.
pub struct UndecodableError {
	Error
pub:
	job   string
	cause IError
}

pub fn (e UndecodableError) msg() string {
	return "queue: the job ${e.job} couldn't be read back: ${e.cause.msg()}"
}

// unwrap is the error's cause.
pub fn (e UndecodableError) unwrap() IError {
	return e.cause
}

// FailedWithoutError fails a job that failed without an error of its own.
pub struct FailedWithoutError {
	Error
}

pub fn (e FailedWithoutError) msg() string {
	return 'queue: the job failed'
}

// trace_summary describes the failure for the job's span.
pub fn (e FailedWithoutError) trace_summary() tracing.TraceSummary {
	return tracing.TraceSummary{'_OTHER', 'the job failed'}
}

// trace_summary is JSON error: the decoder's message can quote the job's
// payload, such as a map's keys, as the Go port's isJSON.
pub fn (e UndecodableError) trace_summary() tracing.TraceSummary {
	return tracing.TraceSummary{'json', 'JSON error'}
}

// UnknownJobError is a payload whose job no type is named.
pub struct UnknownJobError {
	Error
pub:
	job string
}

pub fn (e UnknownJobError) msg() string {
	return 'queue: no job type is named ${e.job}: list it in laravel.Options.jobs, or give the renamed type a job_name method that returns its old name'
}

// duration_text writes a duration as Go's Duration.String does, such as
// 1m30s or 1.5s.
fn duration_text(d time.Duration) string {
	if d == 0 {
		return '0s'
	}
	mut n := i64(d)
	neg := n < 0
	if neg {
		n = -n
	}
	mut out := ''
	if n < i64(time.second) {
		out = if n < i64(time.microsecond) {
			'${n}ns'
		} else if n < i64(time.millisecond) {
			fraction(n, i64(time.microsecond)) + 'µs'
		} else {
			fraction(n, i64(time.millisecond)) + 'ms'
		}
	} else {
		hours := n / i64(time.hour)
		minutes := (n % i64(time.hour)) / i64(time.minute)
		seconds := fraction(n % i64(time.minute), i64(time.second)) + 's'
		if hours > 0 {
			out = '${hours}h${minutes}m${seconds}'
		} else if minutes > 0 {
			out = '${minutes}m${seconds}'
		} else {
			out = seconds
		}
	}
	return if neg { '-' + out } else { out }
}

fn fraction(n i64, unit i64) string {
	whole := n / unit
	rest := n % unit
	if rest == 0 {
		return whole.str()
	}
	mut digits := '${rest:019}'
	width := unit.str().len - 1
	digits = digits[digits.len - width..].trim_right('0')
	return '${whole}.${digits}'
}
