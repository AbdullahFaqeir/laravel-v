// HTTP/2 over TLS, chosen by ALPN as Go's transport does, against V's own
// HTTP/2 server (net.http with enable_http2).
module httpclient

import compress.gzip
import context
import io
import net
import net.http
import net.mbedtls
import sync
import time

const h2_test_ca = $embed_file('testdata/ca_cert.pem').to_string()
const h2_test_cert = $embed_file('testdata/localhost_cert.pem').to_string()
const h2_test_key = $embed_file('testdata/localhost_key.pem').to_string()

struct H2Handler {}

fn (mut h H2Handler) handle(req http.Request) http.Response {
	path := req.url.all_before('?')
	mut header := http.new_header()
	match path {
		'/gzip' {
			data := gzip.compress('hello, '.repeat(3000).bytes()) or { panic(err) }
			header.add_custom('Content-Encoding', 'gzip') or {}
			return http.new_response(header: header, body: data.bytestr())
		}
		'/big' {
			return http.new_response(body: 'x'.repeat(300_000))
		}
		'/missing' {
			return http.new_response(status: .not_found, body: 'no')
		}
		else {}
	}
	header.add_custom('X-Seen-Agent', req.header.get_custom('User-Agent') or { '' }) or {}
	header.add_custom('X-Seen-Encoding', req.header.get_custom('Accept-Encoding') or { '' }) or {}
	header.add_custom('X-Seen-Cookies', req.header.custom_values('Cookie').join('|')) or {}
	header.add_custom('X-Seen-Length', req.header.get_custom('Content-Length') or { '-' }) or {}
	header.add_custom('X-Seen-Connection', req.header.get_custom('Connection') or { '-' }) or {}
	header.add_custom('X-Seen-Version', req.version.str()) or {}
	return http.new_response(
		header: header
		body:   '${req.method} ${req.url} ${req.data.len}:${req.data.all_before('|')}'
	)
}

fn start_h2_server() !(&http.Server, string) {
	mut l := net.listen_tcp(.ip, '127.0.0.1:0')!
	port := l.addr()!.port()!
	l.close()!
	mut server := &http.Server{
		addr:                   '127.0.0.1:${port}'
		handler:                H2Handler{}
		cert:                   h2_test_cert
		cert_key:               h2_test_key
		in_memory_verification: true
		enable_http2:           true
		show_startup_message:   false
	}
	spawn server.listen_and_serve()
	server.wait_till_running()!
	return server, 'https://localhost:${port}'
}

fn h2_pool() &Pool {
	mut pool := new_pool()
	pool.use_proxies(ProxyConfig{})
	pool.use_root_cas(h2_test_ca)
	return pool
}

fn read_all_body(mut body Body) !string {
	mut out := []u8{}
	mut buf := []u8{len: 7000}
	for {
		n := body.read(mut buf) or {
			if err is io.Eof {
				break
			}
			return err
		}
		out << buf[..n]
	}
	body.close()
	return out.bytestr()
}

fn h2_request(method string, url string, header Header, body ?string) &Request {
	mut out := &Request{
		method: method
		url:    url
		header: header
		ctx:    context.background()
	}
	if text := body {
		out.body = &Outgoing{
			length: text.len
			write:  fn [text] (mut w io.Writer) ! {
				w.write(text.bytes())!
			}
		}
	}
	return out
}

fn test_https_speaks_http2_when_the_server_chooses_it() {
	mut server, base := start_h2_server()!
	defer {
		server.close()
	}
	mut pool := h2_pool()
	mut header := Header(map[string][]string{})
	header.add('Cookie', 'a=1; b=2')
	header.add('Connection', 'keep-alive')
	mut res := pool.round_trip(h2_request('GET', base + '/echo?q=1', header, none))!
	assert res.proto == 'HTTP/2.0'
	assert res.status == 200
	assert res.header.get('X-Seen-Version') == 'HTTP/2.0'
	// As Go's transport: its own User-Agent, gzip asked for, cookies split
	// at semicolons, no connection-specific headers and no content-length
	// for a GET.
	assert res.header.get('X-Seen-Agent') == 'Go-http-client/2.0'
	assert res.header.get('X-Seen-Encoding') == 'gzip'
	assert res.header.get('X-Seen-Cookies') in ['a=1|b=2', 'a=1; b=2']
	assert res.header.get('X-Seen-Connection') == '-'
	assert res.header.get('X-Seen-Length') == '-'
	assert read_all_body(mut res.body)! == 'GET /echo?q=1 0:'

	// The connection stays shared, and the next request uses it.
	key := 'https://localhost:${base.all_after_last(':')}'
	assert (pool.h2[key] or { [] }).len == 1
	assert (pool.idle[key] or { [] }).len == 0
	mut again := pool.round_trip(h2_request('HEAD', base + '/echo', Header(map[string][]string{}),
		none))!
	assert again.proto == 'HTTP/2.0' && again.status == 200
	assert read_all_body(mut again.body)! == ''
	assert (pool.h2[key] or { [] }).len == 1
}

