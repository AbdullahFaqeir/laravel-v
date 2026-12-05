// Background work and ticks, as the Go port's background_test.go checks
// them. Go runs its timing tests on a fake clock; these run on the real
// one, with intervals long enough to keep their order.
module laraveltest

import context
import sync
import time
import laravel
import laravel.config
import laravel.console
import laravel.db
import laravel.db.sqlite
import laravel.log
import laravel.queue
import laravel.routing
import laravel.web

@[heap]
struct BackgroundLogs {
mut:
	mu   &sync.Mutex = sync.new_mutex()
	text string
}

fn (mut b BackgroundLogs) write(buf []u8) !int {
	b.mu.lock()
	b.text += buf.bytestr()
	b.mu.unlock()
	return buf.len
}

fn (mut b BackgroundLogs) all() string {
	b.mu.lock()
	defer {
		b.mu.unlock()
	}
	return b.text
}

// Seen is what background work and ticks write down.
@[heap]
struct Seen {
mut:
	mu    &sync.Mutex = sync.new_mutex()
	items []string
}

fn (mut s Seen) add(what string) {
	s.mu.lock()
	s.items << what
	s.mu.unlock()
}

fn (mut s Seen) all() []string {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	return s.items.clone()
}

fn background_options(logs &BackgroundLogs, env map[string]string) laravel.Options {
	mut all := {
		'APP_ENV':                 'testing'
		'SERVER_SHUTDOWN_TIMEOUT': '2'
	}
	for k, v in env {
		all[k] = v
	}
	return laravel.Options{
		root:   '/nonexistent-laravel-root'
		logger: log.new(log.new_context_handler(log.new_text_handler(logs)))
		env:    all
	}
}

fn wait_for(seen &Seen, count int) {
	mut s := unsafe { seen }
	for _ in 0 .. 500 {
		if s.all().len >= count {
			return
		}
		time.sleep(2 * time.millisecond)
	}
}

fn test_request_background_work_outlives_the_response() {
	mut logs := &BackgroundLogs{}
	mut seen := &Seen{}
	mut release := &Seen{}
	c := new(laravel.Options{
		...background_options(logs, {})
		routes: laravel.Routes{
			api: fn [mut seen, mut release] (mut route routing.Router, _ &config.Config) {
				route.post('/orders', fn [mut seen, mut release] (mut r web.Request) web.Response {
					laravel.background(r, fn [mut seen, mut release] (ctx context.Context) ! {
						wait_for(release, 1)
						mut c := ctx
						canceled := c.err() !is none
						seen.add('${log.request_id(ctx)} canceled=${canceled}')
						return error('the webhook answered 502')
					})
					return web.text('placed')
				})
			}
		}
	}, Setup{})

	c.with_header('X-Request-Id', 'order-request').post('/api/orders', {}).assert_ok().assert_see('placed')
	assert seen.all().len == 0, 'the work finished before the response'
	release.add('go')
	c.app.wait_background(context.background())!

	assert seen.all() == ['order-request canceled=false']
	text := logs.all()
	assert text.contains('the webhook answered 502') && text.contains('path=/api/orders')
		&& text.contains('request_id=order-request'), "the work's error wasn't reported with its request:\n${text}"
}

fn test_background_panics_are_reported() {
	mut logs := &BackgroundLogs{}
	c := new(background_options(logs, {}), Setup{})
	laravel.background(c.context(), fn (_ context.Context) ! {
		panic('the export broke')
	})
	c.app.wait_background(context.background())!
	assert logs.all().contains('panic: the export broke'), "the panic wasn't logged:\n${logs.all()}"
}

