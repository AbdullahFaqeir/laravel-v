module web

import sync

// Captured records the errors a request reported, for a test client, as
// the Go port's web.Captured: the kernel reports into it while the request
// runs, and the test reads it once the request is answered.
@[heap]
pub struct Captured {
mut:
	mu       &sync.Mutex = sync.new_mutex()
	reported []IError
	// answered stops work that outlives the request, such as a handler
	// past its deadline, from changing the record.
	answered bool
}

fn (mut c Captured) record(err IError) {
	c.mu.lock()
	if !c.answered {
		c.reported << err
	}
	c.mu.unlock()
}

// answer ends the record: later reports aren't kept.
pub fn (mut c Captured) answer() {
	c.mu.lock()
	c.answered = true
	c.mu.unlock()
}

// reported returns the errors reported during the request, in order.
pub fn (mut c Captured) reported() []IError {
	c.mu.lock()
	defer {
		c.mu.unlock()
	}
	return c.reported.clone()
}