fn test_an_http2_body_of_unknown_length_is_streamed() {
	mut server, base := start_h2_server()!
	defer {
		server.close()
	}
	mut pool := h2_pool()
	mut req := h2_request('PUT', base + '/echo', Header(map[string][]string{}), none)
	req.body = &Outgoing{
		length: -1
		write:  fn (mut w io.Writer) ! {
			for i in 0 .. 50 {
				w.write('chunk ${i:02};'.repeat(400).bytes())!
			}
		}
	}
	mut res := pool.round_trip(req)!
	text := read_all_body(mut res.body)!
	assert text.starts_with('PUT /echo 180000:chunk 00;'), text[..40]
	// A length that is too short fails as Go's does.
	mut short := h2_request('PUT', base + '/echo', Header(map[string][]string{}), none)
	short.body = &Outgoing{
		length: 3
		write:  fn (mut w io.Writer) ! {
			w.write('four'.bytes())!
		}
	}
	pool.round_trip(short) or {
		assert err.msg() == 'http2: request body larger than specified content length', err.msg()
		return
	}
	assert false, 'sent'
}

fn test_http2_bodies_both_ways_follow_flow_control() {
	mut server, base := start_h2_server()!
	defer {
		server.close()
	}
	mut pool := h2_pool()
	// Larger than the 64 KiB windows a server starts with.
	sent := 'y'.repeat(200_000) + '|tail'
	mut res := pool.round_trip(h2_request('POST', base + '/echo', Header(map[string][]string{}),
		sent))!
	assert res.header.get('X-Seen-Length') == '200005'
	assert read_all_body(mut res.body)! == 'POST /echo 200005:' + 'y'.repeat(200_000)

	mut big := pool.round_trip(h2_request('GET', base + '/big', Header(map[string][]string{}),
		none))!
	assert read_all_body(mut big.body)!.len == 300_000

	// An empty POST says its length, as Go's does.
	mut empty := pool.round_trip(h2_request('POST', base + '/echo', Header(map[string][]string{}),
		''))!
	assert empty.header.get('X-Seen-Length') == '0'
	read_all_body(mut empty.body)!
}

fn test_http2_gzip_and_statuses() {
	mut server, base := start_h2_server()!
	defer {
		server.close()
	}
	mut pool := h2_pool()
	mut zipped := pool.round_trip(h2_request('GET', base + '/gzip', Header(map[string][]string{}),
		none))!
	assert zipped.header.get('Content-Encoding') == '' && zipped.header.get('Content-Length') == ''
	assert read_all_body(mut zipped.body)! == 'hello, '.repeat(3000)

	mut missing := pool.round_trip(h2_request('GET', base + '/missing', Header(map[string][]string{}),
		none))!
	assert missing.status == 404
	assert read_all_body(mut missing.body)! == 'no'

	// A body closed before its end resets the stream, and the connection
	// serves the next request.
	mut partial := pool.round_trip(h2_request('GET', base + '/big', Header(map[string][]string{}),
		none))!
	mut buf := []u8{len: 10}
	partial.body.read(mut buf)!
	partial.body.close()
	mut after := pool.round_trip(h2_request('GET', base + '/echo', Header(map[string][]string{}),
		none))!
	assert after.proto == 'HTTP/2.0'
	assert read_all_body(mut after.body)! == 'GET /echo 0:'
}

fn test_the_client_speaks_http2() {
	mut server, base := start_h2_server()!
	defer {
		server.close()
	}
	client := new().transport(h2_pool())
	res := client.get(context.background(), base + '/echo')!
	assert res.status == 200
	assert res.header.get('X-Seen-Agent').starts_with('Laravel-V')
	assert res.text() == 'GET /echo 0:'
	posted := client.form(values({
		'a': '1'
	})).post(context.background(), base + '/echo')!
	assert posted.text().starts_with('POST /echo ')
	time.sleep(time.millisecond)
}

