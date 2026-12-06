module task

// The Go port's task_test.go. Its tests on synctest's fake clock run here
// on the real clock, with margins; its test in an application's handler is
// in laraveltest/task_test.v.
import context
import os
import sync
import time
import laravel.db
import laravel.db.sqlite
import laravel.web

const scope_key = 'task_test.scope'

@[heap]
struct Seen {
mut:
	mu     &sync.Mutex = sync.new_mutex()
	values []string
	n      int
}

fn (mut s Seen) add(value string) {
	s.mu.lock()
	s.values << value
	s.mu.unlock()
}

fn (mut s Seen) all() []string {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	return s.values.clone()
}

fn (mut s Seen) step(delta int) int {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	s.n += delta
	return s.n
}

fn test_run_runs_the_functions_at_the_same_time() {
	ctx := context.with_value(context.background(), scope_key, context.Any('scope'))
	mut started := sync.new_waitgroup()
	started.add(2)
	mut seen := &Seen{}
	run(ctx, fn [mut started, mut seen] (ctx context.Context) ! {
		started.done()
		started.wait()
		v := ctx.value(scope_key) or { context.Any('') }
		seen.add(if v is string { v } else { '' })
	}, fn [mut started, mut seen] (ctx context.Context) ! {
		started.done()
		started.wait()
		v := ctx.value(scope_key) or { context.Any('') }
		seen.add(if v is string { v } else { '' })
	})!
	assert seen.all() == ['scope', 'scope']
}

struct Declined {
	Error
}

fn (e Declined) msg() string {
	return 'the card was declined'
}

fn test_run_stops_the_others_at_the_first_error() {
	mut seen := &Seen{}
	run(context.background(), fn [mut seen] (ctx context.Context) ! {
		mut c := ctx
		_ := <-c.done()
		seen.add(context.cause(ctx).msg())
		return c.err()
	}, fn (_ context.Context) ! {
		return Declined{}
	}) or {
		assert err is Declined, 'run returned ${err}, want the failing function\'s error'
		assert seen.all() == ['the card was declined']
		return
	}
	assert false, 'run returned no error'
}

fn test_a_panic_is_an_error() {
	run(context.background(), fn (_ context.Context) ! {
		panic('boom')
	}) or {
		assert err is web.PanicError, 'run returned ${err}'
		if err is web.PanicError {
			assert err.message == 'boom'
		}
		assert web.status_of(err) == 500
		mut t := start[int](context.background(), fn (_ context.Context) !int {
			panic('boom')
		})
		t.wait() or {
			assert err is web.PanicError
			return
		}
		assert false, 'wait returned no error'
	}
	assert false, 'run returned no error'
}

fn test_first_returns_the_first_to_finish() {
	stopped := chan string{cap: 1}
	rates := first[string](context.background(), fn [stopped] (ctx context.Context) !string {
		mut c := ctx
		_ := <-c.done()
		stopped <- c.err().msg()
		return 'slow'
	}, fn (_ context.Context) !string {
		return 'fast'
	})!
	assert rates == 'fast'
	assert <-stopped == 'context canceled'
}

fn test_timeout() {
	value := timeout[int](context.background(), time.second, fn (_ context.Context) !int {
		return 42
	})!
	assert value == 42

	began := time.now()
	timeout[int](context.background(), 300 * time.millisecond, fn (ctx context.Context) !int {
		mut c := ctx
		_ := <-c.done()
		return c.err()
	}) or {
		assert err is TimeoutError, 'timeout returned ${err}'
		if err is TimeoutError {
			assert err.limit == 300 * time.millisecond
		}
		waited := time.since(began)
		assert waited >= 300 * time.millisecond && waited < time.second, 'timeout waited ${waited}'
		assert web.status_of(err) == 504
		assert err.msg() == "task: the work didn't finish within 300ms"
		return
	}
	assert false, 'timeout returned no error'
}

fn test_timeout_doesnt_wait_for_work_that_ignores_its_context() {
	release := chan bool{}
	defer {
		release.close()
	}
	began := time.now()
	timeout[int](context.background(), 200 * time.millisecond, fn [release] (_ context.Context) !int {
		_ := <-release
		return 1
	}) or {
		assert err is TimeoutError
		waited := time.since(began)
		assert waited >= 200 * time.millisecond && waited < time.second, 'timeout waited ${waited}'
		return
	}
	assert false, 'timeout returned no error'
}

