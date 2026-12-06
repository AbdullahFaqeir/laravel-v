// The broadcaster and its connections, as the Go port's
// broadcast/broadcast_test.go and connection_test.go check them.
module broadcast

import context
import crypto.hmac
import crypto.md5
import crypto.sha256
import net.urllib
import sync
import laravel.httpclient
import laravel.httpclienttest
import laravel.jinja
import laravel.jsontext
import laravel.log

struct OrderShipped {
	order_id        i64    @[json: 'order_id']
	tracking_number string @[json: 'tracking_number']
	internal_note   string @[skip]
}

fn (e OrderShipped) broadcast_on() []Channel {
	return [private('orders.${e.order_id}'), public('shipping')]
}

// Published is an event as a Reverb server received it.
struct Published {
	name      string
	channels  []string
	data      string
	socket_id string
}

// Server records the events a fake Reverb server takes.
@[heap]
struct Server {
mut:
	mu     &sync.Mutex = sync.new_mutex()
	events []Published
}

fn (mut s Server) events() []Published {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	return s.events.clone()
}

// new_context is a context with an HTTP client that a fake answers.
fn new_context() (context.Context, &httpclienttest.Fake) {
	ctx := httpclient.with_client(context.background(), httpclient.new())
	fake := httpclienttest.try_new(ctx) or { panic(err) }
	return ctx, fake
}

// fake_reverb makes the fake answer the requests to host as a Reverb server
// that checks each request's signature, as the Pusher HTTP API describes
// it, and records the events it takes.
fn fake_reverb(mut fake httpclienttest.Fake, host string, status int) (Reverb, &Server) {
	settings := Reverb{
		app_id: 'app'
		key:    'key'
		secret: 'secret'
		url:    'http://${host}'
	}
	mut server := &Server{}
	fake.respond(host + '/*', httpclienttest.answer_func(fn [settings, mut server, status] (req &httpclienttest.Request) httpclienttest.Answer {
		body := req.body.bytestr()
		u := urllib.parse(req.url) or { return httpclienttest.status(400) }
		query := urllib.parse_query(u.raw_query) or { return httpclienttest.status(400) }
		if req.method != 'POST' || u.path != '/apps/app/events'
			|| query.get('body_md5') or { '' } != md5.hexhash(body) {
			return httpclienttest.text('bad request').with_status(400)
		}
		signature := query.get('auth_signature') or { '' }
		mut keys := query.to_map().keys().filter(it != 'auth_signature')
		keys.sort()
		pairs := keys.map(it + '=' + query.get(it) or { '' })
		want := hmac.new(settings.secret.bytes(), ('POST\n/apps/app/events\n' + pairs.join('&')).bytes(),
			sha256.sum, sha256.block_size).hex()
		if query.get('auth_key') or { '' } != 'key' || signature != want {
			return httpclienttest.text('bad signature').with_status(401)
		}
		event := jinja.from_json(body) or { return httpclienttest.status(400) }
		mut channels := []string{}
		mut it := (event.get_attr('channels') or { jinja.none_value }).try_iter() or {
			return httpclienttest.status(400)
		}
		for {
			c := it.next() or { break }
			channels << c.as_str() or { '' }
		}
		server.mu.lock()
		server.events << Published{
			name:      field_text(event, 'name')
			channels:  channels
			data:      field_text(event, 'data')
			socket_id: field_text(event, 'socket_id')
		}
		server.mu.unlock()
		return httpclienttest.status(status)
	}))
	return settings, server
}

fn field_text(v jinja.Value, key string) string {
	return (v.get_attr(key) or { jinja.none_value }).as_str() or { '' }
}

fn broadcaster(connection Connection) Broadcaster {
	return new(
		default:     'reverb'
		connections: {
			'reverb': connection
		}
	)
}