// FakeH2 is a TLS server choosing h2 whose answers are scripted: script
// gets the connection's number, the request's number on it and its
// stream id, and returns the frames to send. A connection is hung up
// after an answer when hang_up says so. With gather above one, the fake
// waits until that many requests are open on a connection before it
// answers them, last first, which only a client sending them at once
// gets past.
@[heap]
struct FakeH2 {
mut:
	mu       &sync.Mutex          = sync.new_mutex()
	listener &mbedtls.SSLListener = unsafe { nil }
	port     int
	conns    int
	script   fn (n int, m int, id u32) []http.H2Frame = unsafe { nil }
	hang_up  fn (n int, m int) bool                   = unsafe { nil }
	gather   int = 1
}

fn start_fake_h2(script fn (n int, m int, id u32) []http.H2Frame) !&FakeH2 {
	mut l := net.listen_tcp(.ip, '127.0.0.1:0')!
	port := l.addr()!.port()!
	l.close()!
	mut f := &FakeH2{
		port:    port
		script:  script
		hang_up: fn (n int, m int) bool {
			return true
		}
	}
	f.listener = mbedtls.new_ssl_listener('127.0.0.1:${port}', mbedtls.SSLConnectConfig{
		cert:                   h2_test_cert
		cert_key:               h2_test_key
		validate:               false
		in_memory_verification: true
		alpn_protocols:         ['h2']
	})!
	spawn f.serve()
	return f
}

fn (mut f FakeH2) serve() {
	for {
		mut conn := f.listener.accept() or { return }
		f.mu.lock()
		f.conns++
		n := f.conns
		f.mu.unlock()
		spawn f.serve_conn(mut conn, n)
	}
}

fn (mut f FakeH2) serve_conn(mut conn mbedtls.SSLConn, n int) {
	defer {
		conn.shutdown() or {}
	}
	mut buf := []u8{}
	mut chunk := []u8{len: 4096}
	mut at := 0
	mut preface := false
	mut m := 0
	mut ready := []u32{}
	for {
		got := conn.read(mut chunk) or { return }
		if got <= 0 {
			return
		}
		buf << chunk[..got]
		if !preface {
			if buf.len < 24 {
				continue
			}
			at = 24
			preface = true
		}
		for at < buf.len {
			frame, used := http.h2_read_frame(buf[at..]) or { break }
			at += used
			if frame is http.H2HeadersFrame {
				if frame.end_stream {
					ready << frame.stream_id
				}
			} else if frame is http.H2DataFrame {
				if frame.end_stream {
					ready << frame.stream_id
				}
			}
		}
		if m > 0 && ready.len < f.gather {
			continue
		}
		for ready.len > 0 {
			id := ready.pop()
			m++
			mut out := []u8{}
			for frame in f.script(n, m, id) {
				out << frame.encode()
			}
			conn.write(out) or { return }
			if f.hang_up(n, m) {
				time.sleep(50 * time.millisecond)
				return
			}
		}
	}
}

fn (mut f FakeH2) close() {
	f.listener.shutdown() or {}
}

fn h2_head(id u32, end_stream bool, fields []http.H2HeaderField) http.H2Frame {
	mut enc := http.H2HpackEncoder{}
	return http.H2HeadersFrame{
		stream_id:   id
		fragment:    enc.encode(fields)
		end_headers: true
		end_stream:  end_stream
	}
}

fn h2_settings() http.H2Frame {
	return http.H2SettingsFrame{}
}

// h2_ok answers a stream with a body.
fn h2_ok(id u32, body string) []http.H2Frame {
	return [h2_head(id, false, [
		http.H2HeaderField{':status', '200'},
	]), http.H2Frame(http.H2DataFrame{
		stream_id:  id
		data:       body.bytes()
		end_stream: true
	})]
}

fn fake_get(f &FakeH2) !string {
	mut pool := h2_pool()
	mut res := pool.round_trip(h2_request('GET', 'https://localhost:${f.port}/', Header(map[string][]string{}),
		none))!
	return read_all_body(mut res.body)!
}

