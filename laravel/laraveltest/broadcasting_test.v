// Broadcasting in an application, as the Go port's broadcasting_test.go
// checks it: channel authorization at /broadcasting/auth, the fake, the
// startup problems, events that broadcast before their listeners and at
// a transaction's commit, the queue, and packages' channels.
module laraveltest

import context
import crypto.hmac
import crypto.sha256
import sync
import time
import x.json2
import laravel
import laravel.auth
import laravel.broadcast
import laravel.broadcasttest
import laravel.config
import laravel.console
import laravel.db
import laravel.db.sqlite
import laravel.event
import laravel.eventtest
import laravel.httpclienttest
import laravel.jinja
import laravel.jsontext
import laravel.log
import laravel.queue
import laravel.routing
import laravel.web

// reverb_env is a test environment that broadcasts through Reverb, with
// a secret the tests sign with.
const reverb_env = {
	'APP_ENV':              'testing'
	'BROADCAST_CONNECTION': 'reverb'
	'REVERB_APP_ID':        'app'
	'REVERB_APP_KEY':       'key'
	'REVERB_APP_SECRET':    'secret'
}

struct ChannelUser {
pub mut:
	id             i64
	name           string
	email          string
	password       string
	remember_token ?string
}

fn env_with(changes map[string]string) map[string]string {
	mut env := reverb_env.clone()
	for k, v in changes {
		env[k] = v
	}
	return env
}

fn channels_app(env map[string]string, channels fn (mut channel routing.Channels)) &Client {
	return new(laravel.Options{
		root:       '/nonexistent-laravel-root'
		env:        env
		middleware: fn (mut m laravel.Middleware, _ &config.Config) {
			m.web << web.Middleware(auth.Session[ChannelUser]{})
		}
		routes:     laravel.Routes{
			channels: channels
		}
	})
}

fn signed(message string) string {
	return 'key:' + hmac.new('secret'.bytes(), message.bytes(), sha256.sum, sha256.block_size).hex()
}

fn subscribe(c &Client, channel string) TestResponse {
	return c.post('/broadcasting/auth', {
		'socket_id':    '123.456'
		'channel_name': channel
	})
}

@[heap]
struct Seen {
mut:
	mu    &sync.Mutex = sync.new_mutex()
	items []string
}

fn (mut s Seen) add(item string) {
	s.mu.lock()
	s.items << item
	s.mu.unlock()
}

fn (mut s Seen) all() []string {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	return s.items.clone()
}

fn test_a_private_channels_callback_decides_who_subscribes() {
	mut orders := &Seen{}
	c := channels_app(reverb_env, fn [mut orders] (mut channel routing.Channels) {
		channel.private[ChannelUser]('orders.{order}', fn [mut orders] (mut r web.Request, user &ChannelUser) !bool {
			orders.add(r.path_value('order'))
			return user.id == 1 && r.path_value('order') == '42'
		})
	})

	// Guests are refused without running the callback.
	subscribe(c, 'private-orders.42').assert_forbidden().assert_header('Cache-Control', 'no-store, private')

	authed := c.acting_as(ChannelUser{
		id:   1
		name: 'Taylor'
	})
	subscribe(authed, 'private-orders.42').assert_ok().assert_header('Cache-Control', 'no-store, private').assert_exact_json({
		'auth': signed('123.456:private-orders.42')
	})
	subscribe(authed, 'private-orders.7').assert_forbidden().assert_header('Cache-Control',
		'no-store, private')

	assert orders.all() == ['42', '7']
}

fn test_a_presence_channels_grant_carries_its_member() {
	mut called := &Seen{}
	c := channels_app(reverb_env, fn [mut called] (mut channel routing.Channels) {
		channel.presence[ChannelUser]('teams.{team}', fn [mut called] (mut r web.Request, user &ChannelUser) !broadcast.Member {
			called.add('join')
			if r.path_value('team') != '7' {
				return broadcast.Member{}
			}
			return broadcast.Member{
				id:   '1'
				info: jsontext.value({
					'name': user.name
				})
			}
		})
	})

	// Guests are refused without running the callback.
	subscribe(c, 'presence-teams.7').assert_forbidden()
	assert called.all() == [], 'the presence callback ran for a guest'

	authed := c.acting_as(ChannelUser{
		id:   1
		name: 'Taylor'
	})
	data := '{"user_id":"1","user_info":{"name":"Taylor"}}'
	authed.post_json('/broadcasting/auth', {
		'socket_id':    '123.456'
		'channel_name': 'presence-teams.7'
	}).assert_ok().assert_exact_json({
		'auth':         signed('123.456:presence-teams.7:' + data)
		'channel_data': data
	})
	subscribe(authed, 'presence-teams.8').assert_forbidden()
}

