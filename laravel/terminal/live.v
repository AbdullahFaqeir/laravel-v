module terminal

import os
import sync

// AboveFn runs write with the live display cleared first and redrawn
// after, so what write prints appears above it.
pub type AboveFn = fn (write fn ())

// LiveDisplay is the display that redraws in place on standard error,
// such as a command's progress bars.
@[heap]
struct LiveDisplay {
mut:
	mu    &sync.Mutex = sync.new_mutex()
	above ?AboveFn
	token int
}

const live = &LiveDisplay{}

// show makes above the display on standard error, so that what stderr
// writes appears above it. The function it returns removes it again,
// unless another display has replaced it.
pub fn show(above AboveFn) fn () {
	mut display := live
	display.mu.lock()
	display.token++
	token := display.token
	display.above = above
	display.mu.unlock()
	return fn [token] () {
		mut d := live
		d.mu.lock()
		if d.token == token {
			d.above = none
		}
		d.mu.unlock()
	}
}

fn current_above() ?AboveFn {
	mut display := live
	display.mu.lock()
	defer {
		display.mu.unlock()
	}
	return display.above
}

// StderrWriter is standard error for output that doesn't go through a
// console, such as the log: each write appears above the display on
// standard error, rather than through it.
pub struct StderrWriter {}

// stderr writes to standard error above the live display.
pub const stderr = StderrWriter{}

pub fn (w StderrWriter) write(buf []u8) !int {
	if above := current_above() {
		mut n := 0
		mut failed := ?IError(none)
		mut result := &StderrResult{}
		above(fn [buf, mut result] () {
			mut out := os.stderr()
			result.n = out.write(buf) or {
				result.err = err
				0
			}
		})
		n = result.n
		failed = result.err
		if e := failed {
			return e
		}
		return n
	}
	mut out := os.stderr()
	return out.write(buf)
}

@[heap]
struct StderrResult {
mut:
	n   int
	err ?IError
}
