// laravel.once and laravel.once_for, as the Go port's once_test.go checks
// them, and task.timeout in a handler, as its task_test.go does.
module laraveltest

import context
import sync
import time
import laravel
import laravel.config
import laravel.routing
import laravel.task
import laravel.web

@[heap]
struct OnceCalls {
mut:
	mu &sync.Mutex = sync.new_mutex()
	n  i64
}

fn (mut c OnceCalls) add() i64 {
	c.mu.lock()
	defer {
		c.mu.unlock()
	}
	c.n++
	return c.n
}

fn (mut c OnceCalls) count() i64 {
	c.mu.lock()
	defer {
		c.mu.unlock()
	}
	return c.n
}

fn once_client(routes fn (mut route routing.Router, cfg &config.Config)) &Client {
	return new(laravel.Options{
		root:   '/nonexistent-laravel-root'
		env:    {
			'APP_ENV': 'testing'
		}
		routes: laravel.Routes{
			api: routes
		}
	})
}

fn test_once_runs_once_per_request() {
	mut calls := &OnceCalls{}
	count := laravel.once[i64](fn [mut calls] (_ context.Context) !i64 {
		return calls.add()
	})
	client := once_client(fn [count] (mut route routing.Router, _ &config.Config) {
		route.get('/count', fn [count] (mut r web.Request) web.Response {
			first := count(r) or { return web.fail(err) }
			second := count(r) or { return web.fail(err) }
			done := chan i64{cap: 1}
			laravel.background(r, fn [count, done] (ctx context.Context) ! {
				done <- count(ctx)!
			})
			background := <-done
			return web.text('${first} ${second} ${background}')
		})
	})

	client.get('/api/count').assert_ok().assert_see('1 1 1')
	client.get('/api/count').assert_ok().assert_see('2 2 2')
}

fn test_once_calls_at_the_same_time_share_the_first() {
	mut calls := &OnceCalls{}
	release := chan bool{}
	slow := laravel.once[i64](fn [mut calls, release] (_ context.Context) !i64 {
		_ := <-release
		return calls.add()
	})
	ctx := once_client(fn (mut _ routing.Router, _ &config.Config) {}).context()

	results := chan i64{cap: 8}
	for _ in 0 .. 8 {
		spawn fn [slow, ctx, results] () {
			results <- slow(ctx) or { -1 }
		}()
	}
	time.sleep(20 * time.millisecond)
	release.close()
	for _ in 0 .. 8 {
		result := <-results
		assert result == 1, 'a call returned ${result}, want every call to share the first\'s value'
	}
}

fn test_once_for_remembers_each_key() {
	mut calls := &OnceCalls{}
	find := laravel.once_for[i64, string](fn [mut calls] (_ context.Context, id i64) !string {
		calls.add()
		return 'user ${id}'
	})
	ctx := once_client(fn (mut _ routing.Router, _ &config.Config) {}).context()

	first := find(ctx, 1)!
	again := find(ctx, 1)!
	other := find(ctx, 2)!
	assert first == 'user 1'
	assert again == 'user 1'
	assert other == 'user 2'
	assert calls.count() == 2
}

fn test_once_forgets_a_call_that_panicked() {
	mut calls := &OnceCalls{}
	flaky := laravel.once[i64](fn [mut calls] (_ context.Context) !i64 {
		if calls.add() == 1 {
			panic('the first call fails')
		}
		return calls.count()
	})
	ctx := once_client(fn (mut _ routing.Router, _ &config.Config) {}).context()

	task.run(ctx, fn [flaky] (ctx context.Context) ! {
		flaky(ctx)!
	}) or { assert err.msg().contains('the first call fails') }
	value := flaky(ctx)!
	assert value == 2, 'once returned ${value} after a panic, want the next call to run again'
}

