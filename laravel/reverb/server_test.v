// The server end to end, as the Go port's internal/reverb/server_test.go
// checks it: browsers on real WebSocket connections, and the application
// through the signed HTTP API.
module reverb

import context
import crypto.hmac
import crypto.md5
import crypto.sha256
import encoding.base64
import net
import net.mbedtls
import os
import net.urllib
import rand
import sync
import time
import laravel.broadcast
import laravel.config
import laravel.httpclient
import laravel.jinja

const secret = 'secret'

@[heap]
struct TestServer {
	addr   string
	prefix string
mut:
	cancel context.CancelFn = unsafe { nil }
	served chan string = chan string{cap: 1}
}

// start serves one application, app with key key and secret secret,
// which configure may change.
fn start(configure fn (mut app config.ReverbApp)) &TestServer {
	mut app := config.new_reverb_app('app', 'key', secret)
	if configure != unsafe { nil } {
		configure(mut app)
	}
	return serve_settings(config.Reverb{
		max_request_size: 10_000
		apps:             [app]
	}, ActivityLog{})
}

fn serve_settings(settings config.Reverb, log ActivityLog) &TestServer {
	mut listener := listen_tcp('127.0.0.1:0') or { panic(err) }
	return serve_on(mut listener, settings, log)
}

fn serve_on(mut listener Acceptor, settings config.Reverb, log ActivityLog) &TestServer {
	mut background := context.background()
	ctx, cancel := context.with_cancel(mut background)
	mut prefix := settings.path.trim('/')
	if prefix != '' {
		prefix = '/' + prefix
	}
	mut s := &TestServer{
		addr:   listener.addr()
		prefix: prefix
		cancel: cancel
	}
	spawn run_server(ctx, mut listener, settings, log, s.served)
	return s
}

fn run_server(ctx context.Context, mut listener Acceptor, settings config.Reverb, log ActivityLog, served chan string) {
	serve(ctx, mut listener, settings, log) or {
		served <- err.msg()
		return
	}
	served <- ''
}

// signed_query returns the query of a signed API request, as Pusher's
// clients send it.
fn signed_query(method string, target string, body []u8, timestamp i64) string {
	path := target.all_before('?')
	mut query := map[string]string{}
	if target.contains('?') {
		for pair in target.all_after('?').split('&') {
			query[pair.all_before('=')] = pair.all_after('=')
		}
	}
	query['auth_key'] = 'key'
	query['auth_timestamp'] = timestamp.str()
	query['auth_version'] = '1.0'
	if body.len > 0 {
		query['body_md5'] = md5.sum(body).hex()
	}
	mut keys := query.keys()
	keys.sort()
	canonical := keys.map(it + '=' + query[it]).join('&')
	signature := hmac.new(secret.bytes(), (method + '\n' + path + '\n' + canonical).bytes(),
		sha256.sum, sha256.block_size).hex()
	query['auth_signature'] = signature
	keys << 'auth_signature'
	keys.sort()
	return keys.map(urllib.query_escape(it) + '=' + urllib.query_escape(query[it])).join('&')
}

// request sends a signed API request, and returns the response's status
// and its body.
fn (s &TestServer) request(method string, target string, body string) (int, string) {
	query := signed_query(method, target, body.bytes(), time.now().unix())
	return s.raw(method, s.prefix + target.all_before('?') + '?' + query, body)
}

fn (s &TestServer) raw(method string, target string, body string) (int, string) {
	mut conn := net.dial_tcp(s.addr) or { panic(err) }
	defer {
		conn.close() or {}
	}
	conn.write_string('${method} ${target} HTTP/1.1\r\nHost: ${s.addr}\r\nContent-Length: ${body.len}\r\n\r\n${body}') or {
		panic(err)
	}
	conn.set_read_deadline(time.now().add(5 * time.second))
	mut answer := []u8{}
	mut buf := []u8{len: 4096}
	for {
		n := conn.read(mut buf) or { break }
		if n <= 0 {
			break
		}
		answer << buf[..n]
	}
	text := answer.bytestr()
	status := text.all_after(' ').all_before(' ').int()
	return status, text.all_after('\r\n\r\n').trim_space()
}

fn (s &TestServer) publish(event string) (int, string) {
	return s.request('POST', '/apps/app/events', event)
}

@[heap]
struct Browser {
mut:
	conn    &net.TcpConn = unsafe { nil }
	pending []u8
	id      string
}

// dial opens a WebSocket at path with the extra headers, and returns the
// browser and the handshake's status.
fn (s &TestServer) dial(path string, headers string) (&Browser, int) {
	mut conn := net.dial_tcp(s.addr) or { panic(err) }
	conn.set_read_timeout(net.infinite_timeout)
	key := base64.encode(rand.bytes(16) or { []u8{len: 16} })
	conn.write_string('GET ${s.prefix}${path} HTTP/1.1\r\nHost: ${s.addr}\r\nConnection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: ${key}\r\n${headers}\r\n') or {
		panic(err)
	}
	mut b := &Browser{
		conn: conn
	}
	head := b.read_until_blank_line()
	return b, head.all_after(' ').all_before(' ').int()
}

fn (mut b Browser) read_until_blank_line() string {
	b.conn.set_read_deadline(time.now().add(5 * time.second))
	for {
		text := b.pending.bytestr()
		if i := text.index('\r\n\r\n') {
			b.pending = b.pending[i + 4..].clone()
			return text[..i]
		}
		mut buf := []u8{len: 4096}
		n := b.conn.read(mut buf) or { panic('the handshake failed: ${err}') }
		b.pending << buf[..n]
	}
	return ''
}

