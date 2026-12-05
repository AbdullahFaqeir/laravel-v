module queue

import context
import time

// lease is how long a reserved job stays reserved without a heartbeat
// before another worker may take it.
pub const lease = 60 * time.second

// heartbeat is how often a worker renews the reservation of the job it
// runs.
pub const heartbeat = 15 * time.second

// Driver keeps a connection's queued jobs: the database driver, or one of
// a package's or the application's own.
pub interface Driver {
mut:
	// push queues a payload, to become available after a delay.
	push(ctx context.Context, name string, payload string, after time.Duration) !
	// reserve takes the next available job from the first of the queues
	// that has one, or returns false when none has.
	reserve(ctx context.Context, queues []string) !(Reserved, bool)
	// clear deletes a queue's jobs and returns how many it deleted.
	clear(ctx context.Context, name string) !i64
}

// BulkPusher is a driver that queues many payloads at once.
pub interface BulkPusher {
mut:
	push_bulk(ctx context.Context, name string, payloads []string) !
}

// Sizer is a driver that counts a queue's jobs.
pub interface Sizer {
mut:
	sizes(ctx context.Context, name string) !Sizes
}

// Sizes counts a queue's jobs.
pub struct Sizes {
pub:
	pending        i64
	delayed        i64
	reserved       i64
	oldest_pending ?time.Time
}

// total is every job on the queue.
pub fn (s Sizes) total() i64 {
	return s.pending + s.delayed + s.reserved
}

// Reserved is a job a worker took from its queue.
pub interface Reserved {
	queue() string
	payload() string
	attempts() int
mut:
	// renew keeps the reservation, and reports false when another worker
	// took the job over.
	renew(ctx context.Context) !bool
	// delete removes the job, and reports false when the reservation was
	// lost.
	delete(ctx context.Context) !bool
	// release puts the job back, available after a delay.
	release(ctx context.Context, after time.Duration) !bool
}

// Failer is a reserved job whose driver keeps failed jobs itself.
pub interface Failer {
mut:
	fail(ctx context.Context, err IError) !bool
}

// NoJob is what reserve returns with false.
pub struct NoJob {}

pub fn (n NoJob) queue() string {
	return ''
}

pub fn (n NoJob) payload() string {
	return ''
}

pub fn (n NoJob) attempts() int {
	return 0
}

pub fn (mut n NoJob) renew(_ context.Context) !bool {
	return false
}

pub fn (mut n NoJob) delete(_ context.Context) !bool {
	return false
}

pub fn (mut n NoJob) release(_ context.Context, _ time.Duration) !bool {
	return false
}

// no_job returns a driver's answer when no job is available.
pub fn no_job() (Reserved, bool) {
	return Reserved(NoJob{}), false
}

// remove deletes a settled job, or fails it with a driver that keeps
// failed jobs, and reports whether the worker still held it and whether
// the driver kept it.
fn remove(ctx context.Context, mut job Reserved, err IError) !(bool, bool) {
	if mut job is Failer {
		held := job.fail(ctx, err)!
		return held, true
	}
	held := job.delete(ctx)!
	return held, false
}

// unavailable is a driver that fails with err, for a connection that
// can't be used.
pub fn unavailable(err IError) Driver {
	return UnavailableDriver{
		err: err
	}
}

struct UnavailableDriver {
	err IError
}

fn (mut d UnavailableDriver) push(_ context.Context, _ string, _ string, _ time.Duration) ! {
	return d.err
}

fn (mut d UnavailableDriver) reserve(_ context.Context, _ []string) !(Reserved, bool) {
	return d.err
}

fn (mut d UnavailableDriver) clear(_ context.Context, _ string) !i64 {
	return d.err
}

// DiscardDriver drops every job, as the discard connection does.
pub struct DiscardDriver {}

pub fn (mut d DiscardDriver) push(_ context.Context, _ string, _ string, _ time.Duration) ! {}

pub fn (mut d DiscardDriver) reserve(_ context.Context, _ []string) !(Reserved, bool) {
	return no_job()
}

pub fn (mut d DiscardDriver) clear(_ context.Context, _ string) !i64 {
	return 0
}

// SyncDriver runs each job at once, in the dispatch's context, as the
// sync connection does: a dispatch returns the job's error.
pub struct SyncDriver {}

pub fn (mut d SyncDriver) push(_ context.Context, _ string, _ string, _ time.Duration) ! {}

pub fn (mut d SyncDriver) reserve(_ context.Context, _ []string) !(Reserved, bool) {
	return no_job()
}

pub fn (mut d SyncDriver) clear(_ context.Context, _ string) !i64 {
	return 0
}
