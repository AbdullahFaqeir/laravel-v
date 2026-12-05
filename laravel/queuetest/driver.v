module queuetest

import context
import sync
import time
import laravel.queue

// test_driver checks that a driver keeps the queue's contract, as the Go
// port's TestDriver does: jobs come out in order, delays and releases wait,
// a lost reservation changes nothing, clear counts, each job goes to one
// worker, and bulk pushes and sizes are right. It fails with what was
// wrong. Set unordered for a driver that doesn't keep the order.
pub fn test_driver(ctx context.Context, driver queue.Driver, unordered bool) ! {
	mut d := driver
	in_order := fn [unordered] (got []string, want []string) ! {
		mut g, mut w := got.clone(), want.clone()
		if unordered {
			g.sort()
			w.sort()
		}
		if g != w {
			return error('reserve returned ${got}, want ${want}')
		}
	}

	// Jobs come out in order, from the first queue that has one.
	first, second := queue_name('first'), queue_name('second')
	d.push(ctx, second, 'c', 0)!
	d.push(ctx, first, 'a', 0)!
	d.push(ctx, first, 'b', 0)!
	mut got := []string{}
	for want in [first, first, second] {
		mut job := take(ctx, mut d, [first, second])!
		if job.queue() != want || job.attempts() != 1 {
			return error('reserve returned ${describe(job)}, want a job from ${want} on its first attempt')
		}
		got << job.payload()
		expect_deleted(ctx, mut job, true)!
	}
	in_order(got, ['a', 'b', 'c'])!
	empty(ctx, mut d, [first, second], 'from empty queues')!

	// A delayed job waits out its delay.
	delayed := queue_name('')
	d.push(ctx, delayed, 'later', 2 * time.second)!
	empty(ctx, mut d, [delayed], 'before its delay')!
	later := eventually(ctx, mut d, delayed)!
	if later.payload() != 'later' {
		return error('reserve returned ${describe(later)}, want the delayed job')
	}

	// A released job comes back with its attempts.
	released := queue_name('')
	d.push(ctx, released, 'job', 0)!
	mut job := take(ctx, mut d, [released])!
	expect_released(ctx, mut job, 0)!
	job = take(ctx, mut d, [released])!
	if job.attempts() != 2 {
		return error('reserve returned ${describe(job)} after a release, want its second attempt')
	}
	expect_released(ctx, mut job, 2 * time.second)!
	empty(ctx, mut d, [released], "during the release's delay")!
	third := eventually(ctx, mut d, released)!
	if third.attempts() != 3 {
		return error('reserve returned ${describe(third)} after a delayed release, want its third attempt')
	}

	// A reservation that another worker took leaves the job alone.
	taken := queue_name('')
	d.push(ctx, taken, 'job', 0)!
	mut stale := take(ctx, mut d, [taken])!
	expect_released(ctx, mut stale, 0)!
	mut current := take(ctx, mut d, [taken])!
	if stale.renew(ctx)! || stale.delete(ctx)! || stale.release(ctx, 0)! {
		return error('the earlier reservation renewed, deleted or released the job, want none of them')
	}
	if !current.renew(ctx)! {
		return error("renew on the current reservation returned false, want true")
	}
	expect_deleted(ctx, mut current, true)!
	expect_deleted(ctx, mut current, false)!

	// clear deletes every job and counts them.
	cleared, other := queue_name(''), queue_name('other')
	d.push(ctx, cleared, 'available', 0)!
	d.push(ctx, cleared, 'delayed', time.hour)!
	d.push(ctx, cleared, 'reserved', 0)!
	d.push(ctx, other, 'kept', 0)!
	take(ctx, mut d, [cleared])!
	take(ctx, mut d, [cleared])!
	n := d.clear(ctx, cleared)!
	if n != 3 {
		return error('clear returned ${n}, want 3')
	}
	empty(ctx, mut d, [cleared], 'after clear')!
	take(ctx, mut d, [other]) or { return error("clear deleted another queue's job") }

	// Each job goes to one worker when workers race.
	raced := queue_name('')
	for i in 0 .. 40 {
		d.push(ctx, raced, i.str(), 0)!
	}
	mut taken_by := &Taken{}
	mut workers := []thread{}
	for _ in 0 .. 4 {
		workers << spawn race(ctx, driver, raced, mut taken_by)
	}
	workers.wait()
	if err := taken_by.failure {
		return err
	}
	all := taken_by.payloads.clone()
	mut seen := map[string]bool{}
	for p in all {
		seen[p] = true
	}
	if all.len != 40 || seen.len != 40 {
		return error('the workers took ${all.len} jobs, ${all}, want each of the 40 once')
	}

	mut bulker := driver
	if mut bulker is queue.BulkPusher {
		bulk := queue_name('')
		bulker.push_bulk(ctx, bulk, ['a', 'b', 'c'])!
		mut pushed := []string{}
		for _ in 0 .. 3 {
			pushed << take(ctx, mut d, [bulk])!.payload()
		}
		in_order(pushed, ['a', 'b', 'c'])!
	}

	mut sizer := driver
	if mut sizer is queue.Sizer {
		sized := queue_name('')
		d.push(ctx, sized, '{}', 0)!
		d.push(ctx, sized, '{}', 0)!
		d.push(ctx, sized, '{}', 0)!
		d.push(ctx, sized, '{}', time.hour)!
		take(ctx, mut d, [sized])!
		sizes := sizer.sizes(ctx, sized)!
		if sizes.pending != 2 || sizes.delayed != 1 || sizes.reserved != 1 {
			return error('sizes returned ${sizes}, want 2 pending, 1 delayed, and 1 reserved')
		}
	}
}