fn test_background_work_in_a_transaction_starts_after_the_commit() {
	mut logs := &BackgroundLogs{}
	mut seen := &Seen{}
	c := new(laravel.Options{
		...background_options(logs, {
			'DATABASE_URL': 'sqlite::memory:'
		})
		drivers: [sqlite.driver]
	}, Setup{})
	ctx := c.context()
	db.exec(ctx, 'create table orders (id integer primary key)')!

	db.transaction(ctx, fn [mut seen] (ctx context.Context) ! {
		db.exec(ctx, 'insert into orders (id) values (1)')!
		db.transaction(ctx, fn [mut seen] (ctx context.Context) ! {
			laravel.background(ctx, fn [mut seen] (ctx context.Context) ! {
				count := db.table('orders').count(ctx)!
				seen.add('counted ${count}')
			})
		})!
		time.sleep(50 * time.millisecond)
		assert seen.all().len == 0, 'the work started before the outermost transaction committed'
	})!
	c.app.wait_background(context.background())!
	assert seen.all() == ['counted 1'], 'the work should run once after the commit, seeing the committed order'

	db.transaction(ctx, fn [mut seen] (ctx context.Context) ! {
		laravel.background(ctx, fn [mut seen] (_ context.Context) ! {
			seen.add('ran')
		})
		return error('the card was declined')
	}) or { assert err.msg() == 'the card was declined' }
	c.app.wait_background(context.background())!
	assert seen.all() == ['counted 1'], 'the work of a rolled-back transaction ran'
}

// BackgroundCommand runs its function as its run.
struct BackgroundCommand {
	name  string
	ticks bool
	work  fn (ctx context.Context) ! = unsafe { nil }
}

fn (c BackgroundCommand) name() string {
	return c.name
}

fn (c BackgroundCommand) description() string {
	return 'A test command'
}

fn (c BackgroundCommand) long_running() bool {
	return c.ticks
}

fn (c BackgroundCommand) with_ticks() bool {
	return c.ticks
}

fn (c BackgroundCommand) run(ctx context.Context, mut _ console.Console) ! {
	c.work(ctx)!
}

fn test_commands_wait_for_their_background_work() {
	mut seen := &Seen{}
	c := new(laravel.Options{
		...background_options(&BackgroundLogs{}, {})
		commands: [
			console.Command(BackgroundCommand{
				name: 'posts:announce'
				work: fn [mut seen] (ctx context.Context) ! {
					laravel.background(ctx, fn [mut seen] (_ context.Context) ! {
						time.sleep(200 * time.millisecond)
						seen.add('done')
					})
				}
			}),
		]
	}, Setup{})
	c.command('posts:announce').assert_successful()
	assert seen.all() == ['done'], 'the command returned before its background work finished'
}

fn test_commands_cut_off_background_work_at_the_shutdown_timeout() {
	mut logs := &BackgroundLogs{}
	mut seen := &Seen{}
	c := new(laravel.Options{
		...background_options(logs, {
			'SERVER_SHUTDOWN_TIMEOUT': '1'
		})
		commands: [
			console.Command(BackgroundCommand{
				name: 'posts:announce'
				work: fn [mut seen] (ctx context.Context) ! {
					laravel.background(ctx, fn [mut seen] (ctx context.Context) ! {
						mut c := ctx
						for c.err() is none {
							time.sleep(2 * time.millisecond)
						}
						cause := context.cause(ctx)
						seen.add(if cause is web.ShutdownError { 'shutdown' } else { cause.msg() })
						return cause
					})
				}
			}),
		]
	}, Setup{})
	started := time.now()
	result := c.command('posts:announce').assert_successful()
	waited := time.since(started)
	assert waited >= time.second && waited < 1500 * time.millisecond, 'the command waited ${waited} for its background work, want the shutdown timeout of 1s'
	assert seen.all() == ['shutdown'], "the work's context ended with ${seen.all()}, want web.ShutdownError"
	assert result.stderr.contains('Stopped background work still in progress after 1s.'), "the command didn't warn about the work it cut off:\n${result.stderr}"
	assert !logs.all().contains('level=ERROR'), 'work cut off at shutdown was reported:\n${logs.all()}'
}

