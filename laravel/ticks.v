module laravel

import context
import rand
import sync.stdatomic
import time
import laravel.log

// HostKind is the kind of process a tick runs in.
pub enum HostKind {
	none_
	server
	worker
	command
}

// Host is the process a tick runs in, as the Go port's laravel.Host: the
// server, a queue worker (with its connection and queues) or a
// long-running command (with its name).
pub struct Host {
pub:
	kind       HostKind
	connection string
	queues     []string
	command    string
}

pub fn (h Host) is_server() bool {
	return h.kind == .server
}

pub fn (h Host) is_worker() bool {
	return h.kind == .worker
}

pub fn (h Host) is_command() bool {
	return h.kind == .command
}

const host_key = 'laravel.host'

struct HostBox {
	host Host
}

fn with_host(ctx context.Context, host Host) context.Context {
	return context.with_value(ctx, host_key, context.Any(&HostBox{Host{
		...host
		queues: host.queues.clone()
	}}))
}

// current_host returns the process the context's work runs in: the server
// for a request, the worker for a job, the command for a long-running
// command that runs ticks, and each one's ticks; none for the rest.
pub fn current_host(ctx context.Context) ?Host {
	v := ctx.value(host_key) or { return none }
	if v is &HostBox {
		if v.host.kind == .none_ {
			return none
		}
		return Host{
			...v.host
			queues: v.host.queues.clone()
		}
	}
	return none
}

// Tick is work the server, each queue worker and each long-running command
// that asks for them run again and again, as the Go port's laravel.Tick:
// flushing counters it buffers, refreshing a cache it holds in memory.
//
//	ticks: [laravel.Tick{
//		name:  'flush-view-counts'
//		every: 10 * time.second
//		run:   fn (ctx context.Context) ! { counts.flush(ctx)! }
//	}]
//
// It waits `every` between the end of a run and the start of the next, up
// to `jitter` more or less, and runs at once when it starts with
// `immediately`, and once more when its process stops with
// `run_on_shutdown`. `when` picks the processes it runs in. A run's error
// or panic is reported with tick=<name>.
pub struct Tick {
pub:
	name            string
	every           time.Duration
	jitter          time.Duration
	immediately     bool
	run_on_shutdown bool
	when            fn (host Host) bool        = unsafe { nil }
	run             fn (ctx context.Context) ! = unsafe { nil }
}

// check_ticks reports ticks that can't run.
fn check_ticks(ticks []Tick) []string {
	mut problems := []string{}
	mut names := map[string]bool{}
	for tick in ticks {
		problem := if tick.name == '' {
			'has no name: give it one, such as flush-view-counts'
		} else if tick.name in names {
			'has the name of another tick: give each a name of its own'
		} else if isnil(tick.run) {
			'has no run function'
		} else if tick.every <= 0 {
			'needs an interval longer than zero in every'
		} else if tick.jitter < 0 || tick.jitter >= tick.every {
			'has a jitter of ${duration_text(tick.jitter)}, which must be shorter than its interval of ${duration_text(tick.every)}'
		} else {
			''
		}
		names[tick.name] = true
		if problem != '' {
			problems << 'laravel: the tick "${tick.name}" ${problem}'
		}
	}
	return problems
}

// wait is how long the tick waits before its next run: every, give or
// take up to its jitter.
fn (t Tick) wait() time.Duration {
	if t.jitter <= 0 {
		return t.every
	}
	return t.every - t.jitter + time.Duration(rand.i64n(2 * i64(t.jitter) + 1) or { 0 })
}

fn (t Tick) runs_on(host Host) bool {
	if isnil(t.when) {
		return true
	}
	return t.when(Host{
		...host
		queues: host.queues.clone()
	})
}

// Ticking is the ticks of one process, running until stop.
@[heap]
pub struct Ticking {
mut:
	stop    &stdatomic.AtomicVal[bool] = stdatomic.new_atomic(false)
	running &stdatomic.AtomicVal[int]  = stdatomic.new_atomic(0)
}

fn (mut t Ticking) stopped() bool {
	return t.stop.load()
}

// done reports whether every tick's loop has ended.
fn (mut t Ticking) done() bool {
	return t.running.load() == 0
}

// start_ticks starts the ticks of a process, which run until the Ticking
// it returns stops.
fn (a &Application) start_ticks(host Host) &Ticking {
	mut ticking := &Ticking{}
	for tick in a.ticks {
		ticking.running.add(1)
		spawn a.tick_loop(tick, host, mut ticking)
	}
	return ticking
}

fn (a &Application) tick_loop(tick Tick, host Host, mut ticking Ticking) {
	defer {
		ticking.running.sub(1)
	}
	mut wait := if tick.immediately { time.Duration(0) } else { tick.wait() }
	for {
		until := time.now().add(wait)
		for time.now() < until {
			if ticking.stopped() {
				return
			}
			left := until - time.now()
			time.sleep(if left < 5 * time.millisecond { left } else { 5 * time.millisecond })
		}
		if ticking.stopped() {
			return
		}
		if tick.runs_on(host) {
			mut finished := a.start_tick(tick, host)
			for !finished.load() {
				time.sleep(2 * time.millisecond)
			}
		}
		wait = tick.wait()
	}
}

// start_tick runs a tick once as background work, and returns a flag that
// turns true when the run ends.
fn (a &Application) start_tick(tick Tick, host Host) &stdatomic.AtomicVal[bool] {
	mut finished := stdatomic.new_atomic(false)
	mut group := background_of(a.base) or {
		finished.store(true)
		return finished
	}
	ctx := with_host(log.with_entry(a.base, log.attr('tick', tick.name)), host)
	work := tick.run
	name := tick.name
	group.start(ctx, fn [work, name, mut finished] (ctx context.Context) {
		run_reported(ctx, work, []log.Attr{}, name, true)
		finished.store(true)
	})
	return finished
}

fn (a &Application) run_shutdown_ticks(host Host) {
	for tick in a.ticks {
		if tick.run_on_shutdown && tick.runs_on(host) {
			a.start_tick(tick, host)
		}
	}
}

// finish_ticks stops a process's ticks: it waits for their loops and the
// background work, runs the ticks that run on shutdown, and cuts off what
// still runs when the shutdown timeout ends.
fn (a &Application) finish_ticks(mut ticking Ticking, host Host, warn fn (msg string)) {
	ticking.stop.store(true)
	timeout := time.Duration(a.app.config.server.shutdown_timeout) * time.second
	deadline := time.now().add(timeout)
	for !ticking.done() && time.now() < deadline {
		time.sleep(2 * time.millisecond)
	}
	mut group := background_of(a.base) or { return }
	if group.wait(deadline) {
		a.run_shutdown_ticks(host)
	}
	if group.finish(deadline) {
		warn('Stopped background work still in progress after ${duration_text(timeout)}.')
	}
}

// ticks returns the application's ticks.
pub fn (a &Application) ticks() []Tick {
	return a.ticks.clone()
}

// run_tick runs a tick once, as its process would, and waits for it: for
// a test of the tick.
pub fn (a &Application) run_tick(name string, host Host) ! {
	for tick in a.ticks {
		if tick.name == name {
			mut finished := a.start_tick(tick, host)
			for !finished.load() {
				time.sleep(2 * time.millisecond)
			}
			return
		}
	}
	return error('laravel: there is no tick named "${name}"')
}