struct Left {
	Error
}

fn (e Left) msg() string {
	return 'the visitor left'
}

fn test_timeout_returns_the_callers_cause() {
	mut bg := context.background()
	ctx, cancel := context.with_cancel_cause(mut bg)
	cancel(Left{})
	timeout[int](ctx, time.hour, fn (ctx context.Context) !int {
		mut c := ctx
		_ := <-c.done()
		return c.err()
	}) or {
		assert err is Left, 'timeout returned ${err}, want the caller\'s cause'
		return
	}
	assert false, 'timeout returned no error'
}

fn test_sleep() {
	mut began := time.now()
	sleep(context.background(), 200 * time.millisecond)!
	slept := time.since(began)
	assert slept >= 200 * time.millisecond && slept < time.second

	mut bg := context.background()
	ctx, cancel := context.with_cancel_cause(mut bg)
	spawn fn [cancel] () {
		time.sleep(200 * time.millisecond)
		cancel(Left{})
	}()
	began = time.now()
	sleep(ctx, time.hour) or {
		assert err is Left, 'sleep returned ${err}'
		assert time.since(began) < time.second
		return
	}
	assert false, 'sleep returned no error'
}

fn test_start_returns_its_result_to_each_wait() {
	release := chan bool{}
	mut orders := start[int](context.background(), fn [release] (_ context.Context) !int {
		_ := <-release
		return 3
	})
	release.close()
	for _ in 0 .. 2 {
		assert orders.wait()! == 3
	}
}

@[heap]
struct Meeting {
mut:
	arrived &sync.WaitGroup = sync.new_waitgroup()
	met     chan bool       = chan bool{}
}

fn (mut m Meeting) meet(ctx context.Context, title string) ! {
	m.arrived.done()
	select {
		_ := <-m.met {}
		5 * time.second {
			return error("the other function didn't run at the same time")
		}
	}
	db.exec(ctx, 'insert into posts (title) values (?)', title)!
}

fn test_inside_a_transaction_work_runs_at_the_same_time_in_the_transaction() {
	path := os.join_path(os.temp_dir(), 'tasktest_${os.getpid()}.sqlite')
	os.rm(path) or {}
	defer {
		for suffix in ['', '-shm', '-wal'] {
			os.rm(path + suffix) or {}
		}
	}
	database := db.open(
		drivers:     [sqlite.driver]
		connections: {
			'default': db.Connection{
				url: 'sqlite:' + path
			}
		}
	)!
	base := db.with_database(context.background(), database)
	db.exec(base, 'create table posts (title text)')!

	db.transaction(base, fn (ctx context.Context) ! {
		// Each function waits for the other, so they finish only when
		// they run at the same time.
		mut m := &Meeting{}
		m.arrived.add(2)
		spawn fn [mut m] () {
			m.arrived.wait()
			m.met.close()
		}()
		run(ctx, fn [mut m] (ctx context.Context) ! {
			m.meet(ctx, 'Hello')!
		}, fn [mut m] (ctx context.Context) ! {
			m.meet(ctx, 'World')!
		})!

		mut posts := start[i64](ctx, fn (ctx context.Context) !i64 {
			return db.table('posts').count(ctx)
		})
		assert posts.wait()! == 2

		titles := map_items[string, string](ctx, ['b', 'a'], 2, fn (ctx context.Context, title string) !string {
			n := db.table('posts').count(ctx)!
			return '${title}${n}'
		})!
		assert titles == ['b2', 'a2']
	})!
	assert db.table('posts').count(base)! == 2
}

fn test_map_limits_how_many_run_at_once_and_keeps_the_order() {
	mut running := &Seen{}
	mut most := &Seen{}
	pages := [1, 2, 3, 4, 5, 6, 7]
	got := map_items[int, string](context.background(), pages, 3, fn [mut running, mut most] (_ context.Context, page int) !string {
		now := running.step(1)
		defer {
			running.step(-1)
		}
		most.mu.lock()
		if now > most.n {
			most.n = now
		}
		most.mu.unlock()
		// Later pages finish first, so the results come back out of
		// order.
		time.sleep(time.Duration(8 - page) * 5 * time.millisecond)
		return 'page ${page}'
	})!
	assert got == ['page 1', 'page 2', 'page 3', 'page 4', 'page 5', 'page 6', 'page 7']
	assert most.n == 3, 'at most ${most.n} calls ran at once, want 3'
}

