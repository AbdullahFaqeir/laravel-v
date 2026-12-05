// The Go port's events_test.go: listeners, events dispatched in
// transactions, and the event fake. The Go tests' listener of an
// interface type isn't ported: a V listener takes one event type.
module laraveltest

import context
import sync
import laravel
import laravel.config
import laravel.console
import laravel.db
import laravel.db.sqlite
import laravel.event
import laravel.eventtest
import laravel.routing
import laravel.schema
import laravel.web

struct OrderPlaced {
	order_id int
	name     string
}

// Heard records what listeners heard, from handlers and commands alike.
@[heap]
struct Heard {
mut:
	mu    &sync.Mutex = sync.new_mutex()
	lines []string
}

fn (h &Heard) add(line string) {
	mut held := unsafe { h }
	held.mu.@lock()
	held.lines << line
	held.mu.unlock()
}

fn (h &Heard) all() []string {
	mut held := unsafe { h }
	held.mu.@lock()
	defer {
		held.mu.unlock()
	}
	return held.lines.clone()
}

fn listening_provider(h &Heard) laravel.ServiceProvider {
	return laravel.ServiceProvider{
		name:     'listening'
		register: fn [h] (mut app laravel.Registrar) {
			app.listeners(event.listen(fn [h] (_ context.Context, e OrderPlaced) ! {
				h.add('package ${e.name}')
			}))
		}
	}
}

fn order_routes(mut route routing.Router, _ &config.Config) {
	route.post('/orders', fn (mut r web.Request) web.Response {
		event.dispatch(r, OrderPlaced{
			order_id: r.input('id').int()
			name:     r.input('name')
		}) or { return web.fail(err) }
		return web.no_content()
	})
}

fn test_listeners_run_when_an_application_without_a_database_dispatches() {
	h := &Heard{}
	c := new(laravel.Options{
		root:      '/nonexistent-laravel-root'
		providers: [listening_provider(h)]
		listeners: [
			event.listen(fn [h] (ctx context.Context, e OrderPlaced) ! {
				cfg := config.from(ctx)
				h.add('app ${e.name} for ${cfg.app.name}')
			}),
			event.listen_at_dispatch(fn [h] (_ context.Context, e OrderPlaced) ! {
				h.add('at dispatch ${e.name}')
				if e.name == 'Closed' {
					return error('the warehouse is closed')
				}
			}),
			event.listen(fn [h] (_ context.Context, e OrderPlaced) ! {
				h.add('last ${e.name}')
			}),
		]
		routes:    laravel.Routes{
			api: order_routes
		}
	})

	c.post_json('/api/orders', {
		'name': 'Taylor'
	}).assert_no_content()
	event.dispatch(c.context(), OrderPlaced{
		order_id: 2
		name:     'Command'
	})!
	c.post_json('/api/orders', {
		'name': 'Closed'
	}).assert_status(500)

	assert h.all() == [
		'package Taylor',
		'app Taylor for Laravel',
		'at dispatch Taylor',
		'last Taylor',
		'package Command',
		'app Command for Laravel',
		'at dispatch Command',
		'last Command',
		'package Closed',
		'app Closed for Laravel',
		'at dispatch Closed',
	]
}

fn create_orders(ctx context.Context) ! {
	schema.create(ctx, 'eventtest_orders', fn (mut table schema.Blueprint) {
		table.id()
		table.string('name')
	})!
}

fn test_listeners_of_events_dispatched_in_a_transaction_wait_for_the_commit() {
	h := &Heard{}
	c := new(laravel.Options{
		root:       '/nonexistent-laravel-root'
		drivers:    [sqlite.driver]
		migrations: [
			db.Migration{
				name: '2026_11_12_000000_create_eventtest_orders_table'
				run:  create_orders
			},
		]
		listeners:  [
			event.listen_at_dispatch(fn [h] (ctx context.Context, e OrderPlaced) ! {
				count := db.table('eventtest_orders').where('name', '=', e.name).count(ctx)!
				h.add('reserved ${e.name} in the transaction: ' +
					if count == 1 { 'sees the order' } else { "doesn't" })
			}),
			event.listen(fn [h] (ctx context.Context, e OrderPlaced) ! {
				count := db.table('eventtest_orders').where('name', '=', e.name).count(ctx)!
				h.add('emailed ${e.name}' + if count == 1 { ' after the commit' } else { ' too early' })
				if e.name == 'Unlucky' {
					return error('the warehouse is closed')
				}
			}),
		]
		routes:     laravel.Routes{
			api: fn [h] (mut route routing.Router, _ &config.Config) {
				route.post('/orders', fn [h] (mut r web.Request) web.Response {
					name := r.input('name')
					db.transaction(r, fn [h, name] (ctx context.Context) ! {
						db.table('eventtest_orders').insert(ctx, {
							'name': name
						})!
						event.dispatch(ctx, OrderPlaced{
							name: name
						})!
						h.add('dispatched ${name}')
						if name == 'Rolled back' {
							return error('payment declined')
						}
					}) or { return web.abort(402) }
					return web.no_content()
				})
			}
		}
	}, refresh_database: true)

	c.post_json('/api/orders', {
		'name': 'Taylor'
	}).assert_no_content()
	c.post_json('/api/orders', {
		'name': 'Rolled back'
	}).assert_status(402)
	// The listener that failed after the commit is reported; the order
	// stays.
	c.post_json('/api/orders', {
		'name': 'Unlucky'
	}).assert_no_content()
	c.assert_database_has('eventtest_orders', {
		'name': 'Unlucky'
	})
	c.assert_database_missing('eventtest_orders', {
		'name': 'Rolled back'
	})

	assert h.all() == [
		'reserved Taylor in the transaction: sees the order',
		'dispatched Taylor',
		'emailed Taylor after the commit',
		'reserved Rolled back in the transaction: sees the order',
		'dispatched Rolled back',
		'reserved Unlucky in the transaction: sees the order',
		'dispatched Unlucky',
		'emailed Unlucky after the commit',
	]
}