@[heap]
struct Taken {
mut:
	mu       &sync.Mutex = sync.new_mutex()
	payloads []string
	failure  ?IError
}

fn race(ctx context.Context, driver queue.Driver, name string, mut taken Taken) {
	mut d := driver
	for {
		mut job, found := d.reserve(ctx, [name]) or {
			taken.mu.lock()
			taken.failure = err
			taken.mu.unlock()
			return
		}
		if !found {
			return
		}
		deleted := job.delete(ctx) or { false }
		taken.mu.lock()
		if !deleted {
			taken.failure = error('delete returned false, want true')
		}
		taken.payloads << job.payload()
		taken.mu.unlock()
	}
}

fn queue_name(suffix string) string {
	name := 'test-${time.now().unix_nano()}'
	return if suffix != '' { name + '-' + suffix } else { name }
}

fn take(ctx context.Context, mut d queue.Driver, queues []string) !queue.Reserved {
	job, found := d.reserve(ctx, queues)!
	if !found {
		return error('reserve returned no job from ${queues}, want one')
	}
	return job
}

fn empty(ctx context.Context, mut d queue.Driver, queues []string, when string) ! {
	job, found := d.reserve(ctx, queues)!
	if found {
		return error('reserve returned ${describe(job)} ${when}, want nothing')
	}
}

fn eventually(ctx context.Context, mut d queue.Driver, name string) !queue.Reserved {
	deadline := time.now().add(4 * time.second)
	for time.now() < deadline {
		job, found := d.reserve(ctx, [name])!
		if found {
			return job
		}
		time.sleep(50 * time.millisecond)
	}
	return error('reserve found no job once its delay had passed')
}

fn expect_released(ctx context.Context, mut job queue.Reserved, after time.Duration) ! {
	if !job.release(ctx, after)! {
		return error('release returned false, want true')
	}
}

fn expect_deleted(ctx context.Context, mut job queue.Reserved, want bool) ! {
	got := job.delete(ctx)!
	if got != want {
		return error('delete returned ${got}, want ${want}')
	}
}

fn describe(job queue.Reserved) string {
	return '"${job.payload()}" from ${job.queue()} on attempt ${job.attempts()}'
}
