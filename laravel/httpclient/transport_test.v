// The transport's gzip and proxies, as Go's http.Transport handles them,
// against local servers and fake proxies.
module httpclient

import compress.gzip
import context
import encoding.base64
import net
import sync
import time
import laravel.httptest

fn bg() context.Context {
	return context.background()
}

fn test_a_gzip_body_is_read_decompressed_when_the_transport_asked_for_it() {
	mut server := httptest.new_server(fn (mut w httptest.ResponseWriter, r &httptest.Request) {
		w.set_header('X-Asked', r.header_value('Accept-Encoding'))
		if r.path == '/plain' {
			w.write_string('plain')
			return
		}
		data := gzip.compress('hello, '.repeat(2000).bytes()) or { panic(err) }
		w.set_header('Content-Encoding', 'GZIP')
		w.set_header('Content-Length', data.len.str())
		w.write(data)
	}) or { panic(err) }
	defer {
		server.close()
	}
	res := new().get(bg(), server.url + '/zipped')!
	assert res.header.get('X-Asked') == 'gzip'
	assert res.header.get('Content-Encoding') == '' && res.header.get('Content-Length') == ''
	assert res.text() == 'hello, '.repeat(2000)
	assert new().get(bg(), server.url + '/plain')!.text() == 'plain'

	// A request that asks for an encoding itself reads what came.
	raw := new().header('Accept-Encoding', 'gzip').get(bg(), server.url + '/zipped')!
	assert raw.header.get('Content-Encoding') == 'GZIP'
	assert gzip.decompress(raw.body)!.bytestr() == 'hello, '.repeat(2000)
	ranged := new().header('Range', 'bytes=0-1').get(bg(), server.url + '/plain')!
	assert ranged.header.get('X-Asked') == ''
}

fn test_a_broken_gzip_body_fails_as_go_s_does() {
	mut server := httptest.new_server(fn (mut w httptest.ResponseWriter, r &httptest.Request) {
		w.set_header('Content-Encoding', 'gzip')
		w.write_string(if r.path == '/short' { 'not gzip' } else { 'not gzip at all' })
	}) or { panic(err) }
	defer {
		server.close()
	}
	for path, want in {
		'/short': 'unexpected EOF'
		'/long':  'gzip: invalid header'
	} {
		new().get(bg(), server.url + path) or {
			assert err.msg().ends_with(want), err.msg()
			continue
		}
		assert false, 'the broken body read'
	}
}

// FakeProxy accepts connections and records what each one sent before
// answering with its answer.
@[heap]
struct FakeProxy {
mut:
	mu       &sync.Mutex = sync.new_mutex()
	listener &net.TcpListener = unsafe { nil }
	seen     []string
	answer   string
	socks    bool
	stopped  bool
	done     chan bool = chan bool{cap: 1}
}

fn start_proxy(answer string, socks bool) &FakeProxy {
	mut p := &FakeProxy{
		answer: answer
		socks:  socks
	}
	p.listener = net.listen_tcp(.ip, '127.0.0.1:0') or { panic(err) }
	spawn fn [mut p] () {
		p.listener.set_accept_timeout(20 * time.millisecond)
		for {
			p.mu.lock()
			stopped := p.stopped
			p.mu.unlock()
			if stopped {
				p.done <- true
				return
			}
			mut conn := p.listener.accept() or { continue }
			conn.set_read_timeout(5 * time.second)
			p.serve(mut conn)
		}
	}()
	return p
}

fn (p &FakeProxy) port() int {
	return p.listener.addr() or { panic(err) }.port() or { 0 }
}

fn (mut p FakeProxy) serve(mut conn net.TcpConn) {
	defer {
		conn.close() or {}
	}
	if p.socks {
		mut greeting := []u8{len: 3}
		conn.read(mut greeting) or { return }
		conn.write([u8(5), 0]) or { return }
		mut req := []u8{len: 512}
		n := conn.read(mut req) or { return }
		p.record('socks ${req[..n].hex()}')
		conn.write([u8(5), 0, 0, 1, 0, 0, 0, 0, 0, 0]) or { return }
	}
	mut got := []u8{}
	mut buf := []u8{len: 1}
	for got.len < 4 || got[got.len - 4..].bytestr() != '\r\n\r\n' {
		n := conn.read(mut buf) or { return }
		if n <= 0 {
			return
		}
		got << buf[0]
	}
	p.record(got.bytestr())
	conn.write_string(p.answer) or {}
}