fn test_an_event_publishes_its_json_to_its_channels() {
	ctx, mut fake := new_context()
	settings, mut server := fake_reverb(mut fake, 'reverb.test', 200)

	broadcaster(settings).event(ctx, OrderShipped{
		order_id:        42
		tracking_number: 'TRACK-123'
		internal_note:   'Packed by warehouse B'
	})!

	assert server.events() == [
		Published{
			name:     'OrderShipped'
			channels: ['private-orders.42', 'shipping']
			data:     '{"order_id":42,"tracking_number":"TRACK-123"}'
		},
	]
}

struct ExportProgress {
	export_id int
	percent   int
	silent    bool
}

fn (e &ExportProgress) broadcast_on() []Channel {
	return [private('exports.${e.export_id}')]
}

fn (e &ExportProgress) broadcast_as() string {
	return 'export.progress'
}

fn (e &ExportProgress) broadcast_with() jinja.Value {
	return jsontext.value({
		'percent': e.percent
	})
}

fn (e &ExportProgress) broadcast_when() bool {
	return !e.silent
}

fn (e &ExportProgress) broadcast_via() string {
	return 'second'
}

fn test_an_events_methods_name_shape_skip_and_route_its_broadcast() {
	ctx, mut fake := new_context()
	first, mut first_server := fake_reverb(mut fake, 'first.test', 200)
	second, mut second_server := fake_reverb(mut fake, 'second.test', 200)
	b := new(
		default:     'first'
		connections: {
			'first':  Connection(first)
			'second': second
		}
	)

	b.event(ctx, &ExportProgress{
		export_id: 7
		percent:   75
	})!
	b.event(ctx, &ExportProgress{
		export_id: 7
		percent:   80
		silent:    true
	})!

	assert second_server.events() == [
		Published{
			name:     'export.progress'
			channels: ['private-exports.7']
			data:     '{"percent":75}'
		},
	]
	assert first_server.events() == []
}

fn test_send_publishes_a_message_that_isnt_an_event() {
	ctx, mut fake := new_context()
	settings, mut server := fake_reverb(mut fake, 'reverb.test', 200)

	broadcaster(settings).send(except_socket(ctx, '123.456'), presence('teams.7'), 'typing',
		{
		'name': 'Taylor'
	})!

	assert server.events() == [
		Published{
			name:      'typing'
			channels:  ['presence-teams.7']
			data:      '{"name":"Taylor"}'
			socket_id: '123.456'
		},
	]
}

struct Announcement {
	channels []Channel @[skip]
}

fn (e Announcement) broadcast_on() []Channel {
	return e.channels
}

fn test_more_than_a_hundred_channels_publish_in_several_requests() {
	ctx, mut fake := new_context()
	settings, mut server := fake_reverb(mut fake, 'reverb.test', 200)
	mut channels := []Channel{}
	for i in 0 .. 150 {
		channels << public('room.${i}')
	}

	broadcaster(settings).event(ctx, Announcement{
		channels: channels
	})!

	got := server.events()
	assert got.len == 2
	assert got[0].channels.len == 100
	assert got[1].channels.len == 50
	assert got[1].channels[49] == 'room.149'
}

fn test_an_event_without_channels_isnt_published() {
	ctx, mut fake := new_context()
	settings, mut server := fake_reverb(mut fake, 'reverb.test', 200)

	broadcaster(settings).event(ctx, Announcement{})!

	assert server.events() == []
}

fn status_of(err IError) int {
	c := err.code()
	return if c >= 400 && c < 600 { c } else { 500 }
}

