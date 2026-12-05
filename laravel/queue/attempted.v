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
}

// try_job runs a job once, as a worker's attempt number would, without
// queueing it, and returns how it ended: queuetest.attempt is the way
// tests call it.
pub fn (q Queue) try_job[T](ctx context.Context, job T, number int) Attempted {
	e, options := q.encode[T](job) or { return Attempted{
		outcome: .failed
		err:     err
	} }
	dispatched := q.routed(ctx, e, options)
	p := Payload{
		...dispatched.p
		debounce_id: ''
	}
	pl := Place{
		connection: dispatched.connection
		queue:      dispatched.queue
		number:     if number > 1 { number } else { 1 }
	}
	res := q.run(ctx, p, pl, options).wait_for_limit(ctx, p, options)
	return Attempted{
		outcome:   res.kind.outcome()
		delay:     res.delay
		err:       res.err
		retryable: res.retry
	}
}