struct Limited {
	Error
}

fn (e Limited) msg() string {
	return 'the API answered 429'
}

// Page 1's worker may not have called work yet when page 2 fails, so only
// the pages after the first two are sure not to start.
fn test_map_stops_starting_calls_at_the_first_error() {
	mut later := &Seen{}
	map_items[int, int](context.background(), [1, 2, 3, 4, 5, 6], 2, fn [mut later] (ctx context.Context, page int) !int {
		if page > 2 {
			later.step(1)
		}
		if page == 2 {
			return Limited{}
		}
		mut c := ctx
		_ := <-c.done()
		return c.err()
	}) or {
		assert err is Limited, 'map_items returned ${err}'
		assert later.n == 0, '${later.n} calls started after the error'
		return
	}
	assert false, 'map_items returned no error'
}

fn test_map_reports_the_callers_cancellation() {
	mut bg := context.background()
	ctx, cancel := context.with_cancel_cause(mut bg)
	map_items[int, int](ctx, [1, 2, 3], 1, fn [cancel] (_ context.Context, page int) !int {
		cancel(Left{})
		return page
	}) or {
		assert err is Left, 'map_items returned ${err}, want the caller\'s cause'
		return
	}
	assert false, 'map_items returned partial results'
}

struct Failed {
	Error
}

fn (e Failed) msg() string {
	return 'failed'
}

fn test_both_returns_values_and_cancels_on_error() {
	name, count := both[string, int](context.background(), fn (_ context.Context) !string {
		return 'Taylor'
	}, fn (_ context.Context) !int {
		return 42
	})!
	assert name == 'Taylor'
	assert count == 42

	canceled := chan bool{}
	both[string, int](context.background(), fn (_ context.Context) !string {
		return Failed{}
	}, fn [canceled] (ctx context.Context) !int {
		mut c := ctx
		_ := <-c.done()
		canceled.close()
		return c.err()
	}) or {
		assert err is Failed
		_ := <-canceled
		return
	}
	assert false, 'both returned no error'
}

fn test_each_bounds_how_many_run_at_once_and_stops_on_error() {
	mut in_flight := &Seen{}
	mut peak := &Seen{}
	mut seen := &Seen{}
	each[int](context.background(), [1, 2, 3, 4, 5, 6], 2, fn [mut in_flight, mut peak, mut seen] (_ context.Context, _ int) ! {
		now := in_flight.step(1)
		peak.mu.lock()
		if now > peak.n {
			peak.n = now
		}
		peak.mu.unlock()
		time.sleep(10 * time.millisecond)
		in_flight.step(-1)
		seen.step(1)
	})!
	assert seen.n == 6
	assert peak.n <= 2

	each[int](context.background(), [1, 2, 3], 1, fn (_ context.Context, item int) ! {
		if item == 2 {
			return Failed{}
		}
	}) or {
		assert err is Failed
		return
	}
	assert false, 'each returned no error'
}

fn test_a_group_runs_at_the_same_time_cancels_on_error_and_recovers_panics() {
	mut sum := &Seen{}
	mut g := new_group(context.background())
	for n in [1, 2, 3] {
		g.start(fn [mut sum, n] (_ context.Context) ! {
			sum.step(n)
		})
	}
	g.wait()!
	assert sum.n == 6

	g = new_group(context.background())
	g.start(fn (_ context.Context) ! {
		return Failed{}
	})
	g.start(fn (ctx context.Context) ! {
		mut c := ctx
		_ := <-c.done()
		return c.err()
	})
	g.wait() or { assert err is Failed }

	g = new_group(context.background())
	g.start(fn (_ context.Context) ! {
		panic('uh oh')
	})
	g.wait() or {
		assert err is web.PanicError
		if err is web.PanicError {
			assert err.message == 'uh oh'
		}
		return
	}
	assert false, 'the group returned no error'
}
