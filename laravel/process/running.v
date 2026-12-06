module process

import context
import os
import sync
import sync.stdatomic
import time
import laravel.log

// drain is how long a run waits for the pipes to close once the process
// has exited, for programs it left in the background that hold them open.
const drain = 100 * time.millisecond

// poll is how often the supervisor looks at the pipes, the clock and the
// context when nothing arrives.
const poll = 2 * time.millisecond

enum Stopped {
	none_
	timed_out
	idle
	stopped
	context_ended
}

// Running is a process that start or start_shell started. Its output is
// read as it arrives, so it never blocks on a full pipe. wait waits for it
// to end, stop ends it, and the end of the context it started with kills
// it.
@[heap]
pub struct Running {
	cmd          &Command = unsafe { nil }
	must_succeed bool
mut:
	output   &Output = unsafe { nil }
	pid      int
	done     chan bool
	finished &stdatomic.AtomicVal[bool] = stdatomic.new_atomic(false)
	stop_req &stdatomic.AtomicVal[bool] = stdatomic.new_atomic(false)
	mu       &sync.Mutex = sync.new_mutex()
	result   &Result = unsafe { nil }
	err      ?IError
}

// pid is the process's ID, or 0 for a faked process.
pub fn (r &Running) pid() int {
	return r.pid
}

// is_done reports whether the process has exited and its output has been
// read.
pub fn (r &Running) is_done() bool {
	mut f := r.finished
	return f.load()
}

fn (mut r Running) await() {
	_ := <-r.done or { false }
}

// wait waits for the process to end and returns its result, failing as
// run does.
pub fn (mut r Running) wait() !&Result {
	r.await()
	if e := r.err {
		return e
	}
	if r.must_succeed && r.result.failed() {
		return ExitError{
			result: r.result
		}
	}
	return r.result
}

// stop ends the process and returns its result: it sends SIGTERM to its
// process group, and SIGKILL when it still runs after grace. A process
// that exits on its own first gives its own result; one killed exits with
// -1. stop doesn't apply ensure_successful.
pub fn (mut r Running) stop(grace time.Duration) !&Result {
	if !r.is_done() && r.pid > 0 {
		if C.kill(-r.pid, C.SIGTERM) == 0 {
			deadline := time.now().add(grace)
			for !r.is_done() && time.now() < deadline {
				time.sleep(5 * time.millisecond)
			}
		}
		if !r.is_done() {
			mut req := r.stop_req
			req.store(true)
		}
	}
	r.await()
	if e := r.err {
		return e
	}
	return r.result
}

// signal sends a signal to the process and its process group. A faked
// process ignores it; a finished one is an error.
pub fn (r &Running) signal(sig os.Signal) ! {
	if r.pid == 0 {
		return
	}
	if r.is_done() {
		return error('process: `${r.cmd.str()}` has already finished')
	}
	if C.kill(-r.pid, int(sig)) != 0 {
		return error("process: can't send ${sig} to ${r.pid}: ${os.posix_get_error_msg(C.errno)}")
	}
}

// next_chunk returns the next piece of output that hasn't been read, from
// standard output or standard error, as it arrives, or none once the
// process's output has ended or ctx has. A piece is what one read got,
// which may be part of a line, or several.
pub fn (mut r Running) next_chunk(ctx context.Context) ?string {
	for {
		mut c := ctx
		if c.err() !is none {
			return none
		}
		chunk, ok, ended := r.output.next()
		if ok {
			return chunk
		}
		if ended {
			return none
		}
		time.sleep(poll)
	}
	return none
}

// chunks calls each with the output's pieces as they arrive, until it
// returns false, the output ends, or ctx does. It picks up where an
// earlier call, or wait_until, left off.
pub fn (mut r Running) chunks(ctx context.Context, each fn (chunk string) bool) {
	for {
		chunk := r.next_chunk(ctx) or { return }
		if !each(chunk) {
			return
		}
	}
}

