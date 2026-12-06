module queue

import context
import time

const queue_key = 'laravel.queue.queue'

@[heap]
struct QueueBox {
	q Queue
}

// with_queue returns a copy of ctx that carries the application's queue.
// Laravel calls it when it builds the application.
pub fn with_queue(ctx context.Context, q Queue) context.Context {
	return context.with_value(ctx, queue_key, context.Any(&QueueBox{q}))
}

// queue_from returns the queue of the application ctx carries, if it
// carries one.
pub fn queue_from(ctx context.Context) ?Queue {
	found := ctx.value(queue_key) or { return none }
	if found is &QueueBox {
		return found.q
	}
	return none
}

// from returns the queue of the application ctx carries. It panics for a
// ctx without one.
pub fn from(ctx context.Context) Queue {
	return of(ctx, 'queue.from')
}

fn of(ctx context.Context, function string) Queue {
	return queue_from(ctx) or {
		panic(function +
			" needs the application's context, but ctx doesn't carry it: pass the request, the ctx that your command received, or client.context() in a test, not context.background()")
	}
}

// dispatch queues a job on the default connection: see Queue.dispatch.
pub fn dispatch[T](ctx context.Context, job T) !string {
	return of(ctx, 'queue.dispatch').dispatch[T](ctx, job)
}

// dispatch_sync runs a job at once and returns its error.
pub fn dispatch_sync[T](ctx context.Context, job T) ! {
	of(ctx, 'queue.dispatch_sync').dispatch_sync[T](ctx, job)!
}

// bulk queues jobs of one type together.
pub fn bulk[T](ctx context.Context, jobs []T) ![]string {
	return of(ctx, 'queue.bulk').bulk[T](ctx, jobs)
}

// PendingDispatch is where and when to send a job, before the
// application's queue is known:
//
//	queue.on_queue('podcasts').delay(time.minute).dispatch(r, ProcessPodcast{id: 7})!
pub struct PendingDispatch {
	Settings
}

// on_connection sends the job to the connection called name.
pub fn on_connection(name string) PendingDispatch {
	return PendingDispatch{}.on_connection(name)
}

// on_queue sends the job to the queue called name.
pub fn on_queue(name string) PendingDispatch {
	return PendingDispatch{}.on_queue(name)
}

// delay holds the job for d.
pub fn delay(d time.Duration) PendingDispatch {
	return PendingDispatch{}.delay(d)
}

// delay_until holds the job until t on the application's clock.
pub fn delay_until(t time.Time) PendingDispatch {
	return PendingDispatch{}.delay_until(t)
}

// on_group sends the job in a message group.
pub fn on_group(group string) PendingDispatch {
	return PendingDispatch{}.on_group(group)
}

// deduplication_id names the job for FIFO queues.
pub fn deduplication_id(id string) PendingDispatch {
	return PendingDispatch{}.deduplication_id(id)
}

pub fn (p PendingDispatch) on_connection(name string) PendingDispatch {
	return PendingDispatch{Settings{
		...p.Settings
		connection: name
	}}
}

pub fn (p PendingDispatch) on_queue(name string) PendingDispatch {
	return PendingDispatch{Settings{
		...p.Settings
		queue: name
	}}
}

pub fn (p PendingDispatch) delay(d time.Duration) PendingDispatch {
	return PendingDispatch{Settings{
		...p.Settings
		delay: d
		until: none
	}}
}

pub fn (p PendingDispatch) delay_until(t time.Time) PendingDispatch {
	return PendingDispatch{Settings{
		...p.Settings
		delay: 0
		until: t
	}}
}

pub fn (p PendingDispatch) on_group(group string) PendingDispatch {
	return PendingDispatch{Settings{
		...p.Settings
		group: group
	}}
}

pub fn (p PendingDispatch) deduplication_id(id string) PendingDispatch {
	return PendingDispatch{Settings{
		...p.Settings
		deduplication_id: id
	}}
}

// dispatch queues a job with these settings on the application's queue.
pub fn (p PendingDispatch) dispatch[T](ctx context.Context, job T) !string {
	return of(ctx, 'queue.dispatch').with(p.Settings).dispatch[T](ctx, job)
}

// bulk queues jobs of one type with these settings.
pub fn (p PendingDispatch) bulk[T](ctx context.Context, jobs []T) ![]string {
	return of(ctx, 'queue.bulk').with(p.Settings).bulk[T](ctx, jobs)
}

// clear deletes a queue's jobs on the application's queue.
pub fn clear(ctx context.Context, connection string, name string) !i64 {
	return of(ctx, 'queue.clear').clear(ctx, connection, name)
}

// retry runs a failed job again on the application's queue.
pub fn retry(ctx context.Context, job FailedJob) ! {
	of(ctx, 'queue.retry').retry(ctx, job)!
}

// find_batch returns the progress of a batch of the application that ctx
// carries, and false when there is none.
pub fn find_batch(ctx context.Context, id string) !(Batch, bool) {
	return of(ctx, 'queue.find_batch').find_batch(ctx, id)
}

// cancel_batch cancels a batch: its jobs that haven't run yet don't.
pub fn cancel_batch(ctx context.Context, id string) ! {
	of(ctx, 'queue.cancel_batch').cancel_batch(ctx, id)!
}

// chain makes a chain of steps with these settings.
pub fn (p PendingDispatch) chain(steps ...Step) Chain {
	return Chain{
		settings: p.Settings
		steps:    steps
	}
}

// batch makes a batch of steps with these settings.
pub fn (p PendingDispatch) batch(steps ...Step) PendingBatch {
	return PendingBatch{
		settings: p.Settings
		steps:    steps
	}
}
