module queue

import context
import time

// Attempt is a job's run: which job, from where, and its attempt number.
// attempt_of returns it inside handle, middleware and failed.
@[heap]
pub struct Attempt {
pub:
	id         string
	name       string
	connection string
	queue      string
	number     int
}

const attempt_key = 'laravel.queue.attempt'

// attempt_of returns the attempt that ctx runs. It panics outside a job's
// run.
pub fn attempt_of(ctx context.Context) &Attempt {
	if found := ctx.value(attempt_key) {
		if found is &Attempt {
			return found
		}
	}
	panic("queue: attempt_of needs the context of a job's run, which handle, its middleware, and failed receive")
}

// Outcome is how a job's attempt ended.
pub enum Outcome {
	succeeded
	released
	deleted
	debounced
	missing_models
	retrying
	failed
}

pub fn (o Outcome) str() string {
	return match o {
		.succeeded { 'succeeded' }
		.released { 'released' }
		.deleted { 'deleted' }
		.debounced { 'debounced' }
		.missing_models { 'missing models' }
		.retrying { 'retrying' }
		.failed { 'failed' }
	}
}

enum ResultKind {
	succeeded
	released
	deleted
	failed
	skipped
	debounced
	missing_models
}

fn (k ResultKind) outcome() Outcome {
	return match k {
		.succeeded { .succeeded }
		.released { .released }
		.deleted { .deleted }
		.failed { .failed }
		.skipped { .deleted }
		.debounced { .debounced }
		.missing_models { .missing_models }
	}
}

// RunResult is how a run ended: its kind, a release's delay, a failure's
// error, and whether the failure may be retried.
struct RunResult {
	kind  ResultKind
	delay time.Duration
	err   ?IError
	retry bool
}

fn failure(err IError, retry bool) RunResult {
	return RunResult{
		kind:  .failed
		err:   err
		retry: retry
	}
}

// ended reads how handle ended from what it returned.
fn ended(failed ?IError) RunResult {
	err := failed or { return RunResult{
		kind: .succeeded
	} }
	if err is Released {
		return RunResult{
			kind:  .released
			delay: err.delay
		}
	}
	if err is Deleted {
		return RunResult{
			kind: .deleted
		}
	}
	if err is FailedForGood {
		return failure(err.cause, false)
	}
	if err is UndecodableError {
		return failure(err, false)
	}
	return failure(err, true)
}

fn (r RunResult) error() IError {
	return r.err or { error('queue: the job failed') }
}

// wait_for_limit releases a job that a rate limit refused until the limit
// allows it, unless that's past its retry_for.
fn (r RunResult) wait_for_limit(ctx context.Context, p &Payload, options Options) RunResult {
	if r.kind != .failed || !r.retry {
		return r
	}
	wait := rate_limited(r.error()) or { return r }
	if expires_within(ctx, p, options, wait) {
		return r.outlived(p)
	}
	return RunResult{
		kind:  .released
		delay: wait
	}
}

// within_retry_for fails a job for good when its next try would come after
// its retry_for.
fn (r RunResult) within_retry_for(ctx context.Context, p &Payload, options Options, attempts int) RunResult {
	if r.kind != .failed || !r.retry || !expires_within(ctx, p, options, options.backoff(attempts)) {
		return r
	}
	return r.outlived(p)
}

fn (r RunResult) outlived(p &Payload) RunResult {
	return failure(error("queue: ${p.job} has run out of its retry_for, so it won't be retried: ${r.error().msg()}"),
		false)
}

// RateLimited is an error that says when to try again: a 429 whose
// headers have Retry-After in seconds, such as rate.TooManyAttempts or a
// provider's refusal.
pub interface RateLimited {
	code() int
	response_headers() map[string]string
}

fn rate_limited(err IError) ?time.Duration {
	if err is RateLimited {
		if err.code() != 429 {
			return none
		}
		text := err.response_headers()['Retry-After'] or { return none }
		seconds := text.int()
		if seconds.str() != text || seconds < 0 {
			return none
		}
		return time.Duration(seconds) * time.second
	}
	return none
}