fn (mut p FakeProxy) record(text string) {
	p.mu.lock()
	p.seen << text
	p.mu.unlock()
}

// stop ends the accepting thread before the socket closes, so it can't
// accept for a later listener given the same socket number.
fn (mut p FakeProxy) stop() {
	p.mu.lock()
	p.stopped = true
	p.mu.unlock()
	_ := <-p.done
	p.listener.close() or {}
}

fn through(cfg ProxyConfig) Client {
	mut pool := new_pool()
	pool.use_proxies(cfg)
	return new().transport(pool)
}

fn test_an_http_request_goes_through_the_http_proxy_whole() {
	mut proxy := start_proxy('HTTP/1.1 200 OK\r\nContent-Length: 7\r\nConnection: close\r\n\r\nproxied', false)
	defer {
		proxy.stop()
	}
	client := through(ProxyConfig{
		http_proxy: 'user:pa%20ss@127.0.0.1:${proxy.port()}'
	})
	res := client.get(bg(), 'http://example.test/path?q=1')!
	assert res.text() == 'proxied'
	seen := proxy.seen[0]
	assert seen.starts_with('GET http://example.test/path?q=1 HTTP/1.1\r\nHost: example.test\r\n'), seen
	assert seen.contains('Proxy-Authorization: Basic ${base64.encode_str('user:pa ss')}\r\n'), seen
}

fn test_an_https_request_is_tunnelled_with_connect() {
	mut proxy := start_proxy('HTTP/1.1 403 Forbidden\r\n\r\n', false)
	defer {
		proxy.stop()
	}
	client := through(ProxyConfig{
		https_proxy: 'http://127.0.0.1:${proxy.port()}'
	})
	client.get(bg(), 'https://example.test/secret') or {
		assert err.msg().contains('Forbidden'), err.msg()
		assert proxy.seen[0] == 'CONNECT example.test:443 HTTP/1.1\r\nHost: example.test:443\r\nUser-Agent: Go-http-client/1.1\r\n\r\n'
		return
	}
	assert false, 'the request went through'
}

fn test_a_socks5_proxy_connects_by_name() {
	mut proxy := start_proxy('HTTP/1.1 200 OK\r\nContent-Length: 5\r\nConnection: close\r\n\r\nsocks', true)
	defer {
		proxy.stop()
	}
	client := through(ProxyConfig{
		http_proxy: 'socks5://127.0.0.1:${proxy.port()}'
	})
	assert client.get(bg(), 'http://example.test:8080/x')!.text() == 'socks'
	// CONNECT, by name: example.test, port 8080.
	assert proxy.seen[0] == 'socks 050100030c' + 'example.test'.bytes().hex() + '1f90'
	assert proxy.seen[1].starts_with('GET /x HTTP/1.1\r\nHost: example.test:8080\r\n')
}

fn test_no_proxy_hosts_go_direct_and_a_refused_proxy_says_so() {
	mut server := httptest.new_server(fn (mut w httptest.ResponseWriter, r &httptest.Request) {
		w.write_string('direct')
	}) or { panic(err) }
	defer {
		server.close()
	}
	// Loopback addresses never go through a proxy.
	client := through(ProxyConfig{
		http_proxy: '127.0.0.1:1'
	})
	assert client.get(bg(), server.url)!.text() == 'direct'
	refused := through(ProxyConfig{
		http_proxy: '127.0.0.1:1'
	})
	refused.get(bg(), 'http://example.test/') or {
		assert err.msg().contains('proxyconnect tcp: dial tcp 127.0.0.1:1: connect: connection refused'), err.msg()
		return
	}
	assert false, 'the request went through'
}