fn test_subscriptions_that_no_callback_authorizes_are_refused() {
	mut called := &Seen{}
	c := channels_app(reverb_env, fn [mut called] (mut channel routing.Channels) {
		channel.private[ChannelUser]('orders.{order}', fn [mut called] (mut _ web.Request, _ &ChannelUser) !bool {
			called.add('orders')
			return true
		})
		channel.private[ChannelUser]('users.{user}', fn (mut r web.Request, _ &ChannelUser) !bool {
			r.path_int('user')!
			return true
		})
		channel.private[ChannelUser]('missing.{id}', fn (mut _ web.Request, _ &ChannelUser) !bool {
			return db.NotFoundError{
				table: 'orders'
			}
		})
	})

	authed := c.acting_as(ChannelUser{
		id:   1
		name: 'Taylor'
	})
	for channel in [
		'orders.42', // public channels need no authorization
		'presence-orders.42', // registered as private, not presence
		'private-orders.42.items', // more segments than the pattern
		'private-orders.', // an empty parameter
		'private-encrypted-orders.4', // encrypted channels aren't supported
		'private-invoices.42', // no pattern
		'private-users.taylor', // a parameter that doesn't parse
		'private-missing.1', // a parameter with no row
	] {
		subscribe(authed, channel).assert_forbidden()
	}
	assert called.all() == [], 'the orders callback ran'
}

fn test_malformed_authorization_requests_are_bad_requests() {
	mut called := &Seen{}
	c := channels_app(reverb_env, fn [mut called] (mut channel routing.Channels) {
		channel.private[ChannelUser]('orders.{order}', fn [mut called] (mut _ web.Request, _ &ChannelUser) !bool {
			called.add('orders')
			return true
		})
	})

	authed := c.acting_as(ChannelUser{
		id: 1
	})
	authed.post('/broadcasting/auth', {
		'channel_name': 'private-orders.42'
	}).assert_status(400)
	authed.post('/broadcasting/auth', {
		'socket_id': '123.456'
	}).assert_status(400)
	authed.post('/broadcasting/auth', {
		'socket_id':    '123'
		'channel_name': 'private-orders.42'
	}).assert_status(400)
	authed.post_json('/broadcasting/auth', {
		'socket_id':    json2.Any(123.456)
		'channel_name': json2.Any('private-orders.42')
	}).assert_status(400).assert_see('socket_id')
	subscribe(authed, 'private-orders 42').assert_status(400)

	assert called.all() == [], 'the callback ran for a malformed request'
}

struct Logs {
mut:
	mu   &sync.Mutex = sync.new_mutex()
	text string
}

fn (mut l Logs) write(buf []u8) !int {
	l.mu.lock()
	l.text += buf.bytestr()
	l.mu.unlock()
	return buf.len
}

fn (mut l Logs) all() string {
	l.mu.lock()
	defer {
		l.mu.unlock()
	}
	return l.text
}

fn test_a_callbacks_error_fails_the_subscription() {
	mut logs := &Logs{}
	c := new(laravel.Options{
		root:       '/nonexistent-laravel-root'
		env:        reverb_env
		logger:     log.new(log.new_text_handler(logs))
		middleware: fn (mut m laravel.Middleware, _ &config.Config) {
			m.web << web.Middleware(auth.Session[ChannelUser]{})
		}
		routes:     laravel.Routes{
			channels: fn (mut channel routing.Channels) {
				channel.private[ChannelUser]('orders.{order}', fn (mut _ web.Request, _ &ChannelUser) !bool {
					return error('the users table is gone')
				})
			}
		}
	})

	subscribe(c.acting_as(ChannelUser{ id: 1 }), 'private-orders.42').assert_status(500)
	assert logs.all().contains('the users table is gone'), logs.all()
}