fn (s &TestServer) connect(key string) &Browser {
	b, status := s.dial('/app/${key}?protocol=7&client=js&version=8.4.0', '')
	assert status == 101, 'the handshake answered ${status}, want 101'
	return b
}

// browser returns a browser whose connection is established, with its
// socket ID.
fn (s &TestServer) browser() &Browser {
	mut b := s.connect('key')
	established := b.receive()
	assert text_of(established, 'event') == 'pusher:connection_established', established.str()
	b.id = text_of(field(established, 'data'), 'socket_id')
	return b
}

// write_frame sends a frame masked with a random key, as browsers do.
fn (mut b Browser) write_frame(fin bool, opcode u8, payload []u8) {
	mut header := [opcode, u8(0x80)]
	if fin {
		header[0] |= 0x80
	}
	if payload.len <= 125 {
		header[1] |= u8(payload.len)
	} else if payload.len <= 0xFFFF {
		header[1] |= 126
		header << u8(payload.len >> 8)
		header << u8(payload.len)
	} else {
		header[1] |= 127
		for shift := 56; shift >= 0; shift -= 8 {
			header << u8(u64(payload.len) >> u64(shift))
		}
	}
	mask := rand.bytes(4) or { [u8(1), 2, 3, 4] }
	mut masked := payload.clone()
	for i in 0 .. masked.len {
		masked[i] ^= mask[i % 4]
	}
	mut all := header.clone()
	all << mask
	all << masked
	b.conn.write(all) or { panic(err) }
}

fn (mut b Browser) send(message string) {
	b.write_frame(true, op_text, message.bytes())
}

fn (mut b Browser) take(n int, deadline time.Time) ![]u8 {
	for b.pending.len < n {
		b.conn.set_read_deadline(deadline)
		mut buf := []u8{len: 65536}
		got := b.conn.read(mut buf)!
		if got <= 0 {
			return error('EOF')
		}
		b.pending << buf[..got]
	}
	out := b.pending[..n].clone()
	b.pending = b.pending[n..].clone()
	return out
}

// read_frame reads the next frame the server sends, within wait.
fn (mut b Browser) read_frame(wait time.Duration) !(u8, []u8) {
	deadline := time.now().add(wait)
	header := b.take(2, deadline)!
	assert header[1] & 0x80 == 0, 'the server masked a frame'
	mut length := u64(header[1] & 0x7F)
	if length == 126 {
		ext := b.take(2, deadline)!
		length = u64(ext[0]) << 8 | u64(ext[1])
	} else if length == 127 {
		ext := b.take(8, deadline)!
		length = 0
		for x in ext {
			length = length << 8 | u64(x)
		}
	}
	payload := b.take(int(length), deadline)!
	return header[0] & 0x0F, payload
}

// receive returns the next message, with its data decoded when it's a
// JSON string, as pusher-js reads it.
fn (mut b Browser) receive() jinja.Value {
	opcode, payload := b.read_frame(5 * time.second) or {
		panic('expected a message within five seconds: ${err}')
	}
	assert opcode == op_text, 'expected a text message, got opcode ${opcode}: ${payload.bytestr()}'
	return decode_message(payload.bytestr())
}

fn decode_message(text string) jinja.Value {
	message := jinja.from_json(text) or { panic('the server sent ${text}, which isn\'t JSON') }
	data := field(message, 'data')
	if s := data.as_str() {
		if inner := jinja.from_json(s) {
			mut m := jinja.new_value_map()
			for key in keys_of(message) {
				m.insert(jinja.from_str(key), if key == 'data' { inner } else { field(message, key) })
			}
			return jinja.from_map(m)
		}
	}
	return message
}

fn (mut b Browser) receives_nothing() {
	if opcode, payload := b.read_frame(200 * time.millisecond) {
		assert false, 'expected no message, got opcode ${opcode}: ${payload.bytestr()}'
	}
}

// closes waits for the server's close frame, then for the connection to
// end, and returns the frame's status, or 0 when it has none.
fn (mut b Browser) closes() u16 {
	opcode, payload := b.read_frame(5 * time.second) or { panic('expected a close frame: ${err}') }
	assert opcode == op_close, 'expected a close frame, got opcode ${opcode} ${payload.bytestr()}'
	if _, _ := b.read_frame(5 * time.second) {
		assert false, 'expected the server to end the connection'
	}
	if payload.len < 2 {
		return 0
	}
	return u16(payload[0]) << 8 | u16(payload[1])
}

fn (b &Browser) auth(channel string, channel_data string) string {
	mut message := b.id + ':' + channel
	if channel_data != '' {
		message += ':' + channel_data
	}
	return 'key:' + hmac.new(secret.bytes(), message.bytes(), sha256.sum, sha256.block_size).hex()
}

// subscribe subscribes to channel, signing the subscription when the
// channel's private, and returns the server's answer.
fn (mut b Browser) subscribe(channel string, member string) jinja.Value {
	mut data := '{"channel":' + quote(channel)
	if member != '' {
		data += ',"channel_data":' + quote(member)
	}
	if kind_of(channel) != .public {
		data += ',"auth":' + quote(b.auth(channel, member))
	}
	b.send('{"event":"pusher:subscribe","data":' + data + '}}')
	return b.receive()
}

fn field(v jinja.Value, key string) jinja.Value {
	return v.get_attr(key) or { jinja.none_value }
}

fn text_of(v jinja.Value, key string) string {
	return field(v, key).as_str() or { '' }
}

