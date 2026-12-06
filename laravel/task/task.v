// Module task runs functions at the same time, within a time limit, or in
// threads of their own, keeping the caller's context in each, after the Go
// port's task package:
//
//	mut users := task.start[i64](r, fn (ctx context.Context) !i64 { return db.table('users').count(ctx) })
//	mut orders := task.start[i64](r, fn (ctx context.Context) !i64 { return db.table('orders').count(ctx) })
//
//	user_count := users.wait()!
//	order_count := orders.wait()!
//
// run runs functions at the same time and waits for them all, both runs
// two that return values, Group collects a changing set, map and each work
// through a list with a limit on how many run at once, first races
// functions, timeout bounds how long one may run, sleep pauses until the
// context ends, and start starts work that Task.wait collects later.
//
// Each function receives a context with the caller's values, such as the
// application, the signed-in user and the trace, so the database, the
// cache and the HTTP client work as they do in the caller. A panic in a
// function is recovered and returned as a web.PanicError, which answers
// with a 500 instead of stopping the process.
//
// Inside a database transaction, the functions still run at the same
// time, and their queries take turns on the transaction's connection.
//
// For work no caller waits for, use laravel.background, which the server
// waits for when it shuts down.
module task

import context
import sync
import time
import laravel.db
import laravel.log
import laravel.web

// Work is a function that task runs.
pub type Work = fn (ctx context.Context) !

// run runs the functions at the same time, waits for them all to return,
// and returns the first error:
//
//	task.run(r, fn [mut user, id] (ctx context.Context) ! {
//		user = model.find[models.User](ctx, id)!
//	}, fn [mut orders, id] (ctx context.Context) ! {
//		orders = model.query[models.Order]().where_eq('user_id', id).get(ctx)!
//	})!
//
// When one function fails, run cancels the context of the others with its
// error as the cause, so they can stop early. run returns only once every
// function has, so what they wrote can be read once it does.
pub fn run(ctx context.Context, works ...Work) ! {
	mut g := new_group(ctx)
	for work in works {
		g.start(work)
	}
	g.wait()!
}

// both runs work_a and work_b at the same time and returns both values once
// both are done. When either fails or panics, both cancels the other's
// context with its error as the cause, waits for both, and returns the
// first error:
//
//	name, count := task.both[string, int](r, find_name, count_orders)!
pub fn both[A, B](ctx context.Context, work_a fn (ctx context.Context) !A, work_b fn (ctx context.Context) !B) !(A, B) {
	mut a := &Kept[A]{}
	mut b := &Kept[B]{}
	run(ctx, fn [mut a, work_a] [A](ctx context.Context) ! {
		a.value = work_a(ctx)!
	}, fn [mut b, work_b] [B](ctx context.Context) ! {
		b.value = work_b(ctx)!
	})!
	return a.value, b.value
}

// Kept holds a value a thread computes.
@[heap]
struct Kept[T] {
mut:
	value T
}

// Group runs a changing set of functions at the same time, cancels them
// all at the first error, and returns a panic as a web.PanicError. Make one
// with new_group, add functions with Group.start, and wait for them with
// Group.wait:
//
//	mut g := task.new_group(r)
//	g.start(sync_contacts)
//	if include_billing {
//		g.start(sync_invoices)
//	}
//	g.wait() or { return web.fail(err) }
@[heap]
pub struct Group {
mut:
	ctx    context.Context
	cancel context.CancelCauseFunc = unsafe { nil }
	wg     &sync.WaitGroup         = sync.new_waitgroup()
	mu     &sync.Mutex             = sync.new_mutex()
	first  ?IError
}

// new_group returns a Group in ctx. Always call Group.wait, which waits
// for every function and releases the group's context.
pub fn new_group(ctx context.Context) &Group {
	mut parent := ctx
	gctx, cancel := context.with_cancel_cause(mut parent)
	return &Group{
		ctx:    gctx
		cancel: cancel
	}
}

// start starts work in a thread of the group, as the Go port's Group.Go;
// go is a V keyword. Its context is canceled when a
// function of the group fails or panics.
pub fn (mut g Group) start(work Work) {
	g.wg.add(1)
	spawn group_run(mut g, work)
}

fn group_run(mut g Group, work Work) {
	defer {
		g.wg.done()
	}
	safely(g.ctx, work) or { g.fail(err) }
}

fn (mut g Group) fail(err IError) {
	g.mu.lock()
	defer {
		g.mu.unlock()
	}
	if g.first == none {
		g.first = err
		g.cancel(err)
	}
}

// wait waits for every function the group started, releases its context,
// and returns the first error.
pub fn (mut g Group) wait() ! {
	g.wg.wait()
	g.cancel(none)
	g.mu.lock()
	failed := g.first
	g.mu.unlock()
	if err := failed {
		return err
	}
}