// Recursive holds functions made with once that call themselves.
@[heap]
struct Recursive {
mut:
	factorial fn (ctx context.Context, n int) !int = unsafe { nil }
	looping   fn (ctx context.Context, n int) !int = unsafe { nil }
	a         fn (ctx context.Context) !int        = unsafe { nil }
	b         fn (ctx context.Context) !int        = unsafe { nil }
}

fn test_once_that_calls_itself_panics_rather_than_waiting_forever() {
	mut r := &Recursive{}
	r.factorial = laravel.once_for[int, int](fn [mut r] (ctx context.Context, n int) !int {
		if n <= 1 {
			return 1
		}
		smaller := r.factorial(ctx, n - 1)!
		return n * smaller
	})
	r.looping = laravel.once_for[int, int](fn [mut r] (ctx context.Context, n int) !int {
		mut looped := 0
		task.run(ctx, fn [mut r, mut looped, n] (ctx context.Context) ! {
			looped = r.looping(ctx, n)!
		})!
		return looped
	})
	ctx := once_client(fn (mut _ routing.Router, _ &config.Config) {}).context()

	assert r.factorial(ctx, 5)! == 120, "different keys aren't a cycle"

	// task.run returns its thread's panic as an error.
	failed := chan string{cap: 1}
	spawn fn [mut r, ctx, failed] () {
		r.looping(ctx, 1) or {
			failed <- err.msg()
			return
		}
		failed <- ''
	}()
	select {
		message := <-failed {
			assert message.contains('laravel.once_for') && message.contains('calls itself'), 'a value that needs itself returned ${message}'
		}
		5 * time.second {
			assert false, 'a value that needs itself waited forever'
		}
	}
}

@[heap]
struct Starts {
mut:
	mu        &sync.Mutex = sync.new_mutex()
	a_started chan bool   = chan bool{}
	b_started chan bool   = chan bool{}
	a_done    bool
	b_done    bool
}

fn (mut s Starts) start_a() {
	s.mu.lock()
	if !s.a_done {
		s.a_done = true
		s.a_started.close()
	}
	s.mu.unlock()
}

fn (mut s Starts) start_b() {
	s.mu.lock()
	if !s.b_done {
		s.b_done = true
		s.b_started.close()
	}
	s.mu.unlock()
}

fn test_once_values_that_need_each_other_at_the_same_time_panic_rather_than_waiting_forever() {
	mut starts := &Starts{}
	mut r := &Recursive{}
	r.a = laravel.once[int](fn [mut r, mut starts] (ctx context.Context) !int {
		starts.start_a()
		_ := <-starts.b_started
		value := r.b(ctx)!
		return value + 1
	})
	r.b = laravel.once[int](fn [mut r, mut starts] (ctx context.Context) !int {
		starts.start_b()
		_ := <-starts.a_started
		value := r.a(ctx)!
		return value + 1
	})
	ctx := once_client(fn (mut _ routing.Router, _ &config.Config) {}).context()

	failed := chan string{cap: 2}
	for which in ['a', 'b'] {
		spawn fn [mut r, ctx, failed, which] () {
			task.run(ctx, fn [mut r, which] (ctx context.Context) ! {
				if which == 'a' {
					r.a(ctx)!
				} else {
					r.b(ctx)!
				}
			}) or {
				failed <- err.msg()
				return
			}
			failed <- ''
		}()
	}
	for _ in 0 .. 2 {
		select {
			message := <-failed {
				assert message.contains('laravel.once'), 'a value that needs one that needs it returned ${message}'
			}
			5 * time.second {
				assert false, 'two values that need each other waited forever'
			}
		}
	}
}

fn test_a_handler_that_times_out_answers_with_a_504() {
	client := once_client(fn (mut route routing.Router, _ &config.Config) {
		route.get('/rates', fn (mut r web.Request) web.Response {
			task.timeout[string](r, time.millisecond, fn (ctx context.Context) !string {
				mut c := ctx
				_ := <-c.done()
				return c.err()
			}) or { return web.fail(err) }
			return web.text('in time')
		})
	})

	client.get_json('/api/rates').assert_status(504)
}
