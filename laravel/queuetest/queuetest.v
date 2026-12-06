// Module queuetest replaces an application's queue connections with a
// Fake that records the jobs it dispatches, after the Go port's queuetest:
//
//	fn test_uploading_a_podcast() {
//		client := laraveltest.new(bootstrap.options())
//		pushed := queuetest.new(client.context())
//
//		client.post('/podcasts', {'title': 'Laravel News'}).assert_redirect('/podcasts')
//
//		pushed.assert_pushed_matching(fn (job queuetest.Job[jobs.ProcessPodcast]) bool {
//			return job.job.title == 'Laravel News'
//		})
//	}
//
// A failed assertion panics with its message, which fails the test.
module queuetest

import context
import json2
import sync
import time
import laravel.queue

// Fake records the jobs an application dispatches in place of queueing
// them. new makes and installs one.
@[heap]
pub struct Fake {
	only   []string
	except []string
mut:
	mu      &sync.Mutex = sync.new_mutex()
	jobs    []queue.Pushed
	batched []queue.Batched
}

// Options say which jobs a fake records, by their job names: see name_of.
@[params]
pub struct Options {
pub:
	// only records just these jobs; the others are queued as usual.
	only []string
	// except queues these jobs as usual, and records the rest.
	except []string
}

// name_of names a job type for Options, as its payloads name it:
//
//	queuetest.new(ctx, only: [queuetest.name_of[ProcessPodcast]()])
pub fn name_of[T]() string {
	return queue.job[T]().name
}

// new installs a fake on the application that ctx carries, such as a test
// client's context, and returns it. It panics when ctx carries no
// application, or the application has a fake already.
pub fn new(ctx context.Context, opts Options) &Fake {
	q := queue.queue_from(ctx) or {
		panic('queuetest: new needs the context of an application, such as client.context()')
	}
	mut f := &Fake{
		only:   opts.only.clone()
		except: opts.except.clone()
	}
	if !q.fake(queue.Recorder(f)) {
		panic('queuetest: the application already has a queue fake; keep the fake that new returned the first time, and assert on it')
	}
	return f
}

pub fn (f &Fake) records(name string) bool {
	return (f.only.len == 0 || name in f.only) && name !in f.except
}

pub fn (mut f Fake) record_batch(batch queue.Batched) {
	mut m := f.mu
	m.lock()
	f.batched << batch
	m.unlock()
}

// batches returns the recorded batches, in the order they were
// dispatched.
pub fn (f &Fake) batches() []queue.Batched {
	mut m := f.mu
	m.lock()
	defer {
		m.unlock()
	}
	return f.batched.clone()
}

// assert_batched fails unless a recorded batch matches.
pub fn (f &Fake) assert_batched(matches fn (queue.Batched) bool) {
	all := f.batches()
	for b in all {
		if matches(b) {
			return
		}
	}
	panic('queuetest: expected a batch that matches, but none of the ${all.len} dispatched matches')
}

// assert_batch_count fails unless n batches were dispatched.
pub fn (f &Fake) assert_batch_count(n int) {
	count := f.batches().len
	if count != n {
		panic('queuetest: expected ${n} batches to be dispatched, but ${count} were')
	}
}

// assert_nothing_batched fails when a batch was dispatched.
pub fn (f &Fake) assert_nothing_batched() {
	count := f.batches().len
	if count > 0 {
		panic('queuetest: expected no batches to be dispatched, but ${count} were')
	}
}

// assert_chained fails unless a T was dispatched with a chain of the jobs
// named, in order: assert_chained[ProcessPodcast](queuetest.name_of[OptimizePodcast]()).
pub fn (f &Fake) assert_chained[T](next ...string) {
	pushed := f.pushed[T]()
	for job in pushed {
		if job.chain == next {
			return
		}
	}
	if pushed.len == 0 {
		panic("queuetest: expected a ${name_of[T]()} to be dispatched, but it wasn't. Dispatched: ${f.names()}")
	}
	panic('queuetest: expected a ${name_of[T]()} with the chain ${next}, but it was dispatched with ${pushed[0].chain}')
}

// assert_pushed_without_chain fails unless a T was dispatched without a
// chain.
pub fn (f &Fake) assert_pushed_without_chain[T]() {
	pushed := f.pushed[T]()
	if pushed.len == 0 {
		panic("queuetest: expected a ${name_of[T]()} to be dispatched, but it wasn't. Dispatched: ${f.names()}")
	}
	for job in pushed {
		if job.chain.len == 0 {
			return
		}
	}
	panic('queuetest: expected a ${name_of[T]()} without a chain, but it was dispatched with ${pushed[0].chain}')
}

pub fn (mut f Fake) record(job queue.Pushed) {
	f.mu.lock()
	f.jobs << job
	f.mu.unlock()
}

fn (f &Fake) recorded() []queue.Pushed {
	mut m := f.mu
	m.lock()
	defer {
		m.unlock()
	}
	return f.jobs.clone()
}

// Job is a recorded job of type T, read back from what it would have
// queued, and where and when it would have gone.
pub struct Job[T] {
pub:
	job        T
	id         string
	connection string
	queue      string
	delay      time.Duration
	// chain names the jobs of the rest of its chain ('batch' for a batch
	// in it), and batch is its batch's ID.
	chain []string
	batch string
}