fn test_unauthenticated_channel_callbacks_return_forbidden_even_with_a_login_route() {
	mut called := &Seen{}
	c := new(laravel.Options{
		root:       '/nonexistent-laravel-root'
		env:        reverb_env
		middleware: fn (mut m laravel.Middleware, _ &config.Config) {
			m.web << web.Middleware(auth.Session[ChannelUser]{})
		}
		routes:     laravel.Routes{
			web:      fn (mut route routing.Router, _ &config.Config) {
				route.get('/login', fn (mut _ web.Request) web.Response {
					return web.text('login')
				}).name('login')
			}
			channels: fn [mut called] (mut channel routing.Channels) {
				channel.private[ChannelUser]('orders.{order}', fn [mut called] (mut _ web.Request, _ &ChannelUser) !bool {
					called.add('orders')
					return true
				})
			}
		}
	})

	// A guest's form request, as Echo sends, gets a 403, not a redirect to
	// /login.
	subscribe(c, 'private-orders.42').assert_forbidden()
	c.post_json('/broadcasting/auth', {
		'socket_id':    '123.456'
		'channel_name': 'private-orders.42'
	}).assert_forbidden()
	assert called.all() == [], 'the callback ran for a guest'
}

fn test_only_a_reverb_connection_grants_subscriptions() {
	c := channels_app(env_with({
		'BROADCAST_CONNECTION': 'log'
	}), fn (mut channel routing.Channels) {
		channel.private[ChannelUser]('orders.{order}', fn (mut _ web.Request, _ &ChannelUser) !bool {
			return true
		})
	})

	subscribe(c.acting_as(ChannelUser{ id: 1 }), 'private-orders.42').assert_forbidden()
}

fn refusals(env map[string]string, mut logs Logs) &Client {
	return new(laravel.Options{
		root:       '/nonexistent-laravel-root'
		env:        env
		logger:     log.new(log.new_text_handler(logs))
		middleware: fn (mut m laravel.Middleware, _ &config.Config) {
			m.web << web.Middleware(auth.Session[ChannelUser]{})
		}
		routes:     laravel.Routes{
			channels: fn (mut channel routing.Channels) {
				channel.private[ChannelUser]('orders.{order}', fn (mut r web.Request, _ &ChannelUser) !bool {
					return r.path_value('order') == '42'
				})
			}
		}
	})
}

fn logged(mut logs Logs, channel string, want string) {
	for line in logs.all().split_into_lines() {
		if line.contains('broadcast subscription refused') && line.contains('channel=${channel} ') {
			assert line.contains(want), 'the refusal of ${channel} logs\n${line}\nwant it to contain ${want}'
			return
		}
	}
	assert false, 'nothing logged why ${channel} was refused:\n${logs.all()}'
}

fn test_refused_subscriptions_log_why() {
	mut logs := &Logs{}
	c := refusals(reverb_env, mut logs)
	user := ChannelUser{
		id: 1
	}
	authed := c.acting_as(user)
	subscribe(c, 'private-orders.42').assert_forbidden()
	subscribe(authed, 'private-orders.7').assert_forbidden()
	subscribe(authed, 'private-invoices.42').assert_forbidden()
	subscribe(authed, 'presence-orders.42').assert_forbidden()

	logged(mut logs, 'private-orders.42', 'level=INFO msg="broadcast subscription refused" channel=private-orders.42 reason="the visitor isn\'t signed in"')
	logged(mut logs, 'private-orders.7', 'level=INFO msg="broadcast subscription refused" channel=private-orders.7 reason="the channel\'s callback refused the user"')
	logged(mut logs, 'private-invoices.42', 'level=WARN msg="broadcast subscription refused" channel=private-invoices.42 reason="no private channel in Routes.channels matches it"')
	logged(mut logs, 'presence-orders.42', 'reason="no presence channel in Routes.channels matches it"')

	mut log_logs := &Logs{}
	other := refusals(env_with({
		'BROADCAST_CONNECTION': 'log'
	}), mut log_logs)
	subscribe(other.acting_as(user), 'private-orders.42').assert_forbidden()
	logged(mut log_logs, 'private-orders.42', 'level=WARN msg="broadcast subscription refused" channel=private-orders.42 reason="broadcast: the connection \\"log\\" can\'t authorize subscriptions: only a Reverb connection can"')
}