fn test_http2_failures_read_as_go_s() {
	cases := {
		'reset':        fn (n int, m int, id u32) []http.H2Frame {
			return [h2_settings(), http.H2Frame(http.H2RstStreamFrame{
				stream_id:  id
				error_code: 0x2
			})]
		}
		'no status':    fn (n int, m int, id u32) []http.H2Frame {
			return [h2_settings(), h2_head(id, true, [
				http.H2HeaderField{'x-a', 'b'},
			])]
		}
		'bad status':   fn (n int, m int, id u32) []http.H2Frame {
			return [h2_settings(), h2_head(id, true, [
				http.H2HeaderField{':status', 'ok'},
			])]
		}
		'upper name':   fn (n int, m int, id u32) []http.H2Frame {
			return [h2_settings(), h2_head(id, true, [
				http.H2HeaderField{':status', '200'},
				http.H2HeaderField{'X-A', 'b'},
			])]
		}
		'not settings': fn (n int, m int, id u32) []http.H2Frame {
			return [http.H2Frame(http.H2PingFrame{
				data: []u8{len: 8}
			})]
		}
		'short body':   fn (n int, m int, id u32) []http.H2Frame {
			return [h2_settings(), h2_head(id, false, [
				http.H2HeaderField{':status', '200'},
				http.H2HeaderField{'content-length', '10'},
			]), http.H2Frame(http.H2DataFrame{
				stream_id: id
				data:      'abc'.bytes()
			})]
		}
		'goaway first': fn (n int, m int, id u32) []http.H2Frame {
			return [h2_settings(), http.H2Frame(http.H2GoawayFrame{
				last_stream_id: 0
				error_code:     0x2
				debug_data:     'bye'.bytes()
			})]
		}
		'goaway taken': fn (n int, m int, id u32) []http.H2Frame {
			return [h2_settings(), http.H2Frame(http.H2GoawayFrame{
				last_stream_id: id
				error_code:     0x0
				debug_data:     'bye'.bytes()
			})]
		}
	}
	wants := {
		'reset':        'stream error: stream ID 1; INTERNAL_ERROR; received from peer'
		'no status':    'stream error: stream ID 1; PROTOCOL_ERROR; malformed response from server: missing status pseudo header'
		'bad status':   'stream error: stream ID 1; PROTOCOL_ERROR; malformed response from server: malformed non-numeric status pseudo header'
		'upper name':   'stream error: stream ID 1; PROTOCOL_ERROR; invalid header field name "X-A"'
		'not settings': 'connection error: PROTOCOL_ERROR'
		'short body':   'unexpected EOF'
		'goaway first': 'http2: Transport received GOAWAY from server ErrCode:INTERNAL_ERROR'
		'goaway taken': 'http2: server sent GOAWAY and closed the connection; LastStreamID=1, ErrCode=NO_ERROR, debug="bye"'
	}
	for name, script in cases {
		mut f := start_fake_h2(script)!
		got := fake_get(f) or { err.msg() }
		f.close()
		assert got == wants[name], '${name}: ${got}'
	}
}

fn keep_open(n int, m int) bool {
	return false
}

fn test_a_refused_or_unprocessed_http2_stream_is_sent_again() {
	// A refused stream goes again on the same connection.
	mut refused := start_fake_h2(fn (n int, m int, id u32) []http.H2Frame {
		if m == 1 {
			return [h2_settings(), http.H2Frame(http.H2RstStreamFrame{
				stream_id:  id
				error_code: 0x7
			})]
		}
		return h2_ok(id, 'second')
	})!
	refused.hang_up = keep_open
	assert fake_get(refused)! == 'second'
	assert refused.conns == 1
	refused.close()
	// A protocol error makes the connection unfit for more, and so does
	// a GOAWAY that leaves the stream unprocessed.
	for first in [
		[h2_settings(), http.H2Frame(http.H2RstStreamFrame{
			stream_id:  1
			error_code: 0x1
		})],
		[h2_settings(), http.H2Frame(http.H2GoawayFrame{
			last_stream_id: 0
		})],
	] {
		mut f := start_fake_h2(fn [first] (n int, m int, id u32) []http.H2Frame {
			if n == 1 {
				return first
			}
			mut out := [h2_settings()]
			out << h2_ok(id, 'second')
			return out
		})!
		f.hang_up = keep_open
		assert fake_get(f)! == 'second'
		assert f.conns == 2
		f.close()
	}
}

fn test_concurrent_http2_requests_share_one_connection() {
	mut f := start_fake_h2(fn (n int, m int, id u32) []http.H2Frame {
		mut out := []http.H2Frame{}
		if m == 1 {
			out << h2_settings()
		}
		out << h2_ok(id, 'stream ${id}')
		return out
	})!
	f.hang_up = keep_open
	f.gather = 4
	defer {
		f.close()
	}
	mut pool := h2_pool()
	base := 'https://localhost:${f.port}'
	mut first := pool.round_trip(h2_request('GET', base + '/', Header(map[string][]string{}),
		none))!
	assert read_all_body(mut first.body)! == 'stream 1'
	// The fake answers only once four requests are open at once.
	mut threads := []thread string{}
	for i in 0 .. 4 {
		threads << spawn fn [mut pool, base, i] () string {
			mut res := pool.round_trip(h2_request('POST', base + '/${i}', Header(map[string][]string{}),
				'body')) or { return err.msg() }
			return read_all_body(mut res.body) or { err.msg() }
		}()
	}
	mut got := threads.wait()
	got.sort()
	assert got == ['stream 3', 'stream 5', 'stream 7', 'stream 9']
	assert f.conns == 1
	assert (pool.h2['https://localhost:${f.port}'] or { [] }).len == 1
}