// pushed returns the recorded jobs of type T, in the order they were
// dispatched.
pub fn (f &Fake) pushed[T]() []Job[T] {
	name := name_of[T]()
	mut out := []Job[T]{}
	for p in f.recorded() {
		if p.job != name {
			continue
		}
		job := if p.value != unsafe { nil } {
			unsafe { *(&T(p.value)) }
		} else {
			json2.decode[T](p.data) or {
				panic('queuetest: the job ${name} couldn\'t be read back: ${err.msg()}')
			}
		}
		out << Job[T]{
			job:        job
			id:         p.id
			connection: p.connection
			queue:      p.queue
			delay:      p.delay
			chain:      p.chain.map(if it.job == '' { 'batch' } else { it.job })
			batch:      p.batch
		}
	}
	return out
}

// assert_pushed fails unless a job of type T was dispatched.
pub fn (f &Fake) assert_pushed[T]() {
	if f.pushed[T]().len == 0 {
		panic("queuetest: expected a ${name_of[T]()} to be dispatched, but it wasn't. Dispatched: ${f.names()}")
	}
}

// assert_pushed_matching fails unless a dispatched job of type T matches.
pub fn (f &Fake) assert_pushed_matching[T](matches fn (Job[T]) bool) {
	pushed := f.pushed[T]()
	if pushed.any(matches(it)) {
		return
	}
	if pushed.len > 0 {
		panic('queuetest: expected a ${name_of[T]()} that matches, but none of the ${pushed.len} dispatched matches')
	}
	panic("queuetest: expected a ${name_of[T]()} to be dispatched, but it wasn't. Dispatched: ${f.names()}")
}

// assert_pushed_times fails unless jobs of type T were dispatched exactly
// times times.
pub fn (f &Fake) assert_pushed_times[T](times int) {
	n := f.pushed[T]().len
	if n != times {
		panic('queuetest: expected ${name_of[T]()} to be dispatched ${times} times, but it was dispatched ${n}')
	}
}

// assert_not_pushed fails when a job of type T was dispatched.
pub fn (f &Fake) assert_not_pushed[T]() {
	n := f.pushed[T]().len
	if n > 0 {
		panic('queuetest: expected no ${name_of[T]()} to be dispatched, but ${n} were')
	}
}

// assert_not_pushed_matching fails when a dispatched job of type T
// matches.
pub fn (f &Fake) assert_not_pushed_matching[T](matches fn (Job[T]) bool) {
	n := f.pushed[T]().filter(matches(it)).len
	if n > 0 {
		panic('queuetest: expected no ${name_of[T]()} to be dispatched, but ${n} were')
	}
}

// assert_nothing_pushed fails when any job was dispatched.
pub fn (f &Fake) assert_nothing_pushed() {
	if f.recorded().len > 0 {
		panic('queuetest: expected no jobs to be dispatched. Dispatched: ${f.names()}')
	}
}

fn (f &Fake) names() string {
	pushed := f.recorded()
	if pushed.len == 0 {
		return 'nothing'
	}
	return '[' + pushed.map(it.job).join(' ') + ']'
}

// Result is how a job's attempt ended, for assertions.
pub struct Result {
	queue.Attempted
}

// attempt runs a job once, as a worker's first attempt, or attempt
// number, without queueing it, and returns how it ended.
pub fn attempt[T](ctx context.Context, job T, number int) Result {
	q := queue.queue_from(ctx) or {
		panic('queuetest: attempt needs the context of an application, such as client.context()')
	}
	return Result{q.try_job[T](ctx, job, number)}
}

// attempt_in_batch is attempt for a job of a batch, so it may add jobs to
// its batch or cancel it, as the Go port's InBatch option.
pub fn attempt_in_batch[T](ctx context.Context, job T, number int) Result {
	q := queue.queue_from(ctx) or {
		panic('queuetest: attempt needs the context of an application, such as client.context()')
	}
	return Result{q.try_job_in[T](ctx, job, number, 'queuetest-batch')}
}

// assert_chained fails unless the job added jobs of these names to its
// chain, in order.
pub fn (r Result) assert_chained(next ...string) Result {
	if r.chained != next {
		panic('queuetest: expected the job to chain ${next}, but it chained ${r.chained}')
	}
	return r
}

// assert_batch_cancelled fails unless the job cancelled its batch.
pub fn (r Result) assert_batch_cancelled() Result {
	if !r.cancelled_batch {
		panic("queuetest: expected the job to cancel its batch, but it didn't")
	}
	return r
}

fn (r Result) expect(outcome queue.Outcome) {
	if r.outcome != outcome {
		detail := if err := r.err { ': ' + err.msg() } else { '' }
		panic('queuetest: expected the job to have ${outcome}, but it ${r.outcome}${detail}')
	}
}

pub fn (r Result) assert_succeeded() Result {
	r.expect(.succeeded)
	return r
}

pub fn (r Result) assert_released() Result {
	r.expect(.released)
	return r
}

pub fn (r Result) assert_released_after(d time.Duration) Result {
	r.expect(.released)
	if r.delay != d {
		panic('queuetest: expected the job to be released for ${d}, but it was released for ${r.delay}')
	}
	return r
}

pub fn (r Result) assert_deleted() Result {
	r.expect(.deleted)
	return r
}

pub fn (r Result) assert_failed() Result {
	r.expect(.failed)
	return r
}

// assert_failed_with fails unless the job failed with this message.
pub fn (r Result) assert_failed_with(message string) Result {
	r.expect(.failed)
	got := if err := r.err { err.msg() } else { '' }
	if got != message {
		panic('queuetest: expected the job to fail with ${message}, but it failed with ${got}')
	}
	return r
}