fn test_channels_sign_with_the_connection_they_are_via() {
	c := channels_app(env_with({
		'BROADCAST_CONNECTION': 'log'
	}), fn (mut channel routing.Channels) {
		channel.via('reverb')
		channel.private[ChannelUser]('orders.{order}', fn (mut _ web.Request, _ &ChannelUser) !bool {
			return true
		})
	})

	subscribe(c.acting_as(ChannelUser{ id: 1 }), 'private-orders.42').assert_ok().assert_exact_json({
		'auth': signed('123.456:private-orders.42')
	})
}

fn test_authorization_runs_the_web_middleware() {
	c := channels_app(reverb_env, fn (mut channel routing.Channels) {
		channel.private[ChannelUser]('orders.{order}', fn (mut r web.Request, _ &ChannelUser) !bool {
			return r.has_session()
		})
	})

	authed := c.acting_as(ChannelUser{
		id: 1
	})
	subscribe(authed, 'private-orders.42').assert_ok()
	subscribe(authed.with_header('Sec-Fetch-Site', 'cross-site'), 'private-orders.42').assert_status(419)
}

struct OrderShipped {
	order_id i64    @[json: 'order_id']
	note     string @[skip]
}

fn (e OrderShipped) broadcast_on() []broadcast.Channel {
	return [broadcast.private('orders.42')]
}

fn test_a_fake_records_the_broadcasts_of_a_request() {
	c := new(laravel.Options{
		root:   '/nonexistent-laravel-root'
		env:    {
			'APP_ENV': 'testing'
		}
		routes: laravel.Routes{
			api: fn (mut route routing.Router, _ &config.Config) {
				route.post('/ship', fn (mut r web.Request) web.Response {
					ctx := broadcast.to_others(r.ctx)
					broadcast.from(r.ctx).event(ctx, OrderShipped{
						order_id: 42
						note:     'fragile'
					}) or { return web.fail(err) }
					broadcast.send(ctx, broadcast.private('exports.1'), 'export.progress',
						{
						'percent': 75
					}) or { return web.fail(err) }
					return web.no_content()
				})
			}
		}
	})
	broadcasts := broadcasttest.new(c.context())

	c.with_header('X-Socket-ID', '111.222').post_json('/api/ship', map[string]string{}).assert_no_content()

	broadcasts.assert_broadcasted_times[OrderShipped](1)
	broadcasts.assert_broadcasted_matching(fn (_ OrderShipped, m broadcasttest.Broadcast) bool {
		return m.socket == '111.222' && m.connection == 'discard' && m.data == '{"order_id":42}'
	})
	progress := broadcasts.named('export.progress')
	assert progress.len == 1
	assert isnil(progress[0].event)
	assert progress[0].data == '{"percent":75}'
	assert progress[0].channels[0] == broadcast.private('exports.1')

	c.with_header('X-Socket-ID', 'not-a-socket').post_json('/api/ship', map[string]string{}).assert_status(400)
}

fn test_the_default_broadcast_connection_must_work() {
	for name, env in {
		'an unknown connection':       {
			'BROADCAST_CONNECTION': 'pusher'
		}
		'Reverb without a secret':     {
			'BROADCAST_CONNECTION': 'reverb'
		}
		"a driver that isn't one":     {
			'BROADCAST_CONNECTION': 'ably'
		}
		'an unknown queue connection': {
			'BROADCAST_QUEUE_CONNECTION': 'nowhere'
		}
	} {
		mut all := env.clone()
		all['APP_ENV'] = 'testing'
		laravel.new(laravel.Options{
			root:      '/nonexistent-laravel-root'
			env:       all
			configure: fn [name] (mut cfg config.Config, mut _ config.Env) {
				if name == "a driver that isn't one" {
					cfg.broadcasting.connections['ably'] = config.BroadcastConnection{
						driver: 'ably'
					}
				}
			}
		}) or {
			assert err.msg().contains('broadcast'), '${name}: ${err.msg()}'
			continue
		}
		assert false, 'an application with ${name} starts'
	}
}

