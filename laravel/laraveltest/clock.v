module laraveltest

import time
import laravel.date

fn (c &Client) clock() &date.Clock {
	return date.clock(c.context()) or {
		panic("laraveltest: the application has no clock, so the test can't travel in time")
	}
}

// travel moves the test application's clock ahead by a duration, stops it
// there, and returns the client for chaining. Use it to test what expires
// without sleeping:
//
//	client.travel(25 * time.hour).get(link).assert_forbidden()
//
// The clock stays stopped until travel_back. date.now and the framework's
// own checks read this clock. Each test application has a clock of its
// own, so tests that run side by side never change each other's time.
pub fn (c &Client) travel(d time.Duration) &Client {
	mut clock := c.clock()
	return c.travel_to(clock.now().add(d))
}

// travel_to sets the test application's clock to a time and stops it
// there. date.now returns the time in the local time zone, whichever zone
// the time was given in.
pub fn (c &Client) travel_to(t time.Time) &Client {
	mut clock := c.clock()
	clock.stop_at(t)
	return c
}

// now returns the test application's time, which is what date.now
// returns in the code under test.
pub fn (c &Client) now() time.Time {
	mut clock := c.clock()
	return clock.now()
}

// freeze stops the test application's clock at its current time.
pub fn (c &Client) freeze() &Client {
	mut clock := c.clock()
	return c.travel_to(clock.now())
}

// freeze_second stops the test application's clock at the start of the
// current second, for comparing times with columns that store whole
// seconds.
pub fn (c &Client) freeze_second() &Client {
	mut clock := c.clock()
	now := clock.now()
	return c.travel_to(time.Time{
		...now
		nanosecond: 0
	})
}

// travel_back makes the test application's clock follow the computer's
// again.
pub fn (c &Client) travel_back() &Client {
	mut clock := c.clock()
	clock.run()
	return c
}
