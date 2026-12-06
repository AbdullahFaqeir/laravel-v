// Module process runs external programs, such as git, ffmpeg or a build
// script, as the Go port's process package, and lets tests fake them.
//
// Call run, or chain options such as dir and timeout first. A process runs
// with the runner of the application the context carries, so handlers pass
// the request, and jobs, listeners and commands their ctx:
//
//	res := process.run(r, 'git', ['log', '-1', '--format=%h'])!
//	res := process.dir('scripts').timeout(2 * time.minute).run(ctx, 'bash', ['import.sh'])!
//
// Arguments go to the program as they are, without a shell, so untrusted
// input can't change the command; shell runs a script when you need a
// shell's pipes or globs. A process starts in the application's base
// path, inherits its environment, and is killed after 60 seconds or when
// its context ends. It leads a process group of its own, so signals, stop,
// timeouts and the end of the context reach the programs it started too.
module process

import context
import io
import os
import sync
import time
import laravel.log

// Fake answers processes in tests in place of running them, and records
// them; processtest.new installs one.
pub interface Fake {
mut:
	// run returns the result, or the error (such as a StartError or a
	// TimeoutError), that running cmd gives.
	run(cmd &Command) !&Result
}

// NotFaked is a process that no fake answers: stray processes are
// prevented, or an answer's sequence ran out.
pub struct NotFaked {
	Error
pub:
	detail string
}

pub fn (e NotFaked) msg() string {
	return 'process: no fake answers the process' + if e.detail == '' { '' } else { ': ' + e.detail }
}

// FakeSlot holds the fake that a runner, and every runner made from it,
// uses.
@[heap]
struct FakeSlot {
mut:
	mu   &sync.Mutex = sync.new_mutex()
	fake ?Fake
}

fn (mut s FakeSlot) set(f Fake) bool {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	if s.fake != none {
		return false
	}
	s.fake = f
	return true
}

fn (mut s FakeSlot) get() ?Fake {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	return s.fake
}

// Options configure a runner of its own, as the application's.
@[params]
pub struct Options {
pub:
	// base_path is where processes start, and what relative dirs are
	// relative to; the working directory when it's empty.
	base_path string
	logger    &log.Logger = unsafe { nil }
}

// Runner runs processes with its options. Each option returns a new
// runner and leaves the one it's called on as it was, so a configured
// runner can be shared and reused as a template:
//
//	importer := process.dir('scripts').env('IMPORT_PATH', 'storage/imports')
//	importer.run(ctx, 'bash', ['import.sh', 'users'])!
@[heap]
pub struct Runner {
mut:
	// app is a runner a module function made: it holds only its changes,
	// which each run applies to the runner of the application its ctx
	// carries.
	app     bool
	changes []RunnerChange

	logger    &log.Logger = unsafe { nil }
	base_path string
	fakes     &FakeSlot = unsafe { nil }

	work_dir           string
	run_timeout        time.Duration
	idle               time.Duration
	vars               map[string]string
	unset              []string
	isolated           bool
	stdin              string
	out_writer         ?io.Writer
	err_writer         ?io.Writer
	quiet              bool
	must_succeed       bool
}

// RunnerChange is one option of a module function's runner.
struct RunnerChange {
	apply fn (mut r Runner) = unsafe { nil }
}

// new makes a runner of its own, with a 60 second timeout.
pub fn new(options Options) &Runner {
	return &Runner{
		logger:      if isnil(options.logger) { log.default_logger() } else { options.logger }
		base_path:   options.base_path
		fakes:       &FakeSlot{}
		run_timeout: 60 * time.second
	}
}

// fake installs a fake that answers the runner's processes, and those of
// every runner made from it. It returns false, and changes nothing, when
// one is installed already.
pub fn (r &Runner) fake(f Fake) bool {
	mut slot := r.fakes
	return slot.set(f)
}

// with returns a copy of r changed by change.
fn (r &Runner) with(change fn (mut r Runner)) &Runner {
	if r.app {
		mut changes := r.changes.clone()
		changes << RunnerChange{change}
		return &Runner{
			app:     true
			changes: changes
		}
	}
	mut next := &Runner{
		...*r
		vars:  r.vars.clone()
		unset: r.unset.clone()
	}
	change(mut next)
	return next
}

// dir returns a runner whose processes start in dir, relative to the base
// path.
pub fn (r &Runner) dir(dir string) &Runner {
	return r.with(fn [dir] (mut r Runner) {
		r.work_dir = dir
	})
}

// timeout returns a runner that kills a process that runs longer than
// timeout, in place of 60 seconds, failing with a TimeoutError; zero has
// no limit.
pub fn (r &Runner) timeout(timeout time.Duration) &Runner {
	return r.with(fn [timeout] (mut r Runner) {
		r.run_timeout = timeout
	})
}

// idle_timeout returns a runner that kills a process that writes nothing
// for timeout, failing with a TimeoutError whose idle is true; zero, the
// default, has no limit.
pub fn (r &Runner) idle_timeout(timeout time.Duration) &Runner {
	return r.with(fn [timeout] (mut r Runner) {
		r.idle = timeout
	})
}

