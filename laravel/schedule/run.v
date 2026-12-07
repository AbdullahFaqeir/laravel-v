module schedule

import context
import os
import sync
import time
import laravel.date
import laravel.db
import laravel.event
import laravel.log
import laravel.tracing

// run runs the tasks due in the current minute on the application's
// clock, as schedule:run does, and returns how many were due. A task that
// repeats within the minute runs again until the minute ends or
// schedule:interrupt stops it. report gets each run's result. It fails
// when a task failed.
pub fn (mut s Schedule) run(ctx context.Context, report fn (Result)) !int {
	now := date.now(ctx)
	minute := time.unix(now.unix() - now.unix() % 60)
	end := time.now().add(time.Duration((minute.unix() + 60 - now.unix())) * time.second)
	mut tasks := []&Task{}
	for task in s.tasks {
		if task.due(minute, s.config.environment) {
			tasks << task
		}
	}
	mut r := &Run{
		schedule: s
		minute:   minute
		report:   report
	}
	mut interrupt := &Interruption{
		schedule: s
	}
	if tasks.any(it.repeat > 0) {
		interrupt.sent(ctx)
	}
	mut next := map[int]time.Time{}
	for i, task in tasks {
		if ended(ctx) {
			break
		}
		if task.repeat > 0 {
			next[i] = time.now().add(task.repeat)
		}
		r.start(ctx, i, task)
	}
	for next.len > 0 && !ended(ctx) {
		mut at := end
		for _, when in next {
			if when < at {
				at = when
			}
		}
		if at >= end {
			break
		}
		wait := at - time.now()
		time.sleep(if wait < interrupt_poll { wait } else { interrupt_poll })
		if ended(ctx) || interrupt.sent(ctx) {
			break
		}
		current := time.now()
		for i, task in tasks {
			if when := next[i] {
				if when <= current && current < end && !ended(ctx) {
					next[i] = current.add(task.repeat)
					r.start(ctx, i, task)
				}
			}
		}
	}
	r.running.wait()
	if r.failed {
		return error('schedule: a scheduled task failed')
	}
	return tasks.len
}

fn ended(ctx context.Context) bool {
	mut c := ctx
	return c.err() !is none
}

const interrupt_key = 'laravel:schedule-interrupt'
const interrupt_poll = time.second

// interrupt tells the schedule:run of this minute to stop repeating its
// tasks, as schedule:interrupt does.
pub fn (s &Schedule) interrupt(ctx context.Context) ! {
	s.config.cache.put(ctx, interrupt_key, time.now().format_rfc3339_nano(), time.hour)!
}

@[heap]
struct Interruption {
	schedule &Schedule = unsafe { nil }
mut:
	read         bool
	started_with string
}

fn (mut i Interruption) sent(ctx context.Context) bool {
	signal, found := i.schedule.config.cache.get[string](ctx, interrupt_key) or {
		i.schedule.config.logger.warn(ctx, "the scheduler couldn't read the interrupt signal from the cache",
			log.err('error', err))
		return false
	}
	if !i.read {
		i.read = true
		i.started_with = signal
		return false
	}
	return found && signal != i.started_with
}

@[heap]
struct Run {
	schedule &Schedule = unsafe { nil }
	minute   time.Time
	report   fn (Result) = unsafe { nil }
mut:
	running &sync.WaitGroup = sync.new_waitgroup()
	mu      &sync.Mutex     = sync.new_mutex()
	active  map[int]bool
	won     map[int]bool
	failed  bool
}

// start runs a task in a thread of its own, unless its last run in this
// minute still runs; a blocking task finishes before start returns.
fn (mut r Run) start(ctx context.Context, i int, task &Task) {
	r.mu.lock()
	if r.active[i] {
		r.mu.unlock()
		return
	}
	r.active[i] = true
	r.mu.unlock()
	r.running.add(1)
	mut done := &sync.WaitGroup{}
	done.add(1)
	work := db.without_cancel(ctx)
	spawn fn [mut r, i, task, work, mut done] () {
		failed := r.attempt(work, i, task)
		r.mu.lock()
		r.active[i] = false
		r.failed = r.failed || failed
		r.mu.unlock()
		done.done()
		r.running.done()
	}()
	if task.blocking {
		done.wait()
	}
}