fn keys_of(v jinja.Value) []string {
	mut keys := []string{}
	mut it := v.try_iter() or { return keys }
	for {
		key := it.next() or { break }
		keys << key.as_str() or { key.str() }
	}
	return keys
}

// canonical writes a JSON value with its objects' keys sorted, so two
// values compare as text.
fn canonical(v jinja.Value) string {
	if v.kind() == .map {
		mut keys := keys_of(v)
		keys.sort()
		return '{' + keys.map(quote(it) + ':' + canonical(field(v, it))).join(',') + '}'
	}
	if v.kind() == .seq {
		mut items := []string{}
		mut it := v.try_iter() or { return '[]' }
		for {
			item := it.next() or { break }
			items << canonical(item)
		}
		return '[' + items.join(',') + ']'
	}
	return jinja.marshal(v) or { '' }
}

// equal_json fails the test unless got equals the JSON want.
fn equal_json(got jinja.Value, want string) {
	expected := jinja.from_json(want) or { panic(err) }
	assert canonical(got) == canonical(expected)
}

fn json_of(text string) jinja.Value {
	return jinja.from_json(text) or { jinja.from_str(text) }
}

fn test_publishes_events_to_subscribers_except_the_sender() {
	server := start(unsafe { nil })
	mut sender, mut other := server.browser(), server.browser()
	mut pair := [sender, other]
	for mut b in pair {
		equal_json(b.subscribe('orders', ''), '{"event":"pusher_internal:subscription_succeeded","channel":"orders","data":{}}')
	}

	status, body := server.publish('{"name":"OrderShipped","channels":["orders","nobody-listens"],"data":"{\\"order_id\\":42}","socket_id":"${sender.id}","info":"subscription_count"}')
	assert status == 200, body
	equal_json(json_of(body), '{"channels":{"orders":{"subscription_count":2},"nobody-listens":{}}}')
	equal_json(other.receive(), '{"event":"OrderShipped","channel":"orders","data":{"order_id":42}}')
	sender.receives_nothing()

	connections_status, connections := server.request('GET', '/apps/app/connections', '')
	assert connections_status == 200
	equal_json(json_of(connections), '{"connections":2}')
}

fn test_the_frameworks_broadcaster_publishes() {
	server := start(unsafe { nil })
	mut listener := server.browser()
	listener.subscribe('private-orders.1', '')

	ctx := httpclient.with_client(context.background(), httpclient.new())
	mut settings := broadcast.Reverb{
		app_id: 'app'
		key:    'key'
		secret: secret
		url:    'http://' + server.addr
	}
	settings.publish(ctx, broadcast.Message{
		name:     'OrderShipped'
		channels: [broadcast.private('orders.1'), broadcast.public('elsewhere')]
		data:     '{"order":{"id":1,"note":"café \\"fragile\\""}}'
	})!

	equal_json(listener.receive(), '{"event":"OrderShipped","channel":"private-orders.1","data":{"order":{"id":1,"note":"café \\"fragile\\""}}}')

	wrong := broadcast.Reverb{
		...settings
		secret: 'wrong'
	}
	if _ := wrong.publish(ctx, broadcast.Message{
		name:     'OrderShipped'
		channels: [broadcast.public('orders')]
		data:     '{}'
	})
	{
		assert false, 'publishing with the wrong secret succeeded'
	}
}

fn test_private_channels_need_a_signature_for_this_socket() {
	server := start(unsafe { nil })
	mut owner, mut thief := server.browser(), server.browser()

	stolen := owner.auth('private-orders.1', '')
	thief.send('{"event":"pusher:subscribe","data":{"channel":"private-orders.1","auth":"${stolen}"}}')
	equal_json(thief.receive(), '{"event":"pusher:error","data":{"code":4009,"message":"Connection is unauthorized"}}')
	thief.send('{"event":"pusher:subscribe","data":{"channel":"private-orders.1"}}')
	equal_json(field(thief.receive(), 'data'), '{"code":4009,"message":"Connection is unauthorized"}')
	// A presence signature covers its member, so another member can't be
	// claimed with it.
	signed := owner.auth('presence-team.1', '{"user_id":1}')
	owner.send('{"event":"pusher:subscribe","data":{"channel":"presence-team.1","auth":"${signed}","channel_data":"{\\"user_id\\":2}"}}')
	equal_json(field(owner.receive(), 'data'), '{"code":4009,"message":"Connection is unauthorized"}')

	assert text_of(owner.subscribe('private-orders.1', ''), 'event') == 'pusher_internal:subscription_succeeded'
	server.publish('{"name":"OrderShipped","channel":"private-orders.1","data":"{}"}')
	owner.receive()
	thief.receives_nothing()

	_, body := server.request('GET', '/apps/app/channels', '')
	equal_json(json_of(body), '{"channels":{"private-orders.1":{}}}')
}