// Failing is a broadcast connection whose server is down.
struct Failing {}

fn (f Failing) publish(_ context.Context, _ broadcast.Message) ! {
	return error('reverb is down')
}

fn test_a_dispatched_event_broadcasts_before_its_listeners_run() {
	mut seen := &Seen{}
	mut holder := &FakeHolder{}
	c := new(laravel.Options{
		root:      '/nonexistent-laravel-root'
		env:       {
			'APP_ENV': 'testing'
		}
		listeners: [
			laravel.Listener(event.listen(fn [mut seen, holder] (_ context.Context, _ OrderShipped) ! {
				seen.add(holder.fake.broadcasts().len.str())
			})),
		]
		routes:    laravel.Routes{
			api: fn (mut route routing.Router, _ &config.Config) {
				route.post('/ship', fn (mut r web.Request) web.Response {
					event.dispatch(broadcast.to_others(r.ctx), OrderShipped{
						order_id: 42
					}) or { return web.fail(err) }
					return web.no_content()
				})
			}
		}
	})
	holder.fake = broadcasttest.new(c.context())

	c.with_header('X-Socket-ID', '111.222').post_json('/api/ship', map[string]string{}).assert_no_content()

	holder.fake.assert_broadcasted_matching(fn (_ OrderShipped, m broadcasttest.Broadcast) bool {
		return m.socket == '111.222'
	})
	assert seen.all() == ['1'], 'the listener should run once, after the broadcast'
}

@[heap]
struct FakeHolder {
mut:
	fake &broadcasttest.Fake = unsafe { nil }
}

fn test_a_failed_broadcast_doesnt_stop_the_listeners() {
	mut ran := &Seen{}
	mut logs := &Logs{}
	c := new(laravel.Options{
		root:      '/nonexistent-laravel-root'
		drivers:   [sqlite.driver]
		env:       {
			'APP_ENV':          'testing'
			'DATABASE_URL':     'sqlite::memory:'
			'QUEUE_CONNECTION': 'sync'
		}
		logger:    log.new(log.new_text_handler(logs))
		listeners: [
			laravel.Listener(event.listen(fn [mut ran] (_ context.Context, e OrderShipped) ! {
				ran.add(e.note)
				if e.note == 'fail' {
					return error('the warehouse is closed')
				}
			})),
		]
		routes:    laravel.Routes{
			api: fn (mut route routing.Router, _ &config.Config) {
				route.post('/ship', fn (mut r web.Request) web.Response {
					mut failure := ''
					event.dispatch(r.ctx, OrderShipped{
						order_id: 42
						note:     'fail'
					}) or { failure = err.msg() }
					mut committed := true
					db.transaction(r.ctx, fn (ctx context.Context) ! {
						event.dispatch(ctx, OrderShipped{
							order_id: 42
						})!
					}) or { committed = false }
					return web.json({
						'broadcast':        failure.contains('reverb is down')
						'listener':         failure.contains('the warehouse is closed')
						'after the commit': committed
					})
				})
			}
		}
	})
	broadcast.from(c.context()).fake(Failing{})

	c.post_json('/api/ship', map[string]string{}).assert_ok().assert_exact_json({
		'broadcast':        true
		'listener':         true
		'after the commit': true
	})
	assert logs.all().contains('reverb is down'), 'the failed broadcast went unreported:\n${logs.all()}'
	assert ran.all().len == 2, 'the listener ran ${ran.all().len} times, want once for each dispatch, despite the failed broadcasts'
}

struct ShipBody {
	id        i64
	roll_back bool
}