// The Go port's TestServeWaitsForBackgroundWorkAndRunsShutdownTicks, with a
// long-running command that runs the ticks in place of the server, which
// finishes them the same way.
fn test_a_process_waits_for_background_work_then_runs_shutdown_ticks() {
	mut seen := &Seen{}
	c := new(laravel.Options{
		...background_options(&BackgroundLogs{}, {})
		commands: [
			console.Command(BackgroundCommand{
				name:  'feeds:watch'
				ticks: true
				work:  fn [mut seen] (ctx context.Context) ! {
					laravel.background(ctx, fn [mut seen] (_ context.Context) ! {
						time.sleep(100 * time.millisecond)
						seen.add('background')
					})
				}
			}),
		]
		ticks:    [
			laravel.Tick{
				name:            'flush-view-counts'
				every:           time.hour
				run_on_shutdown: true
				run:             fn [mut seen] (_ context.Context) ! {
					seen.add('tick')
				}
			},
		]
	}, Setup{})
	c.command('feeds:watch').assert_successful()
	wait_for(seen, 2)
	assert seen.all() == ['background', 'tick'], 'shutdown ran ${seen.all()}, want the background work, then the shutdown tick'
}

fn test_ticks_run_at_their_interval() {
	mut logs := &BackgroundLogs{}
	mut seen := &Seen{}
	started := time.now()
	c := new(laravel.Options{
		...background_options(logs, {})
		commands: [
			console.Command(BackgroundCommand{
				name:  'feeds:watch'
				ticks: true
				work:  fn (_ context.Context) ! {
					time.sleep(520 * time.millisecond)
				}
			}),
		]
		ticks:    [
			laravel.Tick{
				name:  'flush-view-counts'
				every: 200 * time.millisecond
				run:   fn [mut seen, started] (_ context.Context) ! {
					seen.add('flush@${time.since(started).milliseconds() / 100}')
					time.sleep(20 * time.millisecond)
					return error('the counts table is locked')
				}
			},
			laravel.Tick{
				name:        'refresh-flags'
				every:       time.minute
				immediately: true
				run:         fn [mut seen, started] (ctx context.Context) ! {
					seen.add('refresh@${time.since(started).milliseconds() / 100} for ${config.from(ctx).app.name}')
				}
			},
		]
	}, Setup{})
	c.command('feeds:watch').assert_successful()

	// flush-view-counts waits 200 ms after each run, which takes 20 ms.
	assert seen.all() == ['refresh@0 for Laravel', 'flush@2', 'flush@4'], 'the ticks ran at ${seen.all()}'
	text := logs.all()
	assert text.count('the counts table is locked') == 2 && text.contains('tick=flush-view-counts'), 'logged the tick errors as:\n${text}'
}

fn test_tick_errors_and_panics_are_reported() {
	mut logs := &BackgroundLogs{}
	c := new(laravel.Options{
		...background_options(logs, {})
		ticks: [
			laravel.Tick{
				name:  'flush-view-counts'
				every: time.hour
				run:   fn (_ context.Context) ! {
					return error('the counts table is locked')
				}
			},
			laravel.Tick{
				name:  'refresh-flags'
				every: time.hour
				run:   fn (_ context.Context) ! {
					panic('the flags broke')
				}
			},
		]
	}, Setup{})
	for tick in c.app.ticks() {
		c.app.run_tick(tick.name, laravel.Host{ kind: .server })!
	}
	text := logs.all()
	assert text.contains('msg="the counts table is locked"') && text.contains('msg="panic: the flags broke"'), "the ticks' error and panic weren't reported:\n${text}"
}

fn test_ticks_that_cant_run_stop_the_application() {
	work := fn (_ context.Context) ! {}
	problem := tick_problem(laravel.Options{
		...background_options(&BackgroundLogs{}, {})
		ticks: [
			laravel.Tick{
				every: time.second
				run:   work
			},
			laravel.Tick{
				name:  'a'
				every: time.second
				run:   work
			},
			laravel.Tick{
				name:  'a'
				every: time.second
				run:   work
			},
			laravel.Tick{
				name: 'b'
				run:  work
			},
			laravel.Tick{
				name:   'c'
				every:  time.second
				jitter: time.second
				run:    work
			},
			laravel.Tick{
				name:  'd'
				every: time.second
			},
		]
	})
	for want in ['the tick "" has no name', 'the tick "a" has the name of another tick',
		'the tick "b" needs an interval longer than zero',
		'the tick "c" has a jitter of 1s, which must be shorter than its interval of 1s',
		'the tick "d" has no run function'] {
		assert problem.contains(want), 'the application started with ${problem}, want a problem that says ${want}'
	}
}