fn test_presence_channels_track_members_across_their_tabs() {
	server := start(unsafe { nil })
	taylor := '{"user_id":1,"user_info":{"name":"Taylor"}}'
	mut first, mut second_tab, mut jess := server.browser(), server.browser(), server.browser()

	first.subscribe('presence-team.1', taylor)
	mut here := second_tab.subscribe('presence-team.1', taylor)
	equal_json(field(here, 'data'), '{"presence":{"count":1,"ids":[1],"hash":{"1":{"name":"Taylor"}}}}')
	first.receives_nothing()

	here = jess.subscribe('presence-team.1', '{"user_id":"2","user_info":{"name":"Jess"}}')
	equal_json(field(field(field(here, 'data'), 'presence'), 'ids'), '[1,"2"]')
	mut tabs := [first, second_tab]
	for mut b in tabs {
		equal_json(b.receive(), '{"event":"pusher_internal:member_added","channel":"presence-team.1","data":{"user_id":"2","user_info":{"name":"Jess"}}}')
	}

	_, users := server.request('GET', '/apps/app/channels/presence-team.1/users', '')
	equal_json(json_of(users), '{"users":[{"id":1},{"id":"2"}]}')
	_, details := server.request('GET', '/apps/app/channels/presence-team.1', '')
	equal_json(json_of(details), '{"occupied":true}')
	status, _ := server.request('GET', '/apps/app/channels/nobody/users', '')
	assert status == 404

	// Taylor's first tab leaving doesn't remove her while her second tab
	// stays.
	first.write_frame(true, op_close, []u8{})
	first.closes()
	jess.receives_nothing()
	second_tab.conn.close() or {}
	equal_json(jess.receive(), '{"event":"pusher_internal:member_removed","channel":"presence-team.1","data":{"user_id":1}}')
}

fn test_whispers_reach_other_members_with_the_senders_user_id() {
	server := start(unsafe { nil })
	mut taylor, mut jess, mut outsider := server.browser(), server.browser(), server.browser()
	taylor.subscribe('presence-chat', '{"user_id":1}')
	jess.subscribe('presence-chat', '{"user_id":2}')
	taylor.receive()

	taylor.send('{"event":"client-typing","channel":"presence-chat","data":{"name":"Taylor"},"user_id":2}')
	equal_json(jess.receive(), '{"event":"client-typing","channel":"presence-chat","data":{"name":"Taylor"},"user_id":1}')
	taylor.receives_nothing()
	// Echo sends a whisper's data as a JSON string.
	taylor.send('{"event":"client-typing","channel":"presence-chat","data":"{\\"typing\\":false}"}')
	equal_json(jess.receive(), '{"event":"client-typing","channel":"presence-chat","data":{"typing":false},"user_id":1}')

	outsider.send('{"event":"client-typing","channel":"presence-chat","data":{}}')
	equal_json(field(outsider.receive(), 'data'), '{"code":4009,"message":"The client is not a member of the specified channel."}')
	jess.receives_nothing()
}

fn test_client_events_follow_the_applications_setting() {
	none_ := start(fn (mut app config.ReverbApp) {
		app.client_events = .from_none
	})
	mut b := none_.browser()
	b.subscribe('orders', '')
	b.send('{"event":"client-typing","channel":"orders","data":{}}')
	equal_json(field(b.receive(), 'data'), '{"code":4301,"message":"The app does not have client messaging enabled."}')

	all := start(fn (mut app config.ReverbApp) {
		app.client_events = .from_all
	})
	mut listener, mut outsider := all.browser(), all.browser()
	listener.subscribe('orders', '')
	outsider.send('{"event":"client-typing","channel":"orders","data":{"x":1}}')
	equal_json(listener.receive(), '{"event":"client-typing","channel":"orders","data":{"x":1}}')
}

fn test_cache_channels_replay_their_latest_event() {
	server := start(unsafe { nil })
	mut early := server.browser()
	early.subscribe('cache-prices', '')
	equal_json(early.receive(), '{"event":"pusher:cache_miss","channel":"cache-prices"}')

	server.publish('{"name":"PriceChanged","channel":"cache-prices","data":"{\\"price\\":10}"}')
	early.receive()
	server.publish('{"name":"pusher_internal:ignored","channel":"cache-prices","data":"{}"}')
	early.receive()

	mut late := server.browser()
	late.subscribe('cache-prices', '')
	equal_json(late.receive(), '{"event":"PriceChanged","channel":"cache-prices","data":{"price":10}}')
	_, details := server.request('GET', '/apps/app/channels/cache-prices?info=cache,subscription_count',
		'')
	equal_json(json_of(details), '{"occupied":true,"subscription_count":2,"cache":{"event":"PriceChanged","data":"{\\"price\\":10}","channel":"cache-prices"}}')
}

fn test_refuses_unknown_keys_origins_and_connections_over_the_limit() {
	server := start(fn (mut app config.ReverbApp) {
		app.max_connections = 1
		app.allowed_origins = ['*.laravel.test']
	})

	mut unknown := server.connect('wrong')
	equal_json(field(unknown.receive(), 'data'), '{"code":4001,"message":"Application does not exist"}')
	unknown.closes()

	mut stranger, _ := server.dial('/app/key', 'Origin: https://evil.test\r\n')
	equal_json(field(stranger.receive(), 'data'), '{"code":4009,"message":"Origin not allowed"}')

	mut first, _ := server.dial('/app/key', 'Origin: https://chat.laravel.test:5173\r\n')
	assert text_of(first.receive(), 'event') == 'pusher:connection_established'
	mut second, _ := server.dial('/app/key', 'Origin: https://chat.laravel.test\r\n')
	equal_json(field(second.receive(), 'data'), '{"code":4004,"message":"Application is over connection quota"}')

	// A closed connection makes room for another.
	first.conn.close() or {}
	for attempt := 0; true; attempt++ {
		mut third, _ := server.dial('/app/key', 'Origin: https://chat.laravel.test\r\n')
		if text_of(third.receive(), 'event') == 'pusher:connection_established' {
			break
		}
		assert attempt < 20, 'the closed connection never made room for another'
		time.sleep(10 * time.millisecond)
	}
}

