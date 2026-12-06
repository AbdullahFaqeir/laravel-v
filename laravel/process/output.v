module process

import io
import strings
import sync
import time

const stdout_kind = 0
const stderr_kind = 1

// Output collects what a process writes, passes it to the runner's
// writers, and keeps the chunks that wait_until hasn't read.
@[heap]
struct Output {
	quietly bool
	keep    bool
mut:
	writers   []?io.Writer = [?io.Writer(none), none]
	mu        &sync.Mutex  = sync.new_mutex()
	buffers   []strings.Builder = [strings.new_builder(256), strings.new_builder(256)]
	write_err ?IError
	last      time.Time = time.now()
	chunks    []string
	closed    bool
}

// push takes what one of the process's pipes delivered.
fn (mut o Output) push(kind int, data string) {
	o.mu.lock()
	defer {
		o.mu.unlock()
	}
	o.last = time.now()
	if !o.quietly {
		o.buffers[kind].write_string(data)
	}
	if o.write_err == none {
		if mut w := o.writers[kind] {
			w.write(data.bytes()) or { o.write_err = err }
		}
	}
	if o.keep {
		o.chunks << data
	}
}

// replay pushes a fake's output a line at a time, standard output first,
// so tests see the same chunks every run.
fn (mut o Output) replay(out string, err_out string) {
	for kind, text in [out, err_out] {
		mut rest := text
		for rest != '' {
			i := rest.index('\n') or { rest.len - 1 }
			o.push(kind, rest[..i + 1])
			rest = rest[i + 1..]
		}
	}
}

// next takes the oldest chunk that wait_until hasn't read, and reports
// whether the output has ended when there's none.
fn (mut o Output) next() (string, bool, bool) {
	o.mu.lock()
	defer {
		o.mu.unlock()
	}
	if o.chunks.len > 0 {
		chunk := o.chunks[0]
		o.chunks.delete(0)
		return chunk, true, false
	}
	return '', false, o.closed
}

// close marks the output as ended, once the process's pipes are.
fn (mut o Output) close() {
	o.mu.lock()
	o.closed = true
	o.mu.unlock()
}

fn (mut o Output) since_last() time.Duration {
	o.mu.lock()
	defer {
		o.mu.unlock()
	}
	return time.since(o.last)
}

fn (mut o Output) result(command string, exit_code int) &Result {
	o.mu.lock()
	defer {
		o.mu.unlock()
	}
	return &Result{
		command:      command
		exit_code:    exit_code
		output:       o.buffers[stdout_kind].after(0)
		error_output: o.buffers[stderr_kind].after(0)
	}
}

fn (mut o Output) err() ?IError {
	o.mu.lock()
	defer {
		o.mu.unlock()
	}
	return o.write_err
}