fn (mut r Run) attempt(given context.Context, i int, task &Task) bool {
	mut ctx := given
	if !isnil(r.schedule.config.unit) {
		unit := r.schedule.config.unit
		ctx = unit(ctx)
	}
	ctx = log.with_entry(ctx, log.attr('task', task.name))
	info := task.info()
	mut failed := false
	admission := r.admission(ctx, i, task)
	admit_err := admission.err
	admitted := admission.admitted
	release := admission.release
	if admit_err == none && !admitted {
		return r.emit(ctx, TaskSkipped{
			task: info
		})
	}
	// A task is a span inside schedule:run's, or starts a trace of its own
	// under schedule:work, which is long-running and has no span.
	mut span := ?tracing.Span(none)
	if mut tracer := tracing.tracer_of(ctx) {
		sctx, s := tracer.start(ctx, task.name, .internal, time.now(), [])
		ctx = sctx
		span = s
	}
	mut result := Result{
		task:      info
		exit_code: -1
		err:       admit_err
	}
	mut from_work := false
	if admit_err == none {
		failed = r.emit(ctx, TaskStarting{
			task: info
		})
		result = task.execute(ctx, r.schedule.config)
		from_work = result.err != none
		release(ctx) or {
			if result.err == none {
				result = Result{
					...result
					err: err
				}
			}
		}
		failed = r.emit(ctx, TaskFinished{
			result: result
		}) || failed
	}
	_ = from_work
	if err := result.err {
		r.report_failure(ctx, err)
		r.emit_failed(ctx, result)
		failed = true
	}
	r.send(result)
	if mut s := span {
		if err := result.err {
			s.end(err)
		} else if failed {
			s.end(tracing.Failure{
				kind:        '_OTHER'
				description: 'a listener of the task failed'
			})
		} else {
			s.end(none)
		}
	}
	return failed
}

// Admission is whether a task runs, what releases its overlap lock, and
// the error that stopped the checks.
struct Admission {
	admitted bool
	release  fn (ctx context.Context) ! = unsafe { nil }
	err      ?IError
}

fn (mut r Run) admission(ctx context.Context, i int, task &Task) Admission {
	admitted, release := r.admit(ctx, i, task) or {
		return Admission{
			release: fn (_ context.Context) ! {}
			err:     err
		}
	}
	return Admission{
		admitted: admitted
		release:  release
	}
}

fn (r &Run) send(result Result) {
	if !isnil(r.report) {
		r.report(result)
	}
}

fn (mut r Run) emit_failed(ctx context.Context, result Result) {
	r.emit(ctx, TaskFailed{
		result: result
	})
}

// report_failure reports a task's error as the application ctx carries
// reports the errors that are its fault. A command or program that exited
// with a status other than 0 is only logged, as is every error when ctx
// carries no application.
fn (r &Run) report_failure(ctx context.Context, err IError) {
	kind := log.attr('type', err.type_name())
	if err is ExitError {
		r.schedule.config.logger.error(log.with_logged_error(ctx, err), err.msg(), kind)
		return
	}
	log.report(ctx, r.schedule.config.logger, err, kind)
}

// admit checks a task's windows, when and skip checks, and locks, and
// returns whether it runs and what releases its overlap lock.
fn (mut r Run) admit(ctx context.Context, i int, task &Task) !(bool, fn (ctx context.Context) !) {
	mut release := fn (_ context.Context) ! {}
	passes := task.passes(ctx, r.minute)!
	if !passes {
		return false, release
	}
	if task.overlap_for > 0 {
		overlap := r.schedule.config.cache.lock(task.overlap_key(), task.overlap_for)
		if !overlap.acquire(ctx)! {
			return false, release
		}
		release = fn [overlap] (ctx context.Context) ! {
			overlap.release(ctx)!
		}
	}
	if task.on_one_runner {
		won := r.elect(ctx, i, task) or {
			release(ctx) or {}
			return err
		}
		if !won {
			release(ctx)!
			return false, release
		}
	}
	return true, release
}