fn test_the_api_rejects_bad_signatures_and_invalid_events() {
	server := start(unsafe { nil })

	mut status, mut body := server.raw('POST', '/apps/app/events?auth_key=key&auth_timestamp=1&auth_signature=nope',
		'{}')
	assert status == 401 && body == 'Authentication signature invalid.', '${status} ${body}'
	stale := signed_query('GET', '/apps/app/connections', []u8{}, time.now().unix() - 601)
	status, _ = server.raw('GET', '/apps/app/connections?' + stale, '')
	assert status == 401
	// The signature covers the body.
	query := signed_query('POST', '/apps/app/events', '{"name":"A"}'.bytes(), time.now().unix())
	status, _ = server.raw('POST', '/apps/app/events?' + query, '{"name":"B"}')
	assert status == 401

	status, body = server.publish('{"name":"OrderShipped","data":5}')
	assert status == 422, body
	equal_json(json_of(body), '{
		"data": ["The data field must be a string."],
		"channels": ["The channels field is required when channel is not present."],
		"channel": ["The channel field is required when channels is not present."]
	}')
	_, body = server.publish('{"name":"","data":"{}","channels":["a",5],"socket_id":1}')
	equal_json(json_of(body), '{
		"name": ["The name field is required."],
		"channels.1": ["The channels.1 field must be a string."],
		"socket_id": ["The socket id field must be a string."]
	}')
	status, _ = server.publish('[1]')
	assert status == 400

	status, _ = server.request('GET', '/apps/other/connections', '')
	assert status == 404
	status, _ = server.publish('{"name":"Big","channel":"a","data":"${'x'.repeat(10_000)}"}')
	assert status == 413
}

fn test_batch_events_publish_each_event_to_its_channel() {
	server := start(unsafe { nil })
	mut orders, mut prices := server.browser(), server.browser()
	orders.subscribe('orders', '')
	prices.subscribe('prices', '')

	_, mut body := server.request('POST', '/apps/app/batch_events', '{"batch":[{"name":"OrderShipped","channel":"orders","data":"{}","info":"subscription_count"},{"name":"PriceChanged","channel":"prices","data":"{\\"price\\":1}"}]}')
	equal_json(json_of(body), '{"batch":[{"subscription_count":1},{}]}')
	assert text_of(orders.receive(), 'event') == 'OrderShipped'
	equal_json(prices.receive(), '{"event":"PriceChanged","channel":"prices","data":{"price":1}}')

	_, body = server.request('POST', '/apps/app/batch_events', '{"batch":[{"name":"OrderShipped","channel":"orders","data":"{}"}]}')
	equal_json(json_of(body), '{"batch":{}}')
	orders.receive()

	status, errs := server.request('POST', '/apps/app/batch_events', '{"batch":[{"name":"A","data":"{}"},"nope"]}')
	assert status == 422
	equal_json(json_of(errs), '{
		"batch.0.channel": ["The batch.0.channel field is required when channels is not present."],
		"batch.1.name": ["The batch.1.name field is required."],
		"batch.1.data": ["The batch.1.data field is required."],
		"batch.1.channel": ["The batch.1.channel field is required when channels is not present."]
	}')
}

fn test_terminating_a_user_closes_their_connections() {
	server := start(unsafe { nil })
	mut taylor, mut jess := server.browser(), server.browser()
	taylor.subscribe('presence-team', '{"user_id":1}')
	jess.subscribe('presence-team', '{"user_id":"2"}')
	taylor.receive()

	status, _ := server.request('POST', '/apps/app/users/1/terminate_connections', '{}')
	assert status == 200
	taylor.closes()
	equal_json(jess.receive(), '{"event":"pusher_internal:member_removed","channel":"presence-team","data":{"user_id":1}}')
}

fn test_serves_under_a_path_and_answers_health_checks() {
	app := config.new_reverb_app('app', 'key', secret)
	server := serve_settings(config.Reverb{
		path:             '/reverb/'
		max_request_size: 10_000
		apps:             [app]
	}, ActivityLog{})
	mut listener := server.browser()
	listener.subscribe('orders', '')

	mut status, _ := server.publish('{"name":"OrderShipped","channel":"orders","data":"{}"}')
	assert status == 200
	listener.receive()
	up, body := server.raw('GET', '/reverb/up', '')
	assert up == 200
	equal_json(json_of(body), '{"health":"OK"}')
	status, _ = server.raw('GET', '/up', '')
	assert status == 404
}

fn test_pings_silent_connections_and_closes_those_that_stay_silent() {
	server := start(fn (mut app config.ReverbApp) {
		app.ping_interval = 300 * time.millisecond
	})
	mut b := server.browser()

	// Messages keep the connection alive past the interval.
	for _ in 0 .. 3 {
		time.sleep(150 * time.millisecond)
		b.send('{"event":"pusher:ping"}')
		equal_json(b.receive(), '{"event":"pusher:pong"}')
	}
	equal_json(b.receive(), '{"event":"pusher:ping"}')
	b.send('{"event":"pusher:pong"}')
	equal_json(b.receive(), '{"event":"pusher:ping"}')

	equal_json(field(b.receive(), 'data'), '{"code":4201,"message":"Pong reply not received in time"}')
	b.closes()

	// A browser that sends WebSocket pings is pinged the same way.
	mut ctl := server.browser()
	ctl.write_frame(true, op_ping, 'hi'.bytes())
	opcode, payload := ctl.read_frame(time.second)!
	assert opcode == op_pong && payload.bytestr() == 'hi'
	next, _ := ctl.read_frame(time.second)!
	assert next == op_ping
}

