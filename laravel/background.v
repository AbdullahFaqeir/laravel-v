module laravel

import context
import sync
import time
import laravel.db
import laravel.log
import laravel.tracing
import laravel.web

// Background work runs in a thread of its own after the request, command
// or job that starts it has moved on, as the Go port's laravel.Background:
//
//	laravel.background(r, fn (ctx context.Context) ! {
//		webhooks.notify(ctx, order)!
//	})
//
// It runs with the values of the context that starts it (its request ID,
// its logged values) but neither its cancellation nor its transaction.
// Started inside a database transaction, it waits until the outermost
// transaction commits, and doesn't run if it rolls back. Its error, or its
// panic, is reported, with the request's method and path when a request
// started it. A command waits for its background work before it exits,
// and the server and workers wait for theirs when they stop, for up to
// SERVER_SHUTDOWN_TIMEOUT; work still running then has its context
// canceled with a web.ShutdownError, and isn't reported.
pub fn background(ctx context.Context, work fn (ctx context.Context) !) {
	mut group := background_of(ctx) or {
		panic('laravel.background needs the application\'s context, but ctx doesn\'t carry it: pass the request, the ctx your command or job received, or client.context() in a test')
	}
	mut attrs := []log.Attr{}
	mut parent := ctx
	if ctx is &web.Request {
		// The request ends before the work does, so the work keeps the
		// request's context and what its report needs.
		attrs = [log.attr('method', ctx.method), log.attr('path', ctx.path)]
		parent = ctx.ctx
	}
	db.after_commit(parent, fn [mut group, work, attrs] (ctx context.Context) ! {
		group.start(ctx, fn [work, attrs] (ctx context.Context) {
			run_reported(ctx, work, attrs, 'background', false)
		})
	}) or { web.report(parent, err, ...attrs) }
}

// run_reported runs work, in a span named name, and reports its error or
// its panic, unless the shutdown cut it off, as the Go port's runSpan.
// The span is a child of ctx's span, or with root, the start of a trace
// when ctx has none, as a tick's is.
fn run_reported(ctx context.Context, work fn (ctx context.Context) !, attrs []log.Attr, name string, root bool) {
	mut run_ctx := ctx
	mut span := ?tracing.Span(none)
	traced := if root { tracing.tracer_of(ctx) } else { tracing.child(ctx) }
	if mut tracer := traced {
		sctx, s := tracer.start(ctx, name, .internal, time.now(), [])
		run_ctx = sctx
		span = s
	}
	mut out := Recovered{}
	run_recovered(work, run_ctx, mut out)
	mut failed := out.err
	if err := failed {
		if ended_by_shutdown(run_ctx) {
			failed = none
		} else {
			web.report(run_ctx, err, ...attrs)
		}
	}
	if mut s := span {
		s.end(failed)
	}
}

// Recovered is how work ended: recover() only works directly in a defer
// block, so a run writes its outcome here.
struct Recovered {
mut:
	err ?IError
}

fn run_recovered(work fn (ctx context.Context) !, ctx context.Context, mut out Recovered) {
	defer {
		if msg := recover() {
			out.err = web.PanicError{
				message: msg.str()
			}
		}
	}
	work(ctx) or { out.err = err }
}

// ended_by_shutdown reports whether the shutdown canceled ctx.
fn ended_by_shutdown(ctx context.Context) bool {
	mut c := ctx
	if c.err() is none {
		return false
	}
	return context.cause(ctx) is web.ShutdownError
}

const background_key = 'laravel.background'

fn background_of(ctx context.Context) ?&BackgroundGroup {
	v := ctx.value(background_key) or { return none }
	if v is &BackgroundGroup {
		return v
	}
	return none
}

// BackgroundGroup is an application's background work in progress, as the
// Go port's group.
@[heap]
struct BackgroundGroup {
mut:
	mu      &sync.Mutex = sync.new_mutex()
	running int
	// cancels cut off the work in progress, by its number.
	cancels map[int]context.CancelCauseFunc
	next    int
	cut_off bool
}

// start runs work in a thread with parent's values, and a context that
// the shutdown cancels.
fn (mut g BackgroundGroup) start(parent context.Context, work fn (ctx context.Context)) {
	mut detached := db.without_cancel(db.outside(parent))
	ctx, cancel := context.with_cancel_cause(mut detached)
	g.mu.lock()
	g.running++
	id := g.next
	g.next++
	g.cancels[id] = cancel
	cut := g.cut_off
	g.mu.unlock()
	if cut {
		cancel(web.ShutdownError{})
	}
	spawn fn [mut g, id, ctx, cancel, work] () {
		work(ctx)
		cancel(none)
		g.done(id)
	}()
}

fn (mut g BackgroundGroup) done(id int) {
	g.mu.lock()
	g.running--
	g.cancels.delete(id)
	g.mu.unlock()
}

fn (mut g BackgroundGroup) count() int {
	g.mu.lock()
	defer {
		g.mu.unlock()
	}
	return g.running
}

// wait waits until no work runs, and reports whether none does, or until
// the deadline passes.
fn (mut g BackgroundGroup) wait(deadline ?time.Time) bool {
	for {
		if g.count() == 0 {
			return true
		}
		if until := deadline {
			if time.now() >= until {
				return false
			}
		}
		time.sleep(2 * time.millisecond)
	}
	return false
}

// finish waits for the work in progress until the deadline, then cuts off
// what still runs and gives it a second to end. It reports whether it cut
// any off.
fn (mut g BackgroundGroup) finish(deadline time.Time) bool {
	if g.wait(deadline) {
		return false
	}
	g.mu.lock()
	g.cut_off = true
	cancels := g.cancels.values()
	g.mu.unlock()
	for cancel in cancels {
		cancel(web.ShutdownError{})
	}
	g.wait(time.now().add(time.second))
	g.mu.lock()
	g.cut_off = false
	g.mu.unlock()
	return true
}

// wait_background waits until the application's background work is done,
// or ctx ends, as the Go port's App.WaitBackground.
pub fn (a &Application) wait_background(ctx context.Context) ! {
	mut group := background_of(a.base) or { return }
	for {
		if group.count() == 0 {
			return
		}
		mut c := ctx
		if c.err() !is none {
			return c.err()
		}
		time.sleep(2 * time.millisecond)
	}
}

// wait_for_background waits for the work a command started, until the
// shutdown timeout, and warns when it cut some off.
fn (a &Application) wait_for_background(warn fn (msg string)) {
	mut group := background_of(a.base) or { return }
	timeout := time.Duration(a.app.config.server.shutdown_timeout) * time.second
	if group.finish(time.now().add(timeout)) {
		warn('Stopped background work still in progress after ${duration_text(timeout)}.')
	}
}

fn duration_text(d time.Duration) string {
	return log.duration_text(d)
}