fn tick_problem(opts laravel.Options) string {
	try_new(opts, Setup{}) or { return err.msg() }
	return ''
}

fn test_ticks_run_in_long_running_commands_with_ticks_and_filter_by_host() {
	mut seen := &Seen{}
	ticks := [
		laravel.Tick{
			name:            'server-only'
			every:           10 * time.millisecond
			immediately:     true
			run_on_shutdown: true
			when:            fn (h laravel.Host) bool {
				return h.is_server()
			}
			run:             fn [mut seen] (_ context.Context) ! {
				seen.add('server-only')
			}
		},
		laravel.Tick{
			name:            'command-only'
			every:           time.hour
			immediately:     true
			run_on_shutdown: true
			when:            fn (h laravel.Host) bool {
				return h.is_command() && h.command == 'feeds:watch'
			}
			run:             fn [mut seen] (ctx context.Context) ! {
				if h := laravel.current_host(ctx) {
					seen.add('cmd:true:${h.command}')
				} else {
					seen.add('cmd:false')
				}
			}
		},
	]
	mut hosts := &Seen{}
	watch := fn [mut hosts] (ctx context.Context) ! {
		if h := laravel.current_host(ctx) {
			hosts.add('${h.kind} ${h.command}')
		} else {
			hosts.add('none')
		}
		time.sleep(35 * time.millisecond)
	}
	ticked := new(laravel.Options{
		...background_options(&BackgroundLogs{}, {})
		commands: [
			console.Command(BackgroundCommand{
				name:  'feeds:watch'
				ticks: true
				work:  watch
			}),
		]
		ticks:    ticks
	}, Setup{})
	ticked.command('feeds:watch').assert_successful()
	assert hosts.all() == ['command feeds:watch']
	// immediately and run_on_shutdown make two runs.
	assert seen.all() == ['cmd:true:feeds:watch', 'cmd:true:feeds:watch'], 'the ticks ran ${seen.all()}'

	// Without with_ticks, ticks don't run and there is no host.
	mut quiet_seen := &Seen{}
	quiet := new(laravel.Options{
		...background_options(&BackgroundLogs{}, {})
		commands: [
			console.Command(BackgroundCommand{
				name: 'feeds:watch'
				work: fn [mut quiet_seen] (ctx context.Context) ! {
					quiet_seen.add(if _ := laravel.current_host(ctx) { 'host' } else { 'none' })
				}
			}),
		]
		ticks:    ticks
	}, Setup{})
	seen.items = []
	quiet.command('feeds:watch').assert_successful()
	assert quiet_seen.all() == ['none']
	assert seen.all().len == 0, 'ticks ran without with_ticks: ${seen.all()}'
}

fn test_ticks_run_in_the_queue_worker_with_its_host() {
	mut seen := &Seen{}
	c := new(laravel.Options{
		...background_options(&BackgroundLogs{}, {
			'QUEUE_CONNECTION': 'database'
		})
		drivers:    [sqlite.driver]
		migrations: [
			db.Migration{
				name: '0001_01_01_000002_create_jobs_table'
				run:  queue.create_tables
			},
		]
		ticks:      [
			laravel.Tick{
				name:            'server-only'
				every:           time.hour
				run_on_shutdown: true
				when:            fn (h laravel.Host) bool {
					return h.is_server()
				}
				run:             fn [mut seen] (ctx context.Context) ! {
					seen.add('server')
				}
			},
			laravel.Tick{
				name:            'worker-high'
				every:           time.hour
				run_on_shutdown: true
				when:            fn (h laravel.Host) bool {
					return h.is_worker() && 'high' in h.queues
				}
				run:             fn [mut seen] (ctx context.Context) ! {
					h := laravel.current_host(ctx) or { laravel.Host{} }
					seen.add('${h.kind} ${h.connection} ${h.queues}')
				}
			},
		]
	}, refresh_database: true)
	c.command('queue:work --queue=high,default --stop-when-empty').assert_successful()
	wait_for(seen, 1)
	assert seen.all() == ["worker database ['high', 'default']"], 'the worker ticks saw ${seen.all()}'
}