fn test_rate_limits_answer_or_close_connections() {
	mut b := start(fn (mut app config.ReverbApp) {
		app.rate_limit = config.ReverbRateLimit{
			max_attempts: 2
			decay:        time.minute
		}
	}).browser()
	for _ in 0 .. 2 {
		b.send('{"event":"pusher:ping"}')
		b.receive()
	}
	b.send('{"event":"pusher:ping"}')
	equal_json(field(b.receive(), 'data'), '{"code":4301,"message":"Rate limit exceeded"}')

	b = start(fn (mut app config.ReverbApp) {
		app.rate_limit = config.ReverbRateLimit{
			max_attempts: 2
			decay:        time.minute
			terminate:    true
		}
	}).browser()
	for _ in 0 .. 3 {
		b.send('{"event":"pusher:ping"}')
	}
	b.receive()
	b.receive()
	equal_json(field(b.receive(), 'data'), '{"code":4301,"message":"Rate limit exceeded"}')
	b.closes()
}

fn test_reads_fragmented_messages_and_closes_on_protocol_errors() {
	server := start(fn (mut app config.ReverbApp) {
		app.max_message_size = 100
	})
	mut b := server.browser()

	// A ping can arrive between a message's frames.
	b.write_frame(false, op_text, '{"event":'.bytes())
	b.write_frame(true, op_ping, []u8{})
	b.write_frame(true, op_continuation, '"pusher:ping"}'.bytes())
	opcode, _ := b.read_frame(time.second)!
	assert opcode == op_pong
	equal_json(b.receive(), '{"event":"pusher:pong"}')
	b.send('"not an object"')
	equal_json(field(b.receive(), 'data'), '{"code":4200,"message":"Invalid message format"}')

	b.write_frame(true, op_text, ' '.repeat(101).bytes())
	assert b.closes() == close_too_big

	b = server.browser()
	b.write_frame(true, op_text, [u8(0xff), 0xfe])
	assert b.closes() == close_invalid_data

	// Browsers must mask what they send.
	b = server.browser()
	b.conn.write([u8(0x81), 0x02, `{`, `}`]) or {}
	assert b.closes() == close_protocol_error
}

fn test_refuses_requests_that_arent_websocket_upgrades() {
	server := start(unsafe { nil })
	status, _ := server.raw('GET', '/app/key', '')
	assert status == 426
}

fn test_stopping_sends_every_connection_a_close_frame() {
	app := config.new_reverb_app('app', 'key', secret)
	mut server := serve_settings(config.Reverb{
		apps: [app]
	}, ActivityLog{})
	mut browsers := [server.browser(), server.browser()]
	browsers[0].subscribe('orders', '')

	server.cancel()
	for mut b in browsers {
		b.closes()
	}
	select {
		failure := <-server.served {
			assert failure == '', 'serve failed: ${failure}'
		}
		time.second {
			assert false, "serve didn't return once its connections closed"
		}
	}
}

fn test_a_slow_connection_is_dropped_when_its_outbox_fills() {
	app := config.new_reverb_app('app', 'key', secret)
	server := serve_settings(config.Reverb{
		max_request_size: 1 << 20
		apps:             [app]
	}, ActivityLog{})
	mut slow, mut fast := server.browser(), server.browser()
	slow.conn.sock.set_option_int(.receive_buf_size, 4096) or {}
	slow.subscribe('orders', '')
	fast.subscribe('orders', '')

	// The slow browser reads nothing while the fast one keeps up.
	reader := spawn drain_browser(mut fast)
	item := '{"name":"Tick","channel":"orders","data":"${'x'.repeat(9000)}"}'
	batch := '{"batch":[' + []string{len: 100, init: item}.join(',') + ']}'
	for _ in 0 .. 40 {
		server.request('POST', '/apps/app/batch_events', batch)
	}

	for attempt := 0; true; attempt++ {
		_, body := server.request('GET', '/apps/app/channels/orders?info=subscription_count',
			'')
		if canonical(field(json_of(body), 'subscription_count')) == '1' {
			break
		}
		assert attempt < 100, 'the slow connection is still subscribed: ${body}'
		time.sleep(20 * time.millisecond)
	}
	fast.conn.close() or {}
	reader.wait()
}

fn drain_browser(mut b Browser) {
	for {
		b.read_frame(2 * time.second) or { return }
	}
}

// SmallSendBuffers accepts connections whose send buffers hold only a few
// kilobytes, so writes to a connection that isn't reading soon stop
// short.
struct SmallSendBuffers {
mut:
	inner &TcpListener = unsafe { nil }
}

fn (mut l SmallSendBuffers) accept(timeout time.Duration) !Stream {
	l.inner.listener.set_accept_timeout(timeout)
	mut conn := l.inner.listener.accept()!
	conn.sock.set_option_int(.send_buf_size, 4096) or {}
	return new_tcp_stream(mut conn)
}

fn (mut l SmallSendBuffers) close() {
	l.inner.close()
}

fn (mut l SmallSendBuffers) addr() string {
	return l.inner.addr()
}