fn (mut r Run) elect(ctx context.Context, i int, task &Task) !bool {
	r.mu.lock()
	if won := r.won[i] {
		r.mu.unlock()
		return won
	}
	r.mu.unlock()
	name := '${task.lock_name()}:${r.minute.unix() / 60}'
	won := r.schedule.config.cache.lock(name, time.hour).acquire(ctx)!
	r.mu.lock()
	r.won[i] = won
	r.mu.unlock()
	return won
}

// emit dispatches an event, and reports whether a listener failed.
fn (r &Run) emit[E](ctx context.Context, e E) bool {
	mut events := r.schedule.config.events
	if isnil(events) {
		events = event.dispatcher_of(ctx) or { return false }
	}
	events.dispatch(ctx, e) or {
		r.schedule.config.logger.error(log.with_logged_error(ctx, err), err.msg(), log.attr('event',
			typeof[E]().name))
		return true
	}
	return false
}

fn (t &Task) passes(ctx context.Context, minute time.Time) !bool {
	for w in t.windows {
		if !w.admits(minute) {
			return false
		}
	}
	for check in t.whens {
		if !recovered_bool(ctx, check)! {
			return false
		}
	}
	for check in t.skips {
		if recovered_bool(ctx, check)! {
			return false
		}
	}
	return true
}

fn (t &Task) execute(ctx context.Context, config Config) Result {
	started := time.now()
	mut code := 0
	mut failure := ?IError(none)
	for before in t.befores {
		safely(ctx, before) or {
			failure = err
			break
		}
	}
	if failure == none {
		code = t.perform(ctx, config) or {
			failure = err
			if err is ExitError {
				err.code
			} else {
				-1
			}
		}
	}
	if failure != none && code == 0 {
		code = -1
	}
	mut result := Result{
		task:      t.info()
		exit_code: code
		err:       failure
		duration:  time.since(started)
		output:    if t.output != '' { config.path(t.output) } else { '' }
	}
	mut hook_err := ?IError(none)
	for h in t.afters {
		if !h.on(result.succeeded()) {
			continue
		}
		run := h.run
		done := result
		safely(ctx, fn [run, done] (ctx context.Context) ! {
			run(ctx, done)!
		}) or {
			config.logger.error(log.with_logged_error(ctx, err), err.msg())
			if hook_err == none {
				hook_err = err
			}
		}
	}
	if result.err == none && hook_err != none {
		result = Result{
			...result
			err: hook_err
		}
	}
	return result
}

// perform runs the task's work, and returns its exit code.
fn (t &Task) perform(ctx context.Context, config Config) !int {
	match t.kind {
		.function {
			safely(ctx, t.run)!
			return 0
		}
		.job {
			t.dispatch(ctx, t.connection, t.queue)!
			return 0
		}
		else {}
	}
	mut code := 0
	mut text := ''
	if t.kind == .command {
		mut words := [t.command]
		words << t.args
		ran := config.run_command(ctx, words)!
		code, text = ran.code, ran.output
	} else {
		mut line := t.command
		if t.kind == .program {
			mut words := [t.command]
			words << t.args
			line = quoted(words).join(' ')
		}
		dir := if config.base_path == '' { '.' } else { config.base_path }
		// The output of both streams goes to the task's output, as Go's
		// exec.Cmd with one writer for both.
		// The program continues the task's trace from TRACEPARENT.
		mut exports := ''
		for name, value in tracing.env(ctx) {
			exports += 'export ${name}=${quoted([value])[0]}; '
		}
		code, text = run_shell('cd ' + quoted([dir])[0] + ' && (' + exports + line + ')')
	}
	t.write_output(config, text)!
	if code != 0 {
		return ExitError{
			code: code
		}
	}
	return 0
}

fn (t &Task) write_output(config Config, text string) ! {
	if t.output == '' {
		if !isnil(config.output) && text != '' {
			config.output(text)
		}
		return
	}
	path := config.path(t.output)
	if t.append_output {
		mut f := os.open_append(path)!
		defer {
			f.close()
		}
		f.write_string(text)!
		return
	}
	os.write_file(path, text)!
}

fn (c Config) path(name string) string {
	if os.is_abs_path(name) {
		return name
	}
	return os.join_path(c.base_path, name)
}

// ExitError is a command, program or shell command that exited with a
// status other than 0.
pub struct ExitError {
	Error
pub:
	code int
}