// map_items calls work with each of items, with at most limit calls at
// once, and returns the results in the items' order. Use it to fan work
// out, such as fetching pages of an API, without flooding the service:
//
//	pages := task.map_items(r, orgs, 5, fn (ctx context.Context, org string) !string {
//		return httpclient.url_parameters('org', org).get(ctx, 'https://api.github.com/orgs/{org}')!.text()
//	})!
//
// When a call fails, map_items starts no more, cancels the context of the
// calls still running, waits for them, and returns the first error. It
// panics when limit is less than 1. The Go port calls it Map; map is a V
// keyword.
pub fn map_items[T, R](ctx context.Context, items []T, limit int, work fn (ctx context.Context, item T) !R) ![]R {
	if limit < 1 {
		panic('task.map_items: the limit is ${limit}, but it must be at least 1, such as 5')
	}
	mut results := &Results[R]{
		values: []R{len: items.len}
	}
	mut g := new_group(ctx)
	mut next := &Next{}
	workers := if limit < items.len { limit } else { items.len }
	for _ in 0 .. workers {
		g.start(fn [ctx, items, work, mut results, mut next] [T, R](gctx context.Context) ! {
			for {
				i := next.take()
				if i >= items.len {
					return
				}
				// The caller's context ended, or a call failed.
				if err := canceled(ctx) {
					return err
				}
				if err := canceled(gctx) {
					return err
				}
				item := items[i]
				value := run_value[R](gctx, fn [work, item] [T, R](ctx context.Context) !R {
					return work(ctx, item)
				})!
				results.set(i, value)
			}
		})
	}
	g.wait()!
	return results.values
}

// Results holds the values of map_items by their items' places.
@[heap]
struct Results[R] {
mut:
	mu     &sync.Mutex = sync.new_mutex()
	values []R
}

fn (mut r Results[R]) set(i int, value R) {
	r.mu.lock()
	r.values[i] = value
	r.mu.unlock()
}

// Next counts out the places of map_items' items.
@[heap]
struct Next {
mut:
	mu &sync.Mutex = sync.new_mutex()
	n  int
}

fn (mut n Next) take() int {
	n.mu.lock()
	defer {
		n.mu.unlock()
	}
	i := n.n
	n.n++
	return i
}

// each calls work with each of items, with at most limit calls at once,
// stopping at the first error as map_items does:
//
//	task.each(r, emails, 5, fn (ctx context.Context, email string) ! {
//		mail.to(email).send(ctx, Welcome{})!
//	})!
//
// It panics when limit is less than 1.
pub fn each[T](ctx context.Context, items []T, limit int, work fn (ctx context.Context, item T) !) ! {
	if limit < 1 {
		panic('task.each: the limit is ${limit}, but it must be at least 1, such as 5')
	}
	map_items[T, bool](ctx, items, limit, fn [work] [T](ctx context.Context, item T) !bool {
		work(ctx, item)!
		return true
	})!
}

// Outcome is how a function of first or timeout returned.
struct Outcome[T] {
	value T
	err   ?IError
}

// first runs the functions at the same time and returns what the first to
// return returned, such as racing a service and its backup:
//
//	rates := task.first[Rates](r, primary.latest_rates, backup.latest_rates)!
//
// The first to return wins, even with an error. first then cancels the
// others' context and returns without waiting for them. It panics when no
// function is given.
pub fn first[T](ctx context.Context, works ...fn (ctx context.Context) !T) !T {
	if works.len == 0 {
		panic('task.first: pass at least one function')
	}
	mut parent := ctx
	fctx, cancel := context.with_cancel(mut parent)
	defer {
		cancel()
	}
	finished := chan Outcome[T]{cap: works.len}
	for work in works {
		spawn fn [fctx, work, finished] [T]() {
			value := run_value[T](fctx, work) or {
				finished <- Outcome[T]{
					err: err
				}
				return
			}
			finished <- Outcome[T]{
				value: value
			}
		}()
	}
	won := <-finished
	if err := won.err {
		return err
	}
	return won.value
}

// timeout runs work with a context that ends after limit, and returns what
// work returns, or a TimeoutError when the limit comes first:
//
//	rates := task.timeout[Rates](r, 3 * time.second, fetch_rates) or {
//		if err is task.TimeoutError {
//			// Fall back to the rates in the cache...
//		}
//	}
//
// A handler that fails with a TimeoutError answers with 504 Gateway
// Timeout. At the limit, timeout cancels work's context and returns without
// waiting for it.
pub fn timeout[T](ctx context.Context, limit time.Duration, work fn (ctx context.Context) !T) !T {
	mut parent := ctx
	limited, cancel := context.with_timeout_cause(mut parent, limit, TimeoutError{
		limit: limit
	})
	defer {
		cancel()
	}
	finished := chan Outcome[T]{cap: 1}
	spawn fn [limited, work, finished] [T]() {
		value := run_value[T](limited, work) or {
			finished <- Outcome[T]{
				err: err
			}
			return
		}
		finished <- Outcome[T]{
			value: value
		}
	}()
	mut l := limited
	done := l.done()
	select {
		outcome := <-finished {
			if err := outcome.err {
				return timeout_of(ctx, limited, err)
			}
			return outcome.value
		}
		_ := <-done {
			return ended_cause(ctx, limited)
		}
	}
	return ended_cause(ctx, limited)
}

