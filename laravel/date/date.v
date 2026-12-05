// Module date reads the application's clock. Code that asks the
// application for the time, in place of the computer, can be tested: a
// test stops the clock, or moves it.
module date

import context
import sync
import time
import laravel.container

// Clock is an application's clock. It follows the computer's clock until
// a test stops it at a time.
@[heap]
pub struct Clock {
mut:
	mu      &sync.RwMutex = sync.new_rwmutex()
	stopped bool
	at      time.Time
}

// new_clock returns a clock that follows the computer's.
pub fn new_clock() &Clock {
	return &Clock{}
}

// now returns the clock's time: the computer's, in the local time zone as
// time.now gives it, or the time the clock was stopped at.
pub fn (mut c Clock) now() time.Time {
	c.mu.rlock()
	stopped, at := c.stopped, c.at
	c.mu.runlock()
	return if stopped { at } else { time.now() }
}

// stop_at stops the clock at a time, which now returns as it was given
// until the clock runs again or is stopped at another time. A time in UTC,
// such as time.unix gives, keeps its exact instant: V converts a local time
// back to UTC with the offset in force now, which is an hour out for a
// time on the other side of a daylight saving change.
pub fn (mut c Clock) stop_at(t time.Time) {
	c.mu.lock()
	c.stopped = true
	c.at = t
	c.mu.unlock()
}

// run makes the clock follow the computer's clock again.
pub fn (mut c Clock) run() {
	c.mu.lock()
	c.stopped = false
	c.mu.unlock()
}

const clock_key = 'laravel.date.clock'

// with_clock returns a copy of ctx whose time is the clock's, for code
// that runs outside an application, such as a store's own tests.
pub fn with_clock(ctx context.Context, c &Clock) context.Context {
	return context.with_value(ctx, clock_key, context.Any(c))
}

// clock returns the clock of the application a context belongs to, or the
// clock with_clock gave it.
pub fn clock(ctx context.Context) ?&Clock {
	if found := ctx.value(clock_key) {
		if found is &Clock {
			return found
		}
	}
	mut services := container.from(ctx)?
	return services.built[Clock]()
}

// now returns the current time from the application's clock, in the
// local time zone as time.now does. Read the time through it, and a test
// can stop the clock or move it: see the test client's travel_to. A
// context that isn't an application's reads the computer's clock.
pub fn now(ctx context.Context) time.Time {
	mut c := clock(ctx) or { return time.now() }
	return c.now()
}
