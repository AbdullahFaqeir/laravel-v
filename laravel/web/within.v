module web

import context
import sync
import time

// within returns h answering with a 503 Service Unavailable when it takes
// longer than timeout, as the Go port's Handler.Within. At the timeout the
// request's context ends with cause, so a handler that passes the request
// to what it waits on stops promptly. The context stays live after an
// answer in time, since a streamed body is sent after the handler returns.
//
// The handler runs on a thread of its own, on a copy of the request that
// becomes the request again once it answers in time; after the timeout,
// what it still does is discarded.
pub fn within(h Handler, timeout time.Duration, cause IError) Handler {
	return fn [h, timeout, cause] (mut r Request) Response {
		mut timed := &TimedContext{
			parent: r.ctx
			done:   chan int{}
		}
		mut run := &Request{
			...r
			ctx: timed
		}
		answered := chan Response{cap: 1}
		spawn fn [h, mut run, answered] () {
			answered <- respond(h, mut run)
		}()
		mut parent := r.ctx
		parent_done := parent.done()
		deadline := time.now().add(timeout)
		mut res := Response{}
		mut have := false
		mut left_by := false
		for !have {
			left := deadline - time.now()
			if left <= 0 {
				break
			}
			select {
				got := <-answered {
					res = got
					have = true
				}
				_ := <-parent_done {
					left_by = true
				}
				left {}
			}
			if left_by {
				break
			}
		}
		if !have && left_by {
			stopped := context.cause(parent)
			timed.cancel(stopped)
			if stopped is ShutdownError {
				return fail(HttpError{
					status: 503
					cause:  stopped
				})
			}
			// The visitor left, so the handler's answer is waited for up
			// to the timeout.
			wait := deadline - time.now()
			if wait > 0 {
				select {
					got := <-answered {
						res = got
						have = true
					}
					wait {}
				}
			}
		}
		if !have {
			timed.cancel(cause)
			return fail(HttpError{
				status: 503
				cause:  cause
			})
		}
		unsafe {
			*r = *run
		}
		return res
	}
}

// TimedContext is a request's context under within: its parent's values,
// ended by within with a cause, which err returns, so context.cause
// reads it. It needs no thread of its own to follow its parent, which
// within watches.
@[heap]
struct TimedContext {
	parent context.Context
mut:
	mu     sync.Mutex
	done   chan int
	cause  ?IError
}

fn (mut t TimedContext) cancel(cause IError) {
	t.mu.lock()
	defer {
		t.mu.unlock()
	}
	if t.cause != none {
		return
	}
	t.cause = cause
	t.done.close()
}

pub fn (t &TimedContext) deadline() ?time.Time {
	return t.parent.deadline()
}

pub fn (t &TimedContext) value(key context.Key) ?context.Any {
	if key == timed_key {
		return context.Any(&TimedRef{t})
	}
	return t.parent.value(key)
}

const timed_key = context.Key('laravel.web.timed')

// TimedRef finds a request's TimedContext through its context's values.
struct TimedRef {
	ctx &TimedContext
}

pub fn (mut t TimedContext) done() chan int {
	return t.done
}

pub fn (mut t TimedContext) err() IError {
	t.mu.lock()
	defer {
		t.mu.unlock()
	}
	if cause := t.cause {
		return cause
	}
	return none
}

pub fn (t &TimedContext) str() string {
	return 'web.within'
}