pub fn (e ExitError) msg() string {
	if e.code < 0 {
		return 'schedule: a signal ended the process'
	}
	return 'schedule: the process exited with status ${e.code}'
}

// PanicError is a task's function, check or hook that panicked.
pub struct PanicError {
	Error
pub:
	value string
}

pub fn (e PanicError) msg() string {
	return 'panic: ${e.value}'
}

@[heap]
struct Outcome {
mut:
	err  ?IError
	flag bool
}

fn run_guarded(work fn (ctx context.Context) !, ctx context.Context, mut out Outcome) {
	defer {
		if msg := recover() {
			out.err = PanicError{
				value: msg.str()
			}
		}
	}
	work(ctx) or { out.err = err }
}

fn check_guarded(check fn (ctx context.Context) !bool, ctx context.Context, mut out Outcome) {
	defer {
		if msg := recover() {
			out.err = PanicError{
				value: msg.str()
			}
		}
	}
	out.flag = check(ctx) or {
		out.err = err
		false
	}
}

fn safely(ctx context.Context, work fn (ctx context.Context) !) ! {
	mut out := &Outcome{}
	run_guarded(work, ctx, mut out)
	if err := out.err {
		return err
	}
}

fn recovered_bool(ctx context.Context, check fn (ctx context.Context) !bool) !bool {
	mut out := &Outcome{}
	check_guarded(check, ctx, mut out)
	if err := out.err {
		return err
	}
	return out.flag
}

// Listed is a task as schedule:list shows it.
pub struct Listed {
	TaskInfo
pub:
	next                time.Time
	has_next            bool
	without_overlapping bool
	locked              bool
	named               bool
}

// list describes the tasks with when each runs next after now.
pub fn (s &Schedule) list(ctx context.Context, now time.Time) ![]Listed {
	mut listed := []Listed{}
	for each in s.tasks {
		next, ok := each.next(now)
		mut locked := false
		if each.overlap_for > 0 {
			locked = s.locked(ctx, each)!
		}
		listed << Listed{
			TaskInfo:            each.info()
			next:                next
			has_next:            ok
			without_overlapping: each.overlap_for > 0
			locked:              locked
			named:               each.named
		}
	}
	return listed
}

// clear_locks releases the overlap locks of the tasks, and returns the
// names of those it released, as schedule:clear-cache does.
pub fn (s &Schedule) clear_locks(ctx context.Context) ![]string {
	mut cleared := []string{}
	mut seen := map[string]bool{}
	for each in s.tasks {
		if each.overlap_for == 0 {
			continue
		}
		key := each.overlap_key()
		if key in seen {
			continue
		}
		seen[key] = true
		if !s.locked(ctx, each)! {
			continue
		}
		s.config.cache.restore_lock(key, '').force_release(ctx)!
		cleared << each.name
	}
	return cleared
}

fn (s &Schedule) locked(ctx context.Context, task &Task) !bool {
	return s.config.cache.restore_lock(task.overlap_key(), '').is_locked(ctx)
}

// run_shell runs a script with sh, and returns its exit code, -1 when a
// signal ended it, and what it wrote to either stream.
fn run_shell(script string) (int, string) {
	mut p := os.new_process('/bin/sh')
	// The shell's own messages, such as a cd that failed, join the output.
	p.set_args(['-c', 'exec 2>&1; ' + script])
	p.set_redirect_stdio()
	p.run()
	if p.pid <= 0 {
		return 127, p.err
	}
	os.fd_close(p.stdio_fd[0])
	mut out := []u8{}
	for {
		chunk, n := os.fd_read(p.stdio_fd[1], 4096)
		if n <= 0 {
			break
		}
		out << chunk.bytes()
	}
	p.wait()
	code := if p.status == .aborted { -1 } else { p.code }
	p.close()
	return code, out.bytestr()
}

// trace_summary describes the exit by its status, without the program's
// output.
pub fn (e ExitError) trace_summary() tracing.TraceSummary {
	if e.code < 0 {
		return tracing.TraceSummary{'signal', 'the process exited with a signal'}
	}
	return tracing.TraceSummary{e.code.str(), 'exited with code ${e.code}'}
}
