module queue

import context
import time

// Attempted is how one attempt of a job ended, for a test to check
// without a worker.
pub struct Attempted {
pub:
	outcome Outcome
	// delay is how long a released job waits.
	delay time.Duration
	err   ?IError
	// retryable reports whether a worker would try a failed job again, if
	// it has tries left.
	retryable bool
	// chained are the names of the jobs the attempt added to its chain, in
	// the order they would run; added those it added to its batch.
	chained         []string
	added_to_batch  []string
	cancelled_batch bool
}

// try_job runs a job once, as a worker's attempt number would, without
// queueing it, and returns how it ended: queuetest.attempt is the way
// tests call it.
pub fn (q Queue) try_job[T](ctx context.Context, job T, number int) Attempted {
	return q.try_job_in[T](ctx, job, number, '')
}

// try_job_in is try_job for a job of a batch, so it may add to its batch
// or cancel it.
pub fn (q Queue) try_job_in[T](ctx context.Context, job T, number int, batch string) Attempted {
	e, options := q.encode[T](job) or { return Attempted{
		outcome: .failed
		err:     err
	} }
	dispatched := q.routed(ctx, e, options)
	p := Payload{
		...dispatched.p
		debounce_id: ''
		batch:       batch
	}
	pl := Place{
		connection: dispatched.connection
		queue:      dispatched.queue
		number:     if number > 1 { number } else { 1 }
	}
	ran, a := q.run(ctx, p, pl, options)
	res := ran.wait_for_limit(ctx, p, options)
	mut chained := []string{}
	mut added := []string{}
	mut cancelled := false
	if found := a {
		mut held := unsafe { found }
		held.mu.lock()
		for l in held.prepended {
			chained << link_name(l)
		}
		for l in held.appended {
			chained << link_name(l)
		}
		for l in held.added {
			added << link_name(l)
		}
		cancelled = held.cancel
		held.mu.unlock()
	}
	return Attempted{
		outcome:         res.kind.outcome()
		delay:           res.delay
		err:             res.err
		retryable:       res.retry
		chained:         chained
		added_to_batch:  added
		cancelled_batch: cancelled
	}
}

fn link_name(l Link) string {
	if j := l.job {
		return j.job
	}
	return 'batch'
}