fn test_an_event_dispatched_in_a_transaction_broadcasts_at_the_commit() {
	mut holder := &FakeHolder{}
	mut during := &Seen{}
	c := new(laravel.Options{
		root:    '/nonexistent-laravel-root'
		drivers: [sqlite.driver]
		env:     {
			'APP_ENV':      'testing'
			'DATABASE_URL': 'sqlite::memory:'
		}
		routes:  laravel.Routes{
			api: fn [holder, mut during] (mut route routing.Router, _ &config.Config) {
				route.post('/ship', fn [holder, mut during] (mut r web.Request) web.Response {
					body := r.bind[ShipBody]() or { return web.fail(err) }
					before := holder.fake.broadcasts().len
					db.transaction(r.ctx, fn [body, holder, mut during, before] (ctx context.Context) ! {
						event.dispatch(ctx, OrderShipped{
							order_id: body.id
						})!
						during.add((holder.fake.broadcasts().len - before).str())
						if body.roll_back {
							return error('the warehouse is closed')
						}
					}) or { return web.abort(409) }
					return web.no_content()
				})
			}
		}
	})
	holder.fake = broadcasttest.new(c.context())

	c.post_json('/api/ship', {
		'id': 42
	}).assert_no_content()
	c.post_json('/api/ship', {
		'id':        json2.Any(7)
		'roll_back': json2.Any(true)
	}).assert_status(409)

	holder.fake.assert_broadcasted_times[OrderShipped](1)
	holder.fake.assert_broadcasted_matching(fn (_ OrderShipped, m broadcasttest.Broadcast) bool {
		return m.queued && m.data == '{"order_id":42}'
	})
	assert during.all() == ['0', '0'], 'inside the transactions, broadcasts had been published'
}

fn test_a_faked_event_doesnt_broadcast() {
	c := new(laravel.Options{
		root:   '/nonexistent-laravel-root'
		env:    {
			'APP_ENV': 'testing'
		}
		routes: laravel.Routes{
			api: fn (mut route routing.Router, _ &config.Config) {
				route.post('/ship', fn (mut r web.Request) web.Response {
					event.dispatch(r.ctx, OrderShipped{
						order_id: 42
					}) or { return web.fail(err) }
					return web.no_content()
				})
			}
		}
	})
	broadcasts := broadcasttest.new(c.context())
	events := eventtest.new(c.context())

	c.post_json('/api/ship', map[string]string{})

	events.assert_dispatched[OrderShipped]()
	broadcasts.assert_nothing_broadcasted()
}

struct BroadcastCheck {}

fn (d BroadcastCheck) name() string {
	return 'dispatch:check'
}

fn (d BroadcastCheck) description() string {
	return 'Broadcast a message'
}

fn (d BroadcastCheck) run(ctx context.Context, mut _ console.Console) ! {
	broadcast.send_now(ctx, broadcast.private('exports.1'), 'export.done', {
		'percent': 100
	})!
}

fn test_broadcast_functions_reach_the_application_of_their_context() {
	c := new(laravel.Options{
		root:     '/nonexistent-laravel-root'
		env:      {
			'APP_ENV': 'testing'
		}
		commands: [console.Command(BroadcastCheck{})]
	})
	broadcasts := broadcasttest.new(c.context())
	ctx := c.context()

	c.command('dispatch:check').assert_successful()
	broadcast.on_queue('exports').send(ctx, broadcast.private('exports.1'), 'export.progress',
		{
		'percent': 75
	})!
	broadcast.from(ctx).event(ctx, OrderShipped{
		order_id: 42
	})!

	done := broadcasts.named('export.done')
	assert done.len == 1 && !done[0].queued, 'the command\'s broadcast should publish at once'
	progress := broadcasts.named('export.progress')
	assert progress.len == 1 && progress[0].queued && progress[0].queue == 'exports'
	broadcasts.assert_broadcasted_times[OrderShipped](1)
}

struct OrderShippedNow {
	order_id i64 @[json: 'order_id']
}

fn (e OrderShippedNow) broadcast_on() []broadcast.Channel {
	return [broadcast.private('orders.42')]
}

fn (e OrderShippedNow) broadcast_now() bool {
	return true
}

struct InvoicePaid {}

fn (e InvoicePaid) broadcast_on() []broadcast.Channel {
	return [broadcast.public('invoices')]
}

fn (e InvoicePaid) broadcast_queue() (string, string) {
	return '', 'invoices'
}

fn queued_on(b broadcasttest.Broadcast, name string) bool {
	return b.queued && b.queue_connection == 'sync' && b.queue == name
}

