// HTTP/2 over TLS, chosen by ALPN as Go's transport does, against V's own
// HTTP/2 server (net.http with enable_http2).
module httpclient

import compress.gzip
import context
import io
import net
import net.http
import net.mbedtls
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

	// The connection went back to the pool, and the next request uses it.
	key := 'https://localhost:${base.all_after_last(':')}'
	assert (pool.idle[key] or { [] }).len == 1
	mut again := pool.round_trip(h2_request('HEAD', base + '/echo', Header(map[string][]string{}),
		none))!
	assert again.proto == 'HTTP/2.0' && again.status == 200
	assert read_all_body(mut again.body)! == ''
	assert (pool.idle[key] or { [] }).len == 1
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

// FakeH2 is a TLS server choosing h2 whose answer to each connection is
// scripted: script gets the connection's number and the stream id of the
// request it read, and returns the frames to send.
@[heap]
struct FakeH2 {
mut:
	listener &mbedtls.SSLListener = unsafe { nil }
	port     int
	conns    int
	script   fn (n int, id u32) []http.H2Frame = unsafe { nil }
	// hang_up closes each connection after the script's frames.
	hang_up bool = true
}

fn start_fake_h2(script fn (n int, id u32) []http.H2Frame) !&FakeH2 {
	mut l := net.listen_tcp(.ip, '127.0.0.1:0')!
	port := l.addr()!.port()!
	l.close()!
	mut f := &FakeH2{
		port:   port
		script: script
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
		f.conns++
		n := f.conns
		// Read the preface and frames up to the request's END_STREAM.
		mut buf := []u8{}
		mut chunk := []u8{len: 4096}
		mut id := u32(0)
		mut done := false
		for !done {
			got := conn.read(mut chunk) or { break }
			buf << chunk[..got]
			mut at := if buf.len >= 24 { 24 } else { buf.len }
			for at < buf.len {
				frame, used := http.h2_read_frame(buf[at..]) or { break }
				at += used
				if frame is http.H2HeadersFrame {
					id = frame.stream_id
					done = frame.end_stream
				} else if frame is http.H2DataFrame {
					done = frame.end_stream
				}
			}
		}
		mut out := []u8{}
		for frame in f.script(n, id) {
			out << frame.encode()
		}
		conn.write(out) or {}
		if f.hang_up {
			time.sleep(50 * time.millisecond)
			conn.shutdown() or {}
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

fn fake_get(f &FakeH2) !string {
	mut pool := h2_pool()
	mut res := pool.round_trip(h2_request('GET', 'https://localhost:${f.port}/', Header(map[string][]string{}),
		none))!
	return read_all_body(mut res.body)!
}

fn test_http2_failures_read_as_go_s() {
	cases := {
		'reset':        fn (n int, id u32) []http.H2Frame {
			return [h2_settings(), http.H2Frame(http.H2RstStreamFrame{
				stream_id:  id
				error_code: 0x2
			})]
		}
		'no status':    fn (n int, id u32) []http.H2Frame {
			return [h2_settings(), h2_head(id, true, [
				http.H2HeaderField{'x-a', 'b'},
			])]
		}
		'bad status':   fn (n int, id u32) []http.H2Frame {
			return [h2_settings(), h2_head(id, true, [
				http.H2HeaderField{':status', 'ok'},
			])]
		}
		'upper name':   fn (n int, id u32) []http.H2Frame {
			return [h2_settings(), h2_head(id, true, [
				http.H2HeaderField{':status', '200'},
				http.H2HeaderField{'X-A', 'b'},
			])]
		}
		'not settings': fn (n int, id u32) []http.H2Frame {
			return [http.H2Frame(http.H2PingFrame{
				data: []u8{len: 8}
			})]
		}
		'short body':   fn (n int, id u32) []http.H2Frame {
			return [h2_settings(), h2_head(id, false, [
				http.H2HeaderField{':status', '200'},
				http.H2HeaderField{'content-length', '10'},
			]), http.H2Frame(http.H2DataFrame{
				stream_id: id
				data:      'abc'.bytes()
			})]
		}
		'goaway first': fn (n int, id u32) []http.H2Frame {
			return [h2_settings(), http.H2Frame(http.H2GoawayFrame{
				last_stream_id: 0
				error_code:     0x2
				debug_data:     'bye'.bytes()
			})]
		}
		'goaway taken': fn (n int, id u32) []http.H2Frame {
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

fn test_a_refused_or_unprocessed_http2_stream_is_sent_again() {
	for code in [u32(0x7), 0x1] {
		mut f := start_fake_h2(fn [code] (n int, id u32) []http.H2Frame {
			if n == 1 {
				return [h2_settings(), http.H2Frame(http.H2RstStreamFrame{
					stream_id:  id
					error_code: code
				})]
			}
			return [h2_settings(), h2_head(id, false, [
				http.H2HeaderField{':status', '200'},
			]), http.H2Frame(http.H2DataFrame{
				stream_id:  id
				data:       'second'.bytes()
				end_stream: true
			})]
		})!
		assert fake_get(f)! == 'second'
		assert f.conns == 2
		f.close()
	}
	// A graceful GOAWAY that leaves the stream unprocessed, too.
	mut f := start_fake_h2(fn (n int, id u32) []http.H2Frame {
		if n == 1 {
			return [h2_settings(), http.H2Frame(http.H2GoawayFrame{
				last_stream_id: 0
			})]
		}
		return [h2_settings(), h2_head(id, true, [
			http.H2HeaderField{':status', '204'},
		])]
	})!
	assert fake_get(f)! == ''
	assert f.conns == 2
	f.close()
}