// ended_cause returns why limited ended: the caller's cause when the
// caller's context ended, and the limit's otherwise.
fn ended_cause(caller context.Context, limited context.Context) IError {
	if err := canceled(caller) {
		return err
	}
	return context.cause(limited)
}

// timeout_of returns err, or the context's cause when err is the context
// ending, so work that returns ctx.err() at the limit reads as a timeout.
fn timeout_of(caller context.Context, limited context.Context, err IError) IError {
	mut c := limited
	ended := c.err()
	if ended !is none && err.msg() == ended.msg() {
		return ended_cause(caller, limited)
	}
	return err
}

// TimeoutError reports that work timeout started didn't finish within its
// limit. A handler that returns it answers with 504 Gateway Timeout.
pub struct TimeoutError {
	Error
pub:
	// limit is how long the work could take.
	limit time.Duration
}

pub fn (e TimeoutError) msg() string {
	return "task: the work didn't finish within ${log.duration_text(e.limit)}"
}

// code is 504 Gateway Timeout.
pub fn (e TimeoutError) code() int {
	return 504
}

// timeout reports true, as a network timeout does.
pub fn (e TimeoutError) timeout() bool {
	return true
}

// sleep pauses for d, such as between calls to a rate-limited API. When
// ctx ends first, sleep returns at once with the context's cause:
//
//	task.sleep(ctx, 500 * time.millisecond)!
pub fn sleep(ctx context.Context, d time.Duration) ! {
	mut c := ctx
	done := c.done()
	select {
		_ := <-done {
			return context.cause(ctx)
		}
		d {
			return
		}
	}
}

// Task is a function running in a thread start started. Task.wait collects
// what it returned.
@[heap]
pub struct Task[T] {
mut:
	mu       &sync.Mutex = sync.new_mutex()
	done     chan bool   = chan bool{}
	finished bool
	value    T
	err      ?IError
}

// start starts work in a thread of its own and returns at once, so the
// caller can do other work and collect the result later with Task.wait:
//
//	mut orders := task.start[i64](r, count_orders)
//	users := db.table('users').count(r)!
//	count := orders.wait()!
//
// work's context has ctx's values and ends with it, so it stops when the
// request ends. Its errors aren't reported: check Task.wait's. A task that
// nothing waits for keeps running, and the server doesn't wait for it when
// it shuts down; use laravel.background for that. The Go port calls it Go;
// go is a V keyword.
pub fn start[T](ctx context.Context, work fn (ctx context.Context) !T) &Task[T] {
	mut t := &Task[T]{}
	spawn go_run[T](ctx, work, mut t)
	return t
}

fn go_run[T](ctx context.Context, work fn (ctx context.Context) !T, mut t Task[T]) {
	value := run_value[T](ctx, work) or {
		t.mu.lock()
		t.err = err
		t.finished = true
		t.mu.unlock()
		t.done.close()
		return
	}
	t.mu.lock()
	t.value = value
	t.finished = true
	t.mu.unlock()
	t.done.close()
}

// wait waits for the task's function to return, and returns what it
// returned. A panic in the function is a web.PanicError. wait may be
// called more than once, and from several threads.
pub fn (mut t Task[T]) wait() !T {
	_ := <-t.done
	t.mu.lock()
	defer {
		t.mu.unlock()
	}
	if err := t.err {
		return err
	}
	return t.value
}

// run_value runs work as work of its own in ctx's transaction, if it has
// one, and returns a panic in it as a web.PanicError.
fn run_value[T](ctx context.Context, work fn (ctx context.Context) !T) !T {
	mut kept := &Kept[T]{}
	safely(ctx, fn [mut kept, work] [T](ctx context.Context) ! {
		kept.value = work(ctx)!
	})!
	return kept.value
}

// Ran is how a function ended: recover() only works directly in a defer
// block, so safely_into writes it here.
@[heap]
struct Ran {
mut:
	err ?IError
}

// safely runs work as work of its own in ctx's transaction, if it has one,
// and returns a panic in it as a web.PanicError.
fn safely(ctx context.Context, work Work) ! {
	mut ran := &Ran{}
	safely_into(db.concurrent(ctx), work, mut ran)
	if err := ran.err {
		return err
	}
}

fn safely_into(ctx context.Context, work Work, mut ran Ran) {
	defer {
		if msg := recover() {
			ran.err = web.PanicError{
				message: msg.str()
			}
		}
	}
	work(ctx) or { ran.err = err }
}

// canceled returns the cause of a context that ended, or none.
fn canceled(ctx context.Context) ?IError {
	mut c := ctx
	if c.err() is none {
		return none
	}
	return context.cause(ctx)
}