fn test_a_broadcast_queues_unless_it_publishes_now() {
	c := new(laravel.Options{
		root:   '/nonexistent-laravel-root'
		env:    {
			'APP_ENV':                    'testing'
			'BROADCAST_QUEUE_CONNECTION': 'sync'
			'BROADCAST_QUEUE':            'broadcasts'
		}
		routes: laravel.Routes{
			api: fn (mut route routing.Router, _ &config.Config) {
				route.post('/ship', fn (mut r web.Request) web.Response {
					ctx := r.ctx
					progress := {
						'percent': 75
					}
					event.dispatch(ctx, OrderShipped{
						order_id: 42
					}) or { return web.fail(err) }
					event.dispatch(ctx, OrderShippedNow{
						order_id: 42
					}) or { return web.fail(err) }
					event.dispatch(ctx, InvoicePaid{}) or { return web.fail(err) }
					broadcast.on_queue('exports').send(ctx, broadcast.private('exports.1'),
						'export.progress', progress) or { return web.fail(err) }
					broadcast.send_now(ctx, broadcast.private('exports.1'), 'export.done',
						progress) or { return web.fail(err) }
					return web.no_content()
				})
			}
		}
	})
	broadcasts := broadcasttest.new(c.context())

	c.post_json('/api/ship', map[string]string{}).assert_no_content()

	broadcasts.assert_broadcasted_matching(fn (_ OrderShipped, b broadcasttest.Broadcast) bool {
		return queued_on(b, 'broadcasts')
	})
	broadcasts.assert_broadcasted_matching(fn (_ InvoicePaid, b broadcasttest.Broadcast) bool {
		return queued_on(b, 'invoices')
	})
	broadcasts.assert_broadcasted_matching(fn (_ OrderShippedNow, b broadcasttest.Broadcast) bool {
		return !b.queued
	})
	progress := broadcasts.named('export.progress')
	assert progress.len == 1 && queued_on(progress[0], 'exports')
	done := broadcasts.named('export.done')
	assert done.len == 1 && !done[0].queued
}

// Flaky is a broadcast connection whose server fails its first publishes.
@[heap]
struct Flaky {
mut:
	mu        &sync.Mutex = sync.new_mutex()
	failures  int
	published []broadcast.Message
}

fn (mut f Flaky) publish(_ context.Context, message broadcast.Message) ! {
	f.mu.lock()
	defer {
		f.mu.unlock()
	}
	if f.failures > 0 {
		f.failures--
		return error('reverb is down')
	}
	f.published << message
}

fn (mut f Flaky) messages() []broadcast.Message {
	f.mu.lock()
	defer {
		f.mu.unlock()
	}
	return f.published.clone()
}

fn queued_broadcasts_app() &Client {
	return new(laravel.Options{
		root:       '/nonexistent-laravel-root'
		drivers:    [sqlite.driver]
		migrations: [
			db.Migration{
				name: '0001_01_01_000002_create_jobs_table'
				run:  queue.create_tables
			},
		]
		env:        {
			'APP_ENV':          'testing'
			'QUEUE_CONNECTION': 'database'
		}
	}, refresh_database: true)
}

fn test_a_worker_publishes_a_queued_broadcast_and_retries_it() {
	mut reverb := &Flaky{
		failures: 1
	}
	c := queued_broadcasts_app()
	broadcast.from(c.context()).fake(reverb)

	ctx := broadcast.except_socket(c.context(), '111.222')
	event.dispatch(ctx, OrderShipped{
		order_id: 42
		note:     'fragile'
	})!
	c.assert_database_count('jobs', 1)
	assert reverb.messages().len == 0, 'the broadcast published before a worker ran'

	c.command('queue:work --stop-when-empty').assert_successful().assert_error_output_contains('reverb is down')
	c.assert_database_count('jobs', 1)
	c.travel(2 * time.second)
	c.command('queue:work --stop-when-empty').assert_successful()

	c.assert_database_count('jobs', 0)
	got := reverb.messages()
	assert got.len == 1, 'the worker published ${got.len} messages, want one after the retry'
	m := got[0]
	assert m.name == 'OrderShipped'
	assert m.channels == [broadcast.private('orders.42')]
	assert m.data == '{"order_id":42}'
	assert m.socket == '111.222'
	assert m.connection == 'discard'
}