fn test_an_event_fake_records_events_in_place_of_their_listeners() {
	h := &Heard{}
	c := new(laravel.Options{
		root:      '/nonexistent-laravel-root'
		listeners: [
			event.listen(fn [h] (_ context.Context, e OrderPlaced) ! {
				h.add('listener ${e.name}')
			}),
		]
		routes:    laravel.Routes{
			api: order_routes
		}
	})
	fake := eventtest.new(c.context())

	c.post_json('/api/orders', {
		'id':   '42'
		'name': 'Taylor'
	}).assert_no_content()

	fake.assert_dispatched[OrderPlaced]()
	fake.assert_dispatched_matching(fn (e OrderPlaced) bool {
		return e.order_id == 42 && e.name == 'Taylor'
	})
	fake.assert_dispatched_times[OrderPlaced](1)
	fake.assert_not_dispatched_matching(fn (e OrderPlaced) bool {
		return e.order_id == 7
	})
	assert h.all().len == 0, 'the faked event ran its listeners: ${h.all()}'
}

struct DispatchCheck {}

fn (d DispatchCheck) name() string {
	return 'dispatch:check'
}

fn (d DispatchCheck) description() string {
	return 'Dispatch an event'
}

fn (d DispatchCheck) run(ctx context.Context, mut _ console.Console) ! {
	event.dispatch(ctx, OrderPlaced{
		order_id: 1
		name:     'Command'
	})!
}

fn test_the_event_fake_records_what_commands_and_tests_dispatch() {
	h := &Heard{}
	c := new(laravel.Options{
		root:      '/nonexistent-laravel-root'
		listeners: [
			event.listen(fn [h] (_ context.Context, e OrderPlaced) ! {
				h.add(e.name)
			}),
		]
		commands:  [console.Command(DispatchCheck{})]
	})
	events := eventtest.new(c.context())

	c.command('dispatch:check').assert_successful()
	event.dispatch(c.context(), OrderPlaced{
		order_id: 2
		name:     'Test'
	})!

	assert events.dispatched[OrderPlaced]() == [
		OrderPlaced{
			order_id: 1
			name:     'Command'
		},
		OrderPlaced{
			order_id: 2
			name:     'Test'
		},
	]
	assert h.all().len == 0, 'the fake let the listener hear ${h.all()}'
}

struct StockReserved {
	name string
}

fn (s StockReserved) at_dispatch() bool {
	return true
}

fn create_reservations(ctx context.Context) ! {
	schema.create(ctx, 'eventtest_reservations', fn (mut table schema.Blueprint) {
		table.id()
		table.string('name')
	})!
}

fn reserve(ctx context.Context, h &Heard, name string, roll_back bool) ! {
	db.transaction(ctx, fn [h, name, roll_back] (ctx context.Context) ! {
		event.dispatch(ctx, StockReserved{
			name: name
		})!
		h.add('dispatched ${name}')
		if roll_back {
			return error('payment declined')
		}
	})!
}

fn test_an_event_that_runs_at_dispatch_runs_every_listener_in_the_transaction() {
	h := &Heard{}
	c := new(laravel.Options{
		root:       '/nonexistent-laravel-root'
		drivers:    [sqlite.driver]
		migrations: [
			db.Migration{
				name: '2026_11_24_000000_create_eventtest_reservations_table'
				run:  create_reservations
			},
		]
		listeners:  [
			event.listen(fn [h] (ctx context.Context, e StockReserved) ! {
				h.add('reserved ${e.name}')
				db.table('eventtest_reservations').insert(ctx, {
					'name': e.name
				})!
			}),
		]
	}, refresh_database: true)

	reserve(c.context(), h, 'Taylor', false)!
	if _ := reserve(c.context(), h, 'Rolled back', true) {
		assert false, 'the rolled-back transaction returned no error'
	}

	assert h.all() == ['reserved Taylor', 'dispatched Taylor', 'reserved Rolled back',
		'dispatched Rolled back']
	c.assert_database_has('eventtest_reservations', {
		'name': 'Taylor'
	})
	c.assert_database_missing('eventtest_reservations', {
		'name': 'Rolled back'
	})

	events := eventtest.new(c.context())
	if _ := reserve(c.context(), h, 'Faked', true) {
		assert false, 'the rolled-back transaction returned no error'
	}
	events.assert_dispatched_matching(fn (e StockReserved) bool {
		return e.name == 'Faked'
	})
}