fn test_invalid_broadcasts_fail_before_they_are_published() {
	ctx, mut fake := new_context()
	settings, mut server := fake_reverb(mut fake, 'reverb.test', 200)
	b := broadcaster(settings)
	empty := map[string]int{}

	mut failures := map[string]int{}
	b.send(ctx, private('orders 42'), 'OrderShipped', empty) or {
		failures['a channel with a space'] = status_of(err)
	}
	b.send(ctx, public(''), 'OrderShipped', empty) or { failures['an empty channel'] = status_of(err) }
	b.send(ctx, presence('a'.repeat(192)), 'OrderShipped', empty) or {
		failures['a channel over 200 bytes with its prefix'] = status_of(err)
	}
	b.send(ctx, public('orders'), 'pusher:subscribe', empty) or {
		failures['a reserved event name'] = status_of(err)
	}
	b.send(ctx, public('orders'), 'OrderShipped', [1]) or {
		failures["a payload that isn't an object"] = status_of(err)
	}
	b.send(except_socket(ctx, '123.abc'), public('orders'), 'OrderShipped', empty) or {
		failures["a socket that isn't digits.digits"] = status_of(err)
	}
	b.via('pusher').send(ctx, public('orders'), 'OrderShipped', empty) or {
		failures["a connection that isn't configured"] = status_of(err)
	}

	assert failures == {
		'a channel with a space':                   500
		'an empty channel':                         500
		'a channel over 200 bytes with its prefix': 500
		'a reserved event name':                    500
		"a payload that isn't an object":           500
		"a socket that isn't digits.digits":        400
		"a connection that isn't configured":       500
	}
	presence('a'.repeat(191)).validate()!
	assert server.events() == []
}

fn test_reverbs_refusal_is_the_broadcasts_error() {
	ctx, mut fake := new_context()
	settings, _ := fake_reverb(mut fake, 'reverb.test', 503)

	broadcaster(settings).send(ctx, public('orders'), 'OrderShipped', map[string]int{}) or {
		assert err.msg().contains('503')
		return
	}
	assert false, 'the refused broadcast succeeded'
}

fn test_a_transport_error_doesnt_show_the_signed_url() {
	ctx, mut fake := new_context()
	fake.respond('*', httpclienttest.failed_connection())
	settings := Reverb{
		app_id: 'app'
		key:    'key'
		secret: 'secret'
		url:    'http://127.0.0.1:1'
	}

	broadcaster(settings).send(ctx, public('orders'), 'OrderShipped', map[string]int{}) or {
		assert !err.msg().contains('auth_signature')
		assert !err.msg().contains('auth_key')
		return
	}
	assert false, 'the broadcast succeeded'
}

fn test_reverb_settings_are_validated() {
	valid := Reverb{
		app_id: 'my-app_1'
		key:    'key'
		secret: 'secret'
		url:    'https://ws.example.com:443/'
	}
	valid.validate()!

	for name, settings in {
		'an app ID with a slash': Reverb{
			...valid
			app_id: 'my/app'
		}
		'no secret':              Reverb{
			...valid
			secret: ''
		}
		'a URL with a path':      Reverb{
			...valid
			url: 'http://localhost:8080/reverb'
		}
		"a URL that isn't HTTP":  Reverb{
			...valid
			url: 'ws://localhost:8080'
		}
		'a URL with a password':  Reverb{
			...valid
			url: 'http://user:pass@localhost:8080'
		}
	} {
		if _ := settings.validate() {
			assert false, 'settings with ${name} are valid'
		}
	}
}