fn test_a_lagging_connection_receives_every_message_in_order() {
	app := config.new_reverb_app('app', 'key', secret)
	mut listener := SmallSendBuffers{
		inner: listen_tcp('127.0.0.1:0')!
	}
	server := serve_on(mut listener, config.Reverb{
		max_request_size: 1 << 20
		apps:             [app]
	}, ActivityLog{})
	mut lagging := server.browser()
	lagging.subscribe('orders', '')

	// The browser reads nothing until every event is published, so the
	// server's writes to it stop short, though its outbox doesn't fill.
	events := 600
	for first := 0; first < events; first += 100 {
		mut items := []string{}
		for i in 0 .. 100 {
			items << '{"name":"Tick","channel":"orders","data":"${first + i}:${'x'.repeat(4000)}"}'
		}
		server.request('POST', '/apps/app/batch_events', '{"batch":[' + items.join(',') + ']}')
	}

	for want in 0 .. events {
		data := text_of(lagging.receive(), 'data')
		assert data.all_before(':') == want.str(), 'received event ${data.all_before(':')}, want ${want}'
	}
}

fn churn(mut b Browser, user int, members int, rounds int, mut ready sync.WaitGroup, mut failures Failures) {
	data := '{"user_id":${user}}'
	subscribe := '{"event":"pusher:subscribe","data":{"channel":"presence-churn","auth":"${b.auth('presence-churn',
		data)}","channel_data":${quote(data)}}}'
	// Empty and refill the channel while the other members do the same.
	for _ in 0 .. rounds {
		b.send(subscribe)
		b.send('{"event":"pusher:unsubscribe","data":{"channel":"presence-churn"}}')
	}
	b.send(subscribe)

	// The member list this subscription received, then each join and leave
	// after it, must add up without a member arriving twice or leaving
	// without having arrived.
	mut present := map[string]bool{}
	mut subscriptions := 0
	for subscriptions <= rounds {
		message := b.receive()
		if text_of(message, 'event') != 'pusher_internal:subscription_succeeded' {
			continue
		}
		subscriptions++
		if subscriptions == rounds + 1 {
			mut ids := field(field(field(message, 'data'), 'presence'), 'ids').try_iter() or {
				panic(err)
			}
			for {
				id := ids.next() or { break }
				present[canonical(id)] = true
			}
		}
	}
	ready.done()
	ready.wait()
	for {
		opcode, payload := b.read_frame(500 * time.millisecond) or { break }
		if opcode != op_text {
			continue
		}
		message := decode_message(payload.bytestr())
		id := canonical(field(field(message, 'data'), 'user_id'))
		match text_of(message, 'event') {
			'pusher_internal:member_added' {
				if present[id] {
					failures.add('user ${user} was told ${id} joined twice')
				}
				present[id] = true
			}
			'pusher_internal:member_removed' {
				if !present[id] {
					failures.add('user ${user} was told ${id} left without having joined')
				}
				present.delete(id)
			}
			else {
				failures.add('user ${user} got ${canonical(message)}')
			}
		}
	}
	if present.len != members {
		failures.add("user ${user}'s member list is ${present.keys()}, want all ${members} members")
	}
}

@[heap]
struct Failures {
mut:
	mu   &sync.Mutex = sync.new_mutex()
	list []string
}

fn (mut f Failures) add(message string) {
	f.mu.lock()
	f.list << message
	f.mu.unlock()
}

fn test_members_churning_on_a_channel_keep_one_consistent_member_list() {
	members, rounds := 8, 200
	server := start(unsafe { nil })
	mut browsers := []&Browser{}
	for _ in 0 .. members {
		browsers << server.browser()
	}
	mut ready := sync.new_waitgroup()
	ready.add(members)
	mut failures := &Failures{}
	mut threads := []thread{}
	for user, b in browsers {
		mut browser := unsafe { b }
		threads << spawn churn(mut browser, user, members, rounds, mut ready, mut failures)
	}
	threads.wait()
	assert failures.list == []

	_, users := server.request('GET', '/apps/app/channels/presence-churn/users', '')
	mut count := 0
	mut it := field(json_of(users), 'users').try_iter()!
	for {
		it.next() or { break }
		count++
	}
	assert count == members
	// Every member is subscribed to the channel the application publishes
	// to, not to one the server forgot as it emptied.
	server.publish('{"name":"Ping","channel":"presence-churn","data":"{}"}')
	for mut b in browsers {
		assert text_of(b.receive(), 'event') == 'Ping'
	}
}

fn test_a_late_leave_from_an_emptied_channel_keeps_its_replacement() {
	mut a := new_app(config.new_reverb_app('app', 'key', secret), ActivityLog{}, &Counter{})
	mut first_out := &Outbox{}
	mut first := a.open(mut first_out)!
	first.subscribe(&Incoming{
		kind:    .subscribe
		channel: 'orders'
	})
	emptied := first.channels['orders'] or { panic('not subscribed') }.channel
	first.unsubscribe('orders')

	mut out := &Outbox{}
	mut second := a.open(mut out)!
	second.subscribe(&Incoming{
		kind:    .subscribe
		channel: 'orders'
	})
	// The first connection's leave finishes only now, after the channel
	// came back.
	a.leave(first.id, emptied)

	a.publish('OrderShipped', '"OrderShipped"', '"{}"', ['orders'], '')
	taken := out.take() or { panic('nothing queued') }
	assert taken.frames.len == 3
	assert taken.frames[2].bytestr().contains('OrderShipped')
}

fn test_debug_log_describes_activity() {
	log, activities := new_log()
	app := config.new_reverb_app('app', 'key', secret)
	server := serve_settings(config.Reverb{
		max_request_size: 10_000
		apps:             [app]
	}, log)
	mut b := server.browser()
	b.subscribe('orders', '')
	b.send('{"event":"pusher:subscribe","data":{"channel":"private-orders"}}')
	b.receive()
	server.publish('{"name":"OrderShipped","channel":"orders","data":"{}"}')
	b.receive()

	mut lines := []string{}
	for _ in 0 .. 4 {
		select {
			activity := <-activities {
				lines << activity.str()
			}
			time.second {
				assert false, 'got only ${lines}'
			}
		}
	}
	assert lines == [
		'Connection `${b.id}` opened.',
		'Connection `${b.id}` subscribed to `orders`.',
		'Connection `${b.id}` received error 4009: Connection is unauthorized',
		'Event `OrderShipped` published on `orders` to 1 connection.',
	]
}