// wait_until reads the output until matches returns true, such as for a dev
// server that logs that it's ready, and reports false when the output or
// ctx ends first. matches sees one piece at a time, so text split between
// pieces doesn't match.
pub fn (mut r Running) wait_until(ctx context.Context, matches fn (chunk string) bool) bool {
	for {
		chunk := r.next_chunk(ctx) or { return false }
		if matches(chunk) {
			return true
		}
	}
	return false
}

fn (mut r Running) finish(result &Result, err ?IError) {
	r.mu.lock()
	r.result = result
	r.err = err
	r.mu.unlock()
	r.output.close()
	mut f := r.finished
	f.store(true)
	r.done.close()
}

fn (r &Runner) start_command(ctx context.Context, cmd &Command, waitable bool) !&Running {
	mut c := ctx
	if c.err() !is none {
		return ended(cmd, context.cause(ctx))
	}
	mut out := &Output{
		quietly: r.quiet
		keep:    waitable
		writers: [r.out_writer, r.err_writer]
	}
	mut running := &Running{
		cmd:          cmd
		must_succeed: r.must_succeed
		output:       out
		done:         chan bool{}
	}
	mut slot := r.fakes
	if f := slot.get() {
		replay(f, mut running, cmd)!
		return running
	}

	mut p := r.launch(cmd)!
	running.pid = p.pid
	started := time.now()
	logger := r.logger
	spawn supervise(ctx, cmd, mut p, mut running, started, logger)
	return running
}

// launch starts a command's process, in a process group of its own.
fn (r &Runner) launch(cmd &Command) !&os.Process {
	if cmd.dir != '' && !os.is_dir(cmd.dir) {
		return StartError{
			command: cmd.str()
			dir:     cmd.dir
			cause:   error('chdir ${cmd.dir}: no such file or directory')
		}
	}
	mut program := 'sh'
	mut args := ['-c', cmd.script]
	if cmd.script == '' {
		program = cmd.program
		args = cmd.args.clone()
	}
	path := resolve(program) or {
		mut cause := err
		if cmd.program.contains(' ') || cmd.program.contains('\t') {
			words := cmd.program.fields()
			cause = error('${err.msg()}; pass each argument separately, as in run(ctx, "${words[0]}", [${words[1..].map('"${it}"').join(', ')}])')
		}
		return StartError{
			command: cmd.str()
			dir:     cmd.dir
			cause:   cause
		}
	}
	mut p := os.new_process(path)
	p.set_args(args)
	p.set_redirect_stdio()
	p.use_pgroup = true
	if cmd.dir != '' {
		p.set_work_folder(cmd.dir)
	}
	p.set_environment(environment(cmd))
	p.run()
	if p.status !in [.running, .exited, .aborted] || p.pid <= 0 {
		return StartError{
			command: cmd.str()
			dir:     cmd.dir
			cause:   error(if p.err != '' { p.err } else { 'the process did not start' })
		}
	}
	if cmd.input != '' {
		mut sent := 0
		data := cmd.input
		for sent < data.len {
			n := C.write(p.stdio_fd[0], unsafe { data.str + sent }, data.len - sent)
			if n <= 0 {
				break
			}
			sent += n
		}
	}
	os.fd_close(p.stdio_fd[0])
	return p
}

// resolve finds a program as Go's exec.LookPath does: a name with a slash
// as it is, and another in PATH.
fn resolve(program string) !string {
	if program.contains('/') {
		return program
	}
	for dir in os.getenv('PATH').split(':') {
		candidate := os.join_path(if dir == '' { '.' } else { dir }, program)
		if os.is_file(candidate) && os.is_executable(candidate) {
			return candidate
		}
	}
	return NotFoundError{
		program: program
	}
}

// environment is what a command's process starts with.
fn environment(cmd &Command) map[string]string {
	mut vars := if cmd.inherit_env { os.environ() } else { map[string]string{} }
	for name in cmd.unset_env {
		vars.delete(name)
	}
	for name, value in cmd.env {
		vars[name] = value
	}
	return vars
}

