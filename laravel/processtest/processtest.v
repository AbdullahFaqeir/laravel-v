// Module processtest replaces an application's process runner with a Fake
// that answers with scripted results and records each process, as the Go
// port's processtest, so tests never run real programs:
//
//	processes := processtest.new(client.context()).respond('git log *', processtest.Result{
//		output: 'a1b2c3 Fix the login redirect\n'
//	})
//	client.get('/deploys/current').assert_ok().assert_see('a1b2c3')
//	processes.assert_ran("git log -1 '--format=%h %s'")
//
// Each application under test has its own fake, so tests never share
// answers or recorded processes. A failed assertion panics with its
// message, unless report_to gives it a function.
module processtest

import context
import sync
import laravel.process

// Fake answers the application's processes and records each one that
// ran. A process no pattern matches gets an empty, successful result,
// unless prevent_stray_processes.
@[heap]
pub struct Fake {
mut:
	mu       &sync.Mutex = sync.new_mutex()
	patterns []Pattern
	prevent  bool
	recorded []&process.Command
	report   fn (message string) = unsafe { nil }
}

struct Pattern {
	pattern string
	answer  Answer
}

// new installs a fake on the application that ctx carries, such as a test
// client's context, and returns it. It panics when ctx carries no
// application, or the application has a process fake already.
pub fn new(ctx context.Context) &Fake {
	return try_new(ctx) or { panic(err.msg()) }
}

// try_new installs a fake as new does, and fails where new panics.
pub fn try_new(ctx context.Context) !&Fake {
	runner := process.from(ctx) or {
		return error('processtest.new needs the context of an application, such as client.context()')
	}
	mut f := &Fake{}
	if !runner.fake(process.Fake(f)) {
		return error('processtest.new: the application under test has a process fake already: keep the fake that call returned, and assert on it')
	}
	return f
}

// report_to makes failed assertions call report with their message, in
// place of panicking.
pub fn (mut f Fake) report_to(report fn (message string)) {
	f.report = report
}

// respond answers the processes whose command line matches pattern, *
// matching anything, and returns the fake. The first pattern given that
// matches answers:
//
//	processes.respond('git rev-parse *', processtest.Result{output: 'a1b2c3\n'})
//		.respond('bash import.sh', processtest.Result{error_output: 'No such file\n', exit_code: 1})
pub fn (mut f Fake) respond(pattern string, answer Answer) &Fake {
	f.mu.lock()
	f.patterns << Pattern{
		pattern: pattern
		answer:  answer
	}
	f.mu.unlock()
	return f
}

// prevent_stray_processes makes a process no pattern matches fail with
// process.NotFaked, in place of an empty, successful result.
pub fn (mut f Fake) prevent_stray_processes() &Fake {
	f.mu.lock()
	f.prevent = true
	f.mu.unlock()
	return f
}

// run answers a process with the answer of the first pattern that matches
// it, and records it unless it fails with process.NotFaked.
pub fn (mut f Fake) run(cmd &process.Command) !&process.Result {
	line := cmd.str()
	f.mu.lock()
	mut found := ?Answer(none)
	for p in f.patterns {
		if matches(p.pattern, line) {
			found = p.answer
			break
		}
	}
	prevent := f.prevent
	f.mu.unlock()
	mut answer := found or {
		if prevent {
			return process.NotFaked{
				detail: 'no fake matches `${line}`, and stray processes are prevented: fake it with respond'
			}
		}
		Answer(Result{})
	}
	// The answer may call back into the fake, so it runs without the lock.
	answered := answer.answer(cmd) or {
		if err is process.NotFaked {
			return err
		}
		f.record(cmd)
		return err
	}
	f.record(cmd)
	return answered
}

fn (mut f Fake) record(cmd &process.Command) {
	f.mu.lock()
	f.recorded << cmd
	f.mu.unlock()
}

// ran returns the processes that ran, in order, but those that failed
// with process.NotFaked.
pub fn (mut f Fake) ran() []&process.Command {
	f.mu.lock()
	defer {
		f.mu.unlock()
	}
	return f.recorded.clone()
}

// assert_ran fails unless a process with this command line ran.
pub fn (mut f Fake) assert_ran(command string) {
	if f.count(command) == 0 {
		f.fail("processtest: expected `${command}` to run, but it didn't. Ran:\n${describe(f.ran())}")
	}
}

// assert_ran_times fails unless a process with this command line ran
// times times.
pub fn (mut f Fake) assert_ran_times(command string, times int) {
	ran := f.count(command)
	if ran != times {
		f.fail('processtest: expected `${command}` to run ${times} times, but it ran ${ran}. Ran:\n${describe(f.ran())}')
	}
}

// assert_not_ran fails when a process with this command line ran.
pub fn (mut f Fake) assert_not_ran(command string) {
	if f.count(command) > 0 {
		f.fail("processtest: expected `${command}` not to run, but it did. Ran:\n${describe(f.ran())}")
	}
}

// assert_ran_in_order fails unless exactly these processes ran, in this
// order.
pub fn (mut f Fake) assert_ran_in_order(commands []string) {
	ran := f.ran()
	if ran.map(it.str()) != commands {
		f.fail('processtest: expected exactly these processes to run, in order:\n${indent(commands)}\nRan:\n${describe(ran)}')
	}
}

// assert_ran_where fails unless a process that matches ran:
//
//	processes.assert_ran_where(fn (cmd &process.Command) bool {
//		return cmd.program == 'convert' && cmd.args == ['my photo.png', 'thumbnail.png']
//	})
pub fn (mut f Fake) assert_ran_where(matches_cmd fn (cmd &process.Command) bool) {
	ran := f.ran()
	if !ran.any(matches_cmd(it)) {
		f.fail('processtest: expected a matching process to run, but none did. Ran:\n${describe(ran)}')
	}
}

// assert_nothing_ran fails when any process ran.
pub fn (mut f Fake) assert_nothing_ran() {
	ran := f.ran()
	if ran.len > 0 {
		f.fail('processtest: expected no processes to run, but ${ran.len} did. Ran:\n${describe(ran)}')
	}
}

fn (mut f Fake) count(command string) int {
	mut n := 0
	for cmd in f.ran() {
		if cmd.str() == command {
			n++
		}
	}
	return n
}

fn (f &Fake) fail(message string) {
	if !isnil(f.report) {
		f.report(message)
		return
	}
	panic(message)
}

fn describe(ran []&process.Command) string {
	return indent(ran.map(it.str()))
}

fn indent(lines []string) string {
	if lines.len == 0 {
		return '  (nothing)'
	}
	return '  ' + lines.join('\n  ')
}

// matches reports whether a whole command line matches a pattern, where *
// matches anything.
fn matches(pattern string, line string) bool {
	parts := pattern.split('*')
	if parts.len == 1 {
		return pattern == line
	}
	if !line.starts_with(parts[0]) {
		return false
	}
	mut at := parts[0].len
	for i in 1 .. parts.len - 1 {
		found := line.index_after(parts[i], at) or { return false }
		at = found + parts[i].len
	}
	last := parts.last()
	return line.len - at >= last.len && line.ends_with(last)
}