fn test_origins_match_hosts_in_any_case() {
	allowed := ['Laravel.test', '*.Example.com']
	for origin, want in {
		'https://laravel.test':        true
		'http://APP.example.com:5173': true
		'https://example.com':         false
		'https://evil.test':           false
		'':                            false
	} {
		assert allows(allowed, origin) == want, origin
	}
}

fn test_the_rate_limit_window_starts_with_its_first_message() {
	mut b := start(fn (mut app config.ReverbApp) {
		app.rate_limit = config.ReverbRateLimit{
			max_attempts: 2
			decay:        600 * time.millisecond
		}
	}).browser()

	// The connection stays quiet for most of a window before its first
	// message, and its third comes after a window from the connection's
	// opening would have ended.
	time.sleep(400 * time.millisecond)
	b.send('{"event":"pusher:ping"}')
	b.receive()
	b.send('{"event":"pusher:ping"}')
	b.receive()
	time.sleep(300 * time.millisecond)
	b.send('{"event":"pusher:ping"}')
	equal_json(field(b.receive(), 'data'), '{"code":4301,"message":"Rate limit exceeded"}')
}

fn test_messages_parse_as_the_pusher_protocol_reads_them() {
	m := parse('{"event":"pusher:subscribe","data":{"channel":"presence-a","auth":"k:s","channel_data":"{\\"user_id\\":7,\\"user_info\\":null}"}}')
	assert !m.invalid
	assert m.kind == .subscribe && m.channel == 'presence-a' && m.auth == 'k:s'
	assert m.member.id == '7' && m.member.key == '7' && m.member.info == ''
	assert parse('{"event":5}').invalid
	ignored := parse('{"event":"OrderShipped","channel":"x","data":{}}')
	assert ignored.kind == .ignored
	assert user_key('"1"') == user_key('1')
}

fn testdata(name string) string {
	return os.join_path(os.dir(@FILE), 'testdata', name)
}

fn test_serves_secure_websockets_with_the_configured_certificate() {
	tls := tls_config(testdata('localhost.pem'), testdata('localhost-key.pem'), '.')!
	app := config.new_reverb_app('app', 'key', secret)
	mut listener := listen_tls('127.0.0.1:0', tls)!
	server := serve_on(mut listener, config.Reverb{
		max_request_size: 10_000
		apps:             [app]
	}, ActivityLog{})
	port := server.addr.all_after_last(':').int()

	mut conn := mbedtls.new_ssl_conn(
		verify:         testdata('ca.pem')
		validate:       true
		alpn_protocols: ['http/1.1']
	)!
	conn.dial('localhost', port)!
	assert conn.negotiated_alpn() in ['http/1.1', '']
	key := base64.encode([]u8{len: 16, init: u8(index)})
	conn.write_string('GET /app/key HTTP/1.1\r\nHost: localhost\r\nConnection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: ${key}\r\n\r\n')!
	mut got := []u8{}
	mut buf := []u8{len: 4096}
	for !got.bytestr().contains('pusher:connection_established') {
		n := conn.read(mut buf)!
		got << buf[..n]
	}
	assert got.bytestr().starts_with('HTTP/1.1 101 Switching Protocols')

	// The port speaks only TLS.
	mut plain := net.dial_tcp(server.addr)!
	plain.write_string('GET /up HTTP/1.1\r\nHost: localhost\r\n\r\n')!
	plain.set_read_deadline(time.now().add(2 * time.second))
	mut answer := []u8{}
	for {
		n := plain.read(mut buf) or { break }
		if n <= 0 {
			break
		}
		answer << buf[..n]
	}
	plain.close() or {}
	assert !answer.bytestr().contains('health')
}

fn test_reads_the_key_from_its_own_file_or_the_certificates() {
	dir := os.join_path(os.temp_dir(), 'reverb_tls_${os.getpid()}')
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	certificate := os.read_file(testdata('localhost.pem'))!
	key := os.read_file(testdata('localhost-key.pem'))!
	os.write_file(os.join_path(dir, 'localhost.pem'), certificate)!
	os.write_file(os.join_path(dir, 'localhost-key.pem'), key)!
	os.write_file(os.join_path(dir, 'combined.pem'), certificate + key)!
	os.write_file(os.join_path(dir, 'ca.pem'), os.read_file(testdata('ca.pem'))!)!

	tls_config('localhost.pem', 'localhost-key.pem', dir)!
	tls_config(os.join_path(dir, 'combined.pem'), '', '/elsewhere')!
	for c in [
		['localhost.pem', '', "holds no private key; set `REVERB_SERVER_TLS_KEY` to the key's file"],
		['missing.pem', '', 'failed to read the TLS certificate'],
		['localhost-key.pem', 'localhost-key.pem', 'holds no TLS certificate'],
		['ca.pem', 'localhost-key.pem', "don't belong together"],
	] {
		tls_config(c[0], c[1], dir) or {
			assert err.msg().contains(c[2]), err.msg()
			continue
		}
		assert false, 'tls_config(${c[0]}, ${c[1]}) succeeded'
	}
}