// env returns a runner that sets a variable for its processes, over an
// inherited one.
pub fn (r &Runner) env(name string, value string) &Runner {
	return r.with(fn [name, value] (mut r Runner) {
		r.vars[name] = value
		r.unset = r.unset.filter(it != name)
	})
}

// unset_env returns a runner that removes a variable from what its
// processes inherit.
pub fn (r &Runner) unset_env(name string) &Runner {
	return r.with(fn [name] (mut r Runner) {
		r.vars.delete(name)
		r.unset << name
	})
}

// without_inheriting_env returns a runner whose processes get only the
// variables env sets, wherever in the chain it's called. Set PATH when
// the process starts other programs.
pub fn (r &Runner) without_inheriting_env() &Runner {
	return r.with(fn (mut r Runner) {
		r.isolated = true
	})
}

// input returns a runner that writes input to each process's standard
// input, then closes it. Standard input is empty otherwise.
pub fn (r &Runner) input(input string) &Runner {
	return r.with(fn [input] (mut r Runner) {
		r.stdin = input
	})
}

// stdout returns a runner that copies each process's standard output to w
// as it arrives. A failed write lets the process finish, then fails the
// run.
pub fn (r &Runner) stdout(w io.Writer) &Runner {
	return r.with(fn [w] (mut r Runner) {
		r.out_writer = w
	})
}

// stderr returns a runner that copies each process's standard error to w,
// as stdout does.
pub fn (r &Runner) stderr(w io.Writer) &Runner {
	return r.with(fn [w] (mut r Runner) {
		r.err_writer = w
	})
}

// quietly returns a runner whose results keep no output, for processes
// that write a lot; writers, chunks and wait_until still get it.
pub fn (r &Runner) quietly() &Runner {
	return r.with(fn (mut r Runner) {
		r.quiet = true
	})
}

// ensure_successful returns a runner whose runs fail with an ExitError for
// a process that exits with another code than 0, or that a signal kills,
// in run, shell and wait, but not stop.
pub fn (r &Runner) ensure_successful() &Runner {
	return r.with(fn (mut r Runner) {
		r.must_succeed = true
	})
}

// run runs a program with its arguments, as given, and waits for it. An
// exit code other than 0 is a result, unless ensure_successful. It fails
// with a StartError when the program can't start, a TimeoutError when a
// timeout passes, and the context's error when it ends first.
pub fn (r &Runner) run(ctx context.Context, program string, args []string) !&Result {
	runner := r.in(ctx, 'process.run')
	cmd := runner.command(program, args, '')
	mut running := runner.start_command(ctx, cmd, false)!
	return running.wait()
}

// shell runs a script with sh -c, and waits for it, as run does. Never
// put untrusted input in the script: pass it to run as an argument.
pub fn (r &Runner) shell(ctx context.Context, script string) !&Result {
	runner := r.in(ctx, 'process.shell')
	cmd := runner.command('', [], script)
	mut running := runner.start_command(ctx, cmd, false)!
	return running.wait()
}

// start starts a program and returns at once, with the running process.
// The end of ctx kills it.
pub fn (r &Runner) start(ctx context.Context, program string, args []string) !&Running {
	runner := r.in(ctx, 'process.start')
	return runner.start_command(ctx, runner.command(program, args, ''), true)
}

// start_shell starts a script with sh -c and returns at once, as start
// does.
pub fn (r &Runner) start_shell(ctx context.Context, script string) !&Running {
	runner := r.in(ctx, 'process.start_shell')
	return runner.start_command(ctx, runner.command('', [], script), true)
}

// in returns the runner that runs r's processes: r, or the runner of
// ctx's application with r's options when a module function made r.
fn (r &Runner) in(ctx context.Context, function string) &Runner {
	if !r.app {
		return r
	}
	mut runner := from(ctx) or {
		panic('${function} needs the context of an application, such as a request, a job, a command or a test client')
	}
	for change in r.changes {
		runner = runner.with(change.apply)
	}
	return runner
}

// command returns the command a run of a program or a script is, with
// the runner's options.
fn (r &Runner) command(program string, args []string, script string) &Command {
	mut work_dir := r.base_path
	if r.work_dir != '' {
		work_dir = if os.is_abs_path(r.work_dir) {
			r.work_dir
		} else {
			os.join_path(r.base_path, r.work_dir)
		}
	}
	return &Command{
		program:      program
		args:         args.clone()
		script:       script
		dir:          work_dir
		timeout:      if r.run_timeout > 0 { r.run_timeout } else { 0 }
		idle_timeout: if r.idle > 0 { r.idle } else { 0 }
		env:          r.vars.clone()
		unset_env:    r.unset.clone()
		inherit_env:  !r.isolated
		input:        r.stdin
	}
}

const runner_key = 'laravel.process'

@[heap]
struct Box {
	runner &Runner
}

// with_runner returns a context whose application runs processes with
// runner.
pub fn with_runner(ctx context.Context, runner &Runner) context.Context {
	return context.with_value(ctx, runner_key, context.Any(&Box{runner}))
}

// from returns the runner of the application ctx carries.
pub fn from(ctx context.Context) ?&Runner {
	value := ctx.value(runner_key) or { return none }
	if value is &Box {
		return value.runner
	}
	return none
}