fn billing_channels() laravel.ServiceProvider {
	return laravel.ServiceProvider{
		name:     'billing'
		register: fn (mut app laravel.Registrar) {
			app.channels(fn (mut channel routing.Channels) {
				channel.private_request('billing.invoices.{invoice}', fn (mut r web.Request) !bool {
					return r.path_value('invoice') == '9'
				})
			})
		}
	}
}

fn test_a_packages_channels_authorize_alongside_the_applications() {
	c := new(laravel.Options{
		root:       '/nonexistent-laravel-root'
		env:        reverb_env
		providers:  [billing_channels()]
		middleware: fn (mut m laravel.Middleware, _ &config.Config) {
			m.web << web.Middleware(auth.Session[ChannelUser]{})
		}
		routes:     laravel.Routes{
			channels: fn (mut channel routing.Channels) {
				channel.private[ChannelUser]('orders.{order}', fn (mut _ web.Request, _ &ChannelUser) !bool {
					return true
				})
			}
		}
	})

	authed := c.acting_as(ChannelUser{
		id: 1
	})
	subscribe(authed, 'private-billing.invoices.9').assert_ok()
	subscribe(authed, 'private-billing.invoices.10').assert_forbidden()
	subscribe(authed, 'private-orders.42').assert_ok()

	alone := new(laravel.Options{
		root:      '/nonexistent-laravel-root'
		env:       reverb_env
		providers: [billing_channels()]
	})
	subscribe(alone, 'private-billing.invoices.9').assert_ok()
}

fn test_a_queued_broadcast_fails_for_good_only_when_reverb_refuses_it_for_good() {
	for status, permanent in {
		401: true
		429: false
		503: false
	} {
		c := queued_broadcasts_app()
		mut fake := httpclienttest.new(c.context())
		fake.respond('reverb.test/*', httpclienttest.status(status))
		broadcast.from(c.context()).fake(broadcast.Reverb{
			app_id: 'app'
			key:    'key'
			secret: 'secret'
			url:    'http://reverb.test'
		})

		event.dispatch(c.context(), OrderShipped{
			order_id: 42
		})!
		c.command('queue:work --stop-when-empty').assert_successful()

		c.assert_database_count('failed_jobs', if permanent { 1 } else { 0 })
		c.assert_database_count('jobs', if permanent { 0 } else { 1 })
	}
}

struct OrderCancelled {}

fn (e OrderCancelled) broadcast_on() []broadcast.Channel {
	return [broadcast.public('orders')]
}

fn test_the_fakes_assertions_pass_for_what_was_broadcast_and_fail_otherwise() {
	c := new(laravel.Options{
		root: '/nonexistent-laravel-root'
		env:  {
			'APP_ENV': 'testing'
		}
	})
	mut broadcasts := broadcasttest.new(c.context())
	mut failures := &Seen{}
	broadcasts.report_to(fn [mut failures] (message string) {
		failures.add(message)
	})
	broadcast.from(c.context()).event(c.context(), OrderShipped{
		order_id: 42
	})!

	broadcasts.assert_broadcasted[OrderShipped]()
	broadcasts.assert_broadcasted_times[OrderShipped](1)
	broadcasts.assert_not_broadcasted[OrderCancelled]()
	broadcasts.assert_broadcasted_matching(fn (e OrderShipped, b broadcasttest.Broadcast) bool {
		return e.order_id == 42 && b.channels[0].str() == 'private-orders.42'
			&& (b.payload().get_attr('order_id') or { jinja.none_value }).str() == '42'
	})
	assert failures.all() == [], 'passing assertions failed: ${failures.all()}'

	broadcasts.assert_broadcasted[OrderCancelled]()
	broadcasts.assert_broadcasted_times[OrderShipped](2)
	broadcasts.assert_not_broadcasted[OrderShipped]()
	broadcasts.assert_nothing_broadcasted()
	broadcasts.assert_broadcasted_matching(fn (e OrderShipped, _ broadcasttest.Broadcast) bool {
		return e.order_id == 7
	})
	got := failures.all()
	assert got.len == 5, '${got.len} of 5 failing assertions failed: ${got}'
	assert got[0].contains('OrderShipped on private-orders.42'), got[0]
	assert got[4].contains('{"order_id":42}'), got[4]
}