fn test_to_others_leaves_out_the_requests_socket() {
	ctx, mut fake := new_context()
	settings, mut server := fake_reverb(mut fake, 'reverb.test', 200)
	b := broadcaster(settings)
	request := with_request_socket(ctx, '111.222')
	empty := map[string]int{}

	b.send(request, public('orders'), 'everyone', empty)!
	b.send(to_others(request), public('orders'), 'others', empty)!
	b.send(to_others(ctx), public('orders'), 'no socket', empty)!

	mut sockets := map[string]string{}
	for e in server.events() {
		sockets[e.name] = e.socket_id
	}
	assert sockets == {
		'everyone':  ''
		'others':    '111.222'
		'no socket': ''
	}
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

fn test_the_log_connection_logs_what_it_would_publish() {
	mut logs := &Logs{}
	b := new(
		default:     'log'
		connections: {
			'log': Connection(Log{
				logger: log.new(log.new_text_handler(logs))
			})
		}
	)

	b.event(except_socket(context.background(), '1.2'), OrderShipped{
		order_id: 42
	})!

	want := 'level=INFO msg="broadcasting event" event=OrderShipped channels="private-orders.42, shipping" payload="{\\"order_id\\":42,\\"tracking_number\\":\\"\\"}" socket_id=1.2'
	assert logs.text.contains(want), logs.text
}

fn test_a_message_survives_json() {
	message := Message{
		name:       'OrderShipped'
		channels:   [private('orders.42'), presence('teams.7'), public('shipping')]
		data:       '{"order_id":42}'
		socket:     '111.222'
		connection: 'reverb'
	}

	encoded := message.json()
	assert encoded == '{"name":"OrderShipped","channels":["private-orders.42","presence-teams.7","shipping"],"data":{"order_id":42},"socket":"111.222","connection":"reverb"}'
	assert decode_message(encoded)! == message

	// The payload keeps its bytes.
	spaced := Message{
		...message
		data: '{"z": 1.50, "a":[1,{"b":"}"}]}'
	}
	assert decode_message(spaced.json())!.data == spaced.data

	if _ := decode_message('{"channels":["private-orders 42"]}') {
		assert false, 'a message with an invalid channel decodes'
	}
}

struct OrderUpdated {
	order_id i64         @[json: 'order_id']
	props    jinja.Value @[skip]
	extra    string      @[json: '__inertia'; omitempty]
}

fn (e OrderUpdated) broadcast_on() []Channel {
	return [private('orders.${e.order_id}')]
}

fn (e OrderUpdated) broadcast_props() jinja.Value {
	return e.props
}

fn test_an_events_inertia_props_join_its_payload() {
	ctx, mut fake := new_context()
	settings, mut server := fake_reverb(mut fake, 'reverb.test', 200)
	b := broadcaster(settings)
	status := jinja.from_json('{"order":{"status":"shipped"},"order.total":99}')!

	for e in [
		OrderUpdated{
			order_id: 42
			props:    status
		},
		OrderUpdated{
			order_id: 7
			props:    jinja.from_json('{}')!
		},
		OrderUpdated{
			order_id: 8
			props:    jinja.none_value
		},
	] {
		b.event(ctx, e)!
	}
	for name, e in {
		"props that aren't an object":      OrderUpdated{
			order_id: 1
			props:    jinja.from_json('["shipped"]')!
		}
		'a payload with its own __inertia': OrderUpdated{
			order_id: 1
			props:    status
			extra:    'mine'
		}
	} {
		b.event(ctx, e) or {
			assert err.msg().contains('Inertia'), name
			continue
		}
		assert false, 'an event with ${name} broadcasts'
	}

	assert server.events() == [
		Published{
			name:     'OrderUpdated'
			channels: ['private-orders.42']
			data:     '{"order_id":42,"__inertia":{"props":{"order":{"status":"shipped"},"order.total":99}}}'
		},
		Published{
			name:     'OrderUpdated'
			channels: ['private-orders.7']
			data:     '{"order_id":7}'
		},
		Published{
			name:     'OrderUpdated'
			channels: ['private-orders.8']
			data:     '{"order_id":8}'
		},
	]
}

struct Shipped {
	order_id i64    @[json: 'order_id']
	status   string @[json: 'status']
}

fn test_a_messages_payload_decodes_into_a_type() {
	msg := Message{
		data: '{"order_id":42,"status":"shipped"}'
	}
	assert msg.decode[Shipped]()! == Shipped{
		order_id: 42
		status:   'shipped'
	}
	bad := Message{
		data: 'not json'
	}
	if _ := bad.decode[Shipped]() {
		assert false, 'invalid JSON decodes'
	}
}

// documented has the credentials of the Pusher HTTP API's documented
// examples.
const documented = Reverb{
	app_id: '3'
	key:    '278d425bdf160c739803'
	secret: '7ad3773142a6692b25b8'
	url:    'http://localhost:8080'
}

fn test_requests_are_signed_as_the_pusher_api_documents_them() {
	body := event_body(Message{
		name: 'foo'
		data: '{"some":"data"}'
	}, [public('project-3')])
	assert body == '{"name":"foo","channels":["project-3"],"data":"{\\"some\\":\\"data\\"}"}'

	query := urllib.parse_query(documented.signed_query('/apps/3/events', body, 1353088179))!
	assert query.get('body_md5') or { '' } == 'ec365a775a4cd0599faeb73354201b6f'
	assert query.get('auth_signature') or { '' } == 'da454824c97ba181a32ccc17a72625ba02771f50b50e1e7430e47a1f3f457e6c'
}

fn test_grants_are_signed_as_the_pusher_api_documents_them() {
	assert documented.grant('1234.1234', 'private-foobar', '')! == Grant{
		auth: '278d425bdf160c739803:58df8b0c36d6982b82c3ecf6b4662e34fe8c25bba48f5369f135bf843651c3a4'
	}
	data := '{"user_id":10,"user_info":{"name":"Mr. Channel"}}'
	assert documented.grant('1234.1234', 'presence-foobar', data)! == Grant{
		auth:         '278d425bdf160c739803:fc92c2263fd5b72721e20dd1a06a900e6b3c4fbfac6cb9b098d68eb7911498a2'
		channel_data: data
	}
}

fn test_reverb_says_why_it_refused_a_broadcast_and_whether_a_retry_can_succeed() {
	for status, answer in {
		401: 'Authentication signature invalid.'
		404: 'No matching application for ID [app].'
		429: ''
		503: ''
	} {
		ctx, mut fake := new_context()
		fake.respond('*', httpclienttest.text(answer).with_status(status))
		server := Reverb{
			app_id: 'app'
			key:    'key'
			secret: 'secret'
			url:    'http://reverb.test'
		}
		mut want := 'broadcast: Reverb refused the broadcast with HTTP ${status}'
		if answer != '' {
			want += ': ' + answer
		}
		server.publish(ctx, Message{
			name:     'OrderShipped'
			channels: [public('orders')]
			data:     '{}'
		}) or {
			assert err.msg() == want
			assert err is RejectedError
			if err is RejectedError {
				assert err.status == status
				assert err.permanent() == (status in [401, 404])
			}
			continue
		}
		assert false, 'a ${status} succeeded'
	}
}

fn test_authorize_signs_private_and_presence_grants_only_with_reverb() {
	b := new(
		default:     'reverb'
		connections: {
			'reverb': Connection(documented)
			'log':    Log{}
		}
	)
	assert b.authorize('1234.1234', private('foobar'), none)! == documented.grant('1234.1234',
		'private-foobar', '')!
	grant := b.authorize('1234.1234', presence('foobar'), Member{
		id:   '10'
		info: jsontext.value({
			'name': 'Mr. Channel'
		})
	})!
	assert grant.channel_data == '{"user_id":"10","user_info":{"name":"Mr. Channel"}}'
	assert grant.json() == '{"auth":"${grant.auth}","channel_data":"{\\"user_id\\":\\"10\\",\\"user_info\\":{\\"name\\":\\"Mr. Channel\\"}}"}'
	if _ := b.authorize('1234.1234', presence('foobar'), none) {
		assert false, 'a presence grant without a member was signed'
	}
	if _ := b.authorize('1234', private('foobar'), none) {
		assert false, 'a grant for a malformed socket was signed'
	}
	b.via('log').authorize('1234.1234', private('foobar'), none) or {
		assert err.code() == 403
		return
	}
	assert false, 'the log connection signed a grant'
}