fn test_an_http2_request_that_times_out_resets_its_stream() {
	mut f := start_fake_h2(fn (n int, m int, id u32) []http.H2Frame {
		if m == 1 {
			// Never answered.
			return [h2_settings()]
		}
		return h2_ok(id, 'after')
	})!
	f.hang_up = keep_open
	defer {
		f.close()
	}
	mut pool := h2_pool()
	client := new().transport(pool).timeout(300 * time.millisecond)
	base := 'https://localhost:${f.port}'
	client.get(context.background(), base + '/slow') or {
		assert err.msg().contains('timeout') || err.msg().contains('timed out'), err.msg()
		// The connection serves the next request.
		assert client.get(context.background(), base + '/next')!.text() == 'after'
		assert f.conns == 1
		return
	}
	assert false, 'answered'
}

// Lines records what a fake saw, across threads.
@[heap]
struct Lines {
mut:
	mu   &sync.Mutex = sync.new_mutex()
	list []string
}

fn (mut l Lines) add(line string) {
	l.mu.lock()
	l.list << line
	l.mu.unlock()
}

fn (mut l Lines) all() []string {
	l.mu.lock()
	defer {
		l.mu.unlock()
	}
	return l.list.clone()
}

// start_tls_proxy is an https:// proxy that answers CONNECT and relays
// the tunnel to its target, which it finds on 127.0.0.1 whatever its
// name, recording each CONNECT line.
fn start_tls_proxy(mut seen Lines) !int {
	mut l := net.listen_tcp(.ip, '127.0.0.1:0')!
	port := l.addr()!.port()!
	l.close()!
	mut listener := mbedtls.new_ssl_listener('127.0.0.1:${port}', mbedtls.SSLConnectConfig{
		cert:                   h2_test_cert
		cert_key:               h2_test_key
		validate:               false
		in_memory_verification: true
	})!
	spawn fn [mut listener, mut seen] () {
		for {
			mut conn := listener.accept() or { return }
			mut head := []u8{}
			mut one := []u8{len: 1}
			for head.len < 4 || head[head.len - 4..].bytestr() != '\r\n\r\n' {
				conn.read(mut one) or { return }
				head << one[0]
			}
			line := head.bytestr().all_before('\r\n')
			seen.add(line)
			target := line.all_after('CONNECT ').all_before(' ')
			mut upstream := net.dial_tcp('127.0.0.1:' + target.all_after_last(':')) or { return }
			conn.write('HTTP/1.1 200 Connection established\r\n\r\n'.bytes()) or { return }
			spawn fn [mut conn, mut upstream] () {
				conn.set_read_timeout(5 * time.millisecond)
				upstream.set_read_timeout(5 * time.millisecond)
				mut buf := []u8{len: 65536}
				for {
					if n := conn.read(mut buf) {
						if n <= 0 {
							break
						}
						upstream.write(buf[..n]) or { break }
					} else {
						if !is_timeout(err) {
							break
						}
					}
					if n := upstream.read(mut buf) {
						if n <= 0 {
							break
						}
						conn.write(buf[..n]) or { break }
					} else {
						if !is_timeout(err) && err.code() != net.err_timed_out_code {
							break
						}
					}
				}
				upstream.close() or {}
				conn.shutdown() or {}
			}()
		}
	}()
	return port
}

fn test_an_https_proxy_tunnels_tls_inside_tls() {
	mut server, base := start_h2_server()!
	defer {
		server.close()
	}
	mut seen := &Lines{}
	proxy_port := start_tls_proxy(mut seen)!
	mut pool := new_pool()
	pool.use_proxies(ProxyConfig{
		https_proxy: 'https://localhost:${proxy_port}'
	})
	pool.use_root_cas(h2_test_ca)
	// Loopback names go direct, so the target is named otherwise.
	port := base.all_after_last(':')
	mut res := pool.round_trip(h2_request('GET', 'https://tunnel.test:${port}/echo',
		Header(map[string][]string{}), none))!
	// The tunnel's TLS chose HTTP/2 with the target.
	assert res.proto == 'HTTP/2.0'
	assert read_all_body(mut res.body)! == 'GET /echo 0:'
	assert seen.all() == ['CONNECT tunnel.test:${port} HTTP/1.1']
}
