module process

import strings
import time
import laravel.tracing

// output_limit is how much of each output an error's message holds, from
// its end.
const output_limit = 2000

// Result is how a finished process exited, with what it wrote.
pub struct Result {
pub:
	// command is the command line, as Command.str gives it.
	command string
	// exit_code is the process's exit code, or -1 when a signal or a
	// timeout killed it.
	exit_code int
	// output is what it wrote on standard output; empty when quietly.
	output string
	// error_output is what it wrote on standard error; empty when quietly.
	error_output string
}

// successful reports whether the process exited with code 0.
pub fn (r &Result) successful() bool {
	return r.exit_code == 0
}

// failed reports whether the process exited with another code, or a
// signal killed it.
pub fn (r &Result) failed() bool {
	return !r.successful()
}

// ensure_successful returns an ExitError when the process failed.
pub fn (r &Result) ensure_successful() ! {
	if r.failed() {
		return ExitError{
			result: r
		}
	}
}

// ExitError is a process that failed or a signal killed, with the end of
// what it wrote.
pub struct ExitError {
	Error
pub:
	result &Result = unsafe { nil }
}

pub fn (e ExitError) msg() string {
	if e.result.exit_code < 0 {
		return 'process: `${e.result.command}` was killed by a signal' + describe(e.result)
	}
	return 'process: `${e.result.command}` failed with exit code ${e.result.exit_code}' +
		describe(e.result)
}

// trace_summary describes the exit by its status, without the output.
pub fn (e ExitError) trace_summary() tracing.TraceSummary {
	if e.result.exit_code < 0 {
		return tracing.TraceSummary{'signal', 'the process exited with a signal'}
	}
	return tracing.TraceSummary{e.result.exit_code.str(), 'exited with code ${e.result.exit_code}'}
}

// TimeoutError is a process killed for running past its timeout, or for
// writing nothing for its idle timeout, with the end of what it wrote.
pub struct TimeoutError {
	Error
pub:
	// result holds what the process wrote before it was killed; its
	// exit_code is -1.
	result &Result = unsafe { nil }
	// timeout is the limit that passed.
	timeout time.Duration
	// idle reports whether the idle timeout passed.
	idle bool
}

pub fn (e TimeoutError) msg() string {
	if e.idle {
		return 'process: `${e.result.command}` wrote no output for ${duration_text(e.timeout)} and was killed' +
			describe(e.result)
	}
	return 'process: `${e.result.command}` ran past its timeout of ${duration_text(e.timeout)} and was killed' +
		describe(e.result)
}

// StartError is a process that couldn't start, such as when its program
// is missing.
pub struct StartError {
	Error
pub:
	// command is the command line, as Command.str gives it.
	command string
	// dir is where the process would have started.
	dir string
	// cause is why it couldn't.
	cause IError
}

pub fn (e StartError) msg() string {
	return "process: can't start `${e.command}` in ${e.dir}: ${e.cause.msg()}"
}

// unwrap is why the process couldn't start.
pub fn (e StartError) unwrap() IError {
	return e.cause
}

// NotFoundError is a program that isn't in PATH, as Go's exec.ErrNotFound.
pub struct NotFoundError {
	Error
pub:
	program string
}

pub fn (e NotFoundError) msg() string {
	return 'exec: "${e.program}": executable file not found in \$PATH'
}

// describe is the end of a result's output and error output, for an
// error's message.
fn describe(result &Result) string {
	mut b := strings.new_builder(64)
	for title, text in {
		'Output':       result.output
		'Error output': result.error_output
	} {
		mut kept := text.trim_right(' \t\r\n')
		if kept == '' {
			continue
		}
		if kept.len > output_limit {
			mut cut := kept.len - output_limit
			for cut < kept.len && !is_rune_start(kept[cut]) {
				cut++
			}
			kept = '…' + kept[cut..]
		}
		b.write_string('\n\n${title}:\n${kept}')
	}
	return b.str()
}

fn is_rune_start(c u8) bool {
	return c & 0xc0 != 0x80
}

// duration_text writes a duration as Go's Duration.String does, such as
// 300ms or 1m30s.
pub fn duration_text(d time.Duration) string {
	if d == 0 {
		return '0s'
	}
	mut out := ''
	mut ns := i64(d)
	if ns < 0 {
		out = '-'
		ns = -ns
	}
	if ns < i64(time.second) {
		if ns < i64(time.microsecond) {
			return out + '${ns}ns'
		}
		if ns < i64(time.millisecond) {
			return out + fraction(ns, 1000) + 'µs'
		}
		return out + fraction(ns, 1_000_000) + 'ms'
	}
	hours := ns / i64(time.hour)
	ns -= hours * i64(time.hour)
	minutes := ns / i64(time.minute)
	ns -= minutes * i64(time.minute)
	seconds := fraction(ns, 1_000_000_000) + 's'
	if hours > 0 {
		return out + '${hours}h${minutes}m' + seconds
	}
	if minutes > 0 {
		return out + '${minutes}m' + seconds
	}
	return out + seconds
}

fn fraction(v i64, unit i64) string {
	whole := v / unit
	rest := v % unit
	if rest == 0 {
		return whole.str()
	}
	mut digits := '${rest}'
	width := '${unit}'.len - 1
	for digits.len < width {
		digits = '0' + digits
	}
	return '${whole}.${digits.trim_right('0')}'
}
