// Module date reads the application's clock. Code that asks the
// application for the time, instead of the computer, can be tested: a test
// stops the clock, or moves it.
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

// now returns the clock's time, in UTC.
pub fn (mut c Clock) now() time.Time {
	c.mu.rlock()
	stopped, at := c.stopped, c.at
	c.mu.runlock()
	return if stopped { at } else { time.utc() }
}

// stop_at stops the clock at a time, which now returns until the clock
// runs again or is stopped at another time.
pub fn (mut c Clock) stop_at(t time.Time) {
	c.mu.lock()
	c.stopped = true
	c.at = t.local_to_utc()
	c.mu.unlock()
}

// run makes the clock follow the computer's clock again.
pub fn (mut c Clock) run() {
	c.mu.lock()
	c.stopped = false
	c.mu.unlock()
}

// clock returns the clock of the application a context belongs to.
pub fn clock(ctx context.Context) ?&Clock {
	mut services := container.from(ctx)?
	return services.built[Clock]()
}

// now returns the current time in UTC, from the application's clock. A
// context that isn't an application's reads the computer's clock.
pub fn now(ctx context.Context) time.Time {
	mut c := clock(ctx) or { return time.utc() }
	return c.now()
}

// today returns today's date in UTC, as text: 2026-12-04.
pub fn today(ctx context.Context) string {
	return now(ctx).ymmdd()
}