// supervise reads a process's output until it ends, enforces its
// timeouts, its context and stop, and finishes the running process.
fn supervise(ctx context.Context, cmd &Command, mut p os.Process, mut running Running, started time.Time, logger &log.Logger) {
	mut out := running.output
	fds := [p.stdio_fd[1], p.stdio_fd[2]]
	mut open := [true, true]
	mut exited := false
	mut exited_at := time.now()
	mut stopped := Stopped.none_
	mut killed := false
	mut stop_req := running.stop_req
	for {
		mut got := false
		for kind in 0 .. 2 {
			if open[kind] && os.fd_is_pending(fds[kind]) {
				text, n := os.fd_read(fds[kind], 32 * 1024)
				if n <= 0 {
					open[kind] = false
				} else {
					out.push(kind, text)
					got = true
				}
			}
		}
		if !exited && !p.is_alive() {
			exited = true
			exited_at = time.now()
		}
		if exited && ((!open[0] && !open[1]) || time.since(exited_at) >= drain) {
			break
		}
		if !killed && !exited {
			mut c := ctx
			if stop_req.load() {
				stopped = .stopped
			} else if cmd.timeout > 0 && time.since(started) >= cmd.timeout {
				stopped = .timed_out
			} else if cmd.idle_timeout > 0 && out.since_last() >= cmd.idle_timeout {
				stopped = .idle
			} else if c.err() !is none {
				stopped = .context_ended
			}
			if stopped != .none_ {
				C.kill(-p.pid, C.SIGKILL)
				killed = true
			}
		}
		if !got {
			time.sleep(poll)
		}
	}
	for kind in 0 .. 2 {
		os.fd_close(fds[kind])
	}
	exit_code := if killed || p.status == .aborted { -1 } else { p.code }
	result := out.result(cmd.str(), exit_code)
	mut failure := ?IError(none)
	if killed {
		match stopped {
			.timed_out {
				failure = TimeoutError{
					result:  result
					timeout: cmd.timeout
				}
			}
			.idle {
				failure = TimeoutError{
					result:  result
					timeout: cmd.idle_timeout
					idle:    true
				}
			}
			.context_ended {
				failure = ended(cmd, context.cause(ctx))
			}
			else {}
		}
	}
	if failure == none {
		if e := out.err() {
			failure = write_error(cmd, e)
		}
	}
	mut attrs := [log.attr('program', if cmd.program == '' { 'sh' } else { cmd.program }),
		log.int_attr('exit_code', exit_code),
		log.attr('duration_ms', f64(time.since(started).microseconds()) / 1000)]
	if e := failure {
		attrs << log.attr('error', e.msg())
	}
	logger.debug(ctx, 'process finished', ...attrs)
	running.finish(result, failure)
}

// replay finishes a faked process with the fake's answer. A process the
// fake can't start, or doesn't answer, fails to start.
fn replay(f Fake, mut running Running, cmd &Command) ! {
	mut fake := f
	mut out := running.output
	answered := fake.run(cmd) or {
		if err is TimeoutError {
			out.replay(err.result.output, err.result.error_output)
			mut result := out.result(cmd.str(), -1)
			running.finish(result, TimeoutError{
				result:  result
				timeout: err.timeout
				idle:    err.idle
			})
			return
		}
		out.close()
		running.done.close()
		return err
	}
	out.replay(answered.output, answered.error_output)
	result := out.result(cmd.str(), answered.exit_code)
	if e := out.err() {
		running.finish(result, write_error(cmd, e))
		return
	}
	running.finish(result, none)
}

// EndedError is a process killed, or never started, because its context
// ended.
pub struct EndedError {
	Error
pub:
	command string
	cause   IError
}

pub fn (e EndedError) msg() string {
	return 'process: `${e.command}` was stopped because its context ended: ${e.cause.msg()}'
}

// unwrap is the context's cause.
pub fn (e EndedError) unwrap() IError {
	return e.cause
}

fn ended(cmd &Command, cause IError) IError {
	return EndedError{
		command: cmd.str()
		cause:   cause
	}
}

fn write_error(cmd &Command, err IError) IError {
	return error("process: can't write the output of `${cmd.str()}`: ${err.msg()}")
}

