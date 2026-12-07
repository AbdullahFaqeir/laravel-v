module httpclient

import context
import encoding.base64
import io
import net
import net.ssl
import os
import strings
import sync
import time
import laravel.flate

// A read waits for data in slices this long, so a canceled context or a
// passed deadline ends it soon after.
const read_slice = 25 * time.millisecond

// ssl_timeout is mbedtls's MBEDTLS_ERR_SSL_TIMEOUT.
const ssl_timeout = -0x6800

// head_limit is the most a response's status line and headers may take.
const head_limit = 1 << 20

// RoundTripper sends one request and reads the head of its response, as
// Go's http.RoundTripper does. The pool new makes is the client's;
// Client.transport sets another, and a fake wraps it.
pub interface RoundTripper {
mut:
	round_trip(req &Request) !&Incoming
}

// Incoming is a response as a RoundTripper returns it: its status and
// headers, and its body, still to be read.
@[heap]
pub struct Incoming {
pub:
	status int
	header Header
	// proto is the protocol the response came in: HTTP/1.1 or HTTP/2.0.
	proto string = 'HTTP/1.1'
	// url is the URL of the request it answers.
	url string
pub mut:
	body Body
}

// Body is a response's body: read until io.Eof, then close.
pub interface Body {
mut:
	read(mut buf []u8) !int
	close()
}

// Request is one attempt of a request, as BeforeSending hooks, redirect
// policies and transports see it.
@[heap]
pub struct Request {
pub mut:
	method string
	// url is the whole URL, with its query string.
	url    string
	header Header
	// body is what the request sends, if anything.
	body ?&Outgoing
pub:
	ctx context.Context
mut:
	watch           &Watch = unsafe { nil }
	connect_timeout time.Duration
}

// host returns the request URL's host, with its port when it names one,
// as Go's URL.Host is.
pub fn (r &Request) host() string {
	return parse_target(r.url) or { return '' }.authority
}

// body_bytes returns the whole body the request sends.
pub fn (r &Request) body_bytes() ![]u8 {
	body := r.body or { return []u8{} }
	return body.bytes()
}

// Outgoing is a request's body: write writes all of it, from the start,
// for each attempt. A length of -1 is unknown, and sent chunked.
@[heap]
pub struct Outgoing {
pub:
	length       i64
	content_type string
	write        fn (mut w io.Writer) ! @[required]
}

// bytes returns the whole body.
pub fn (o &Outgoing) bytes() ![]u8 {
	mut buffer := &Buffer{}
	o.write(mut buffer)!
	return buffer.data
}

// Buffer is a writer that keeps what it's given.
@[heap]
struct Buffer {
mut:
	data []u8
}

fn (mut b Buffer) write(data []u8) !int {
	b.data << data
	return data.len
}

// TimedOut is a read that waited longer than its timeout.
struct TimedOut {
	Error
}

fn (e TimedOut) msg() string {
	return 'i/o timeout'
}

// Canceled is a request whose context ended, with the context's cause.
struct Canceled {
	Error
	cause IError
}

fn (e Canceled) msg() string {
	return e.cause.msg()
}

// Watch limits how long an attempt waits: for the whole response, or for
// each read of a streamed one, after reset.
@[heap]
pub struct Watch {
	ctx context.Context
mut:
	mu       &sync.Mutex = sync.new_mutex()
	timeout   time.Duration
	deadline  time.Time
	streaming bool
}

fn new_watch(ctx context.Context, timeout time.Duration) &Watch {
	mut w := &Watch{
		ctx:     ctx
		timeout: timeout
	}
	if timeout > 0 {
		w.deadline = time.now().add(timeout)
	}
	return w
}

// reset restarts the timeout, for the next read of a stream.
fn (mut w Watch) reset() {
	w.mu.lock()
	if w.timeout > 0 {
		w.deadline = time.now().add(w.timeout)
	}
	w.mu.unlock()
}

// check fails when the context ended or the timeout passed.
fn (mut w Watch) check() ! {
	mut c := w.ctx
	if c.err() !is none {
		return Canceled{
			cause: context.cause(w.ctx)
		}
	}
	w.mu.lock()
	deadline := w.deadline
	w.mu.unlock()
	if !unset(deadline) && time.now() >= deadline {
		return TimedOut{}
	}
}

// slice returns how long the next wait may last.
fn (mut w Watch) slice() time.Duration {
	w.mu.lock()
	deadline := w.deadline
	w.mu.unlock()
	if unset(deadline) {
		return read_slice
	}
	left := deadline - time.now()
	if left < read_slice {
		return if left > 0 { left } else { time.millisecond }
	}
	return read_slice
}

// unset tells whether t is the zero time, which stands for no deadline.
fn unset(t time.Time) bool {
	return t.year == 0 && t.month == 0 && t.day == 0 && t.unix() == time.Time{}.unix()
}

// Wire is a connection, plain or over TLS.
interface Wire {
mut:
	read(mut buf []u8) !int
	write(buf []u8) !int
	close() !
	set_read_timeout(t time.Duration)
}

// Conn is a pooled connection and the bytes read from it but not yet
// used.
@[heap]
struct Conn {
	key string
mut:
	wire     Wire
	leftover []u8
	reused   bool
	// via_proxy marks a connection to an HTTP proxy that forwards http://
	// requests, which take the whole URL and the proxy's credentials.
	via_proxy  bool
	proxy_auth string
	// h2 marks a connection whose TLS handshake chose HTTP/2; tls is
	// its TLS connection.
	h2  bool
	tls &ssl.SSLConn = unsafe { nil }
	// idle_since is when the connection went back to the pool.
	idle_since time.Time
}

// read reads from the leftover bytes, then the connection, waiting as the
// watch allows.
fn (mut c Conn) read(mut watch Watch, mut buf []u8) !int {
	if c.leftover.len > 0 {
		n := if c.leftover.len < buf.len { c.leftover.len } else { buf.len }
		copy(mut buf, c.leftover[..n])
		c.leftover = c.leftover[n..].clone()
		return n
	}
	for {
		watch.check()!
		c.wire.set_read_timeout(watch.slice())
		n := c.read_once(mut buf)!
		if n == 0 {
			return io.Eof{}
		}
		if n > 0 {
			return n
		}
	}
	return io.Eof{}
}

// read_once reads what's there, and returns -1 when the wait timed out.
fn (mut c Conn) read_once(mut buf []u8) !int {
	return c.wire.read(mut buf) or {
		if err.code() == net.err_timed_out_code || err.code() == ssl_timeout {
			return -1
		}
		return err
	}
}

fn (mut c Conn) write_all(data []u8) ! {
	mut sent := 0
	for sent < data.len {
		n := c.wire.write(data[sent..])!
		if n <= 0 {
			return error('the connection closed while the request was being written')
		}
		sent += n
	}
}

fn (mut c Conn) close() {
	c.wire.close() or {}
}

// Pool is the transport a client sends through: HTTP/1.1, plain or over
// TLS, keeping idle connections open for the next request to the same
// host.
@[heap]
pub struct Pool {
mut:
	mu   &sync.Mutex = sync.new_mutex()
	idle map[string][]&Conn
	// h2 holds each host's shared HTTP/2 connections.
	h2 map[string][]&H2Session
	// proxies picks each request's proxy, from the environment as Go's
	// http.ProxyFromEnvironment does.
	proxies Proxies
	// roots are the PEM certificates TLS trusts in place of the system's.
	roots string
}

// new_pool returns a transport with its own connections, sending through
// the proxies the environment names: http_proxy, https_proxy and no_proxy,
// read once for the process, as Go's http.ProxyFromEnvironment does.
pub fn new_pool() &Pool {
	return &Pool{
		proxies: environment_proxies()
	}
}

// EnvProxies holds the environment's proxies once they are read.
@[heap]
struct EnvProxies {
mut:
	mu      &sync.Mutex = sync.new_mutex()
	read    bool
	proxies Proxies
}

const process_proxies = &EnvProxies{}

fn environment_proxies() Proxies {
	mut e := unsafe { process_proxies }
	e.mu.lock()
	defer {
		e.mu.unlock()
	}
	if !e.read {
		e.proxies = proxy_config_from_environment().proxies()
		e.read = true
	}
	return e.proxies
}

// use_proxies sends the pool's requests through the proxies cfg names in
// place of the environment's; ProxyConfig{} sends every request direct.
pub fn (mut p Pool) use_proxies(cfg ProxyConfig) {
	p.proxies = cfg.proxies()
}

// use_root_cas makes the pool's TLS connections trust the certificates in
// pem, and only them, as Go's tls.Config.RootCAs does.
pub fn (mut p Pool) use_root_cas(pem string) {
	p.roots = pem
}

// Go's DefaultTransport keeps 2 idle connections a host, 100 in all, for
// 90 seconds.
const idle_per_host = 2
const idle_total = 100
const idle_conn_timeout = 90 * time.second

fn (mut p Pool) take(key string) ?&Conn {
	p.mu.lock()
	defer {
		p.mu.unlock()
	}
	mut list := p.idle[key] or { return none }
	// As Go's transport, a connection idle longer than 90 seconds is
	// closed rather than used.
	for list.len > 0 {
		mut conn := list.pop()
		if time.now() - conn.idle_since > idle_conn_timeout {
			conn.close()
			continue
		}
		p.idle[key] = list
		conn.reused = true
		return conn
	}
	p.idle[key] = list
	return none
}

fn (mut p Pool) give(conn &Conn) {
	mut c := unsafe { conn }
	c.idle_since = time.now()
	p.mu.lock()
	mut list := p.idle[conn.key] or { []&Conn{} }
	if list.len >= idle_per_host {
		p.mu.unlock()
		c.close()
		return
	}
	// Past 100 idle connections in all, the one idle longest goes.
	mut total := 0
	mut oldest_key := ''
	mut oldest := time.now()
	for key, conns in p.idle {
		total += conns.len
		if conns.len > 0 && conns[0].idle_since < oldest {
			oldest = conns[0].idle_since
			oldest_key = key
		}
	}
	mut evicted := &Conn(unsafe { nil })
	if total >= idle_total && oldest_key != '' {
		mut conns := p.idle[oldest_key] or { []&Conn{} }
		evicted = conns[0]
		p.idle[oldest_key] = conns[1..].clone()
		if oldest_key == conn.key {
			list = p.idle[oldest_key] or { []&Conn{} }
		}
	}
	list << conn
	p.idle[conn.key] = list
	p.mu.unlock()
	if !isnil(evicted) {
		evicted.close()
	}
}

// Target is a URL taken apart for the wire.
struct Target {
	scheme    string
	hostname  string
	port      int
	authority string
	// path is the request target, the path and query as written.
	path     string
	userinfo string
}

fn parse_target(raw string) !Target {
	scheme, rest := if i := raw.index('://') {
		raw[..i].to_lower(), raw[i + 3..]
	} else {
		return error('the URL has no scheme')
	}
	mut end := rest.len
	for i, c in rest {
		if c in [`/`, `?`, `#`] {
			end = i
			break
		}
	}
	mut authority := rest[..end]
	mut path := rest[end..]
	if i := path.index('#') {
		path = path[..i]
	}
	if path == '' || path[0] == `?` {
		path = '/' + path
	}
	mut userinfo := ''
	if at := authority.last_index('@') {
		userinfo = authority[..at]
		authority = authority[at + 1..]
	}
	mut hostname := authority
	mut port := if scheme == 'https' { 443 } else { 80 }
	if authority.starts_with('[') {
		close := authority.index(']') or { return error('the host is missing its closing ]') }
		hostname = authority[1..close]
		if authority.len > close + 2 && authority[close + 1] == `:` {
			port = authority[close + 2..].int()
		}
	} else if colon := authority.last_index(':') {
		hostname = authority[..colon]
		if authority.len > colon + 1 {
			port = authority[colon + 1..].int()
		}
	}
	return Target{
		scheme:    scheme
		hostname:  hostname
		port:      port
		authority: authority
		path:      path
		userinfo:  userinfo
	}
}

// round_trip sends a request on a pooled connection, or a new one, and
// reads its response's head.
pub fn (mut p Pool) round_trip(req &Request) !&Incoming {
	target := parse_target(req.url)!
	proxy_url := p.proxies.proxy_for(req.url)!
	mut proxy := ?Target(none)
	mut key := '${target.scheme}://${target.hostname}:${target.port}'
	if proxy_url != '' {
		found := parse_proxy_target(proxy_url)!
		proxy = found
		key = if target.scheme == 'http' && found.scheme in ['http', 'https'] {
			// An HTTP proxy forwards every http:// request on one
			// connection.
			'${proxy_url}|http'
		} else {
			'${proxy_url}|${key}'
		}
	}
	mut watch := req.watch
	if isnil(watch) {
		watch = new_watch(req.ctx, 0)
	}
	mut h1_retried := false
	mut h2_retry := 0
	for {
		// A request an HTTP/2 server never processed goes again, after
		// Go's backoff: at once, then 1s, 2s, 4s and on.
		if h2_retry > 1 {
			wait := time.second * (i64(1) << (h2_retry - 2))
			deadline := time.now().add(wait)
			for time.now() < deadline {
				watch.check()!
				time.sleep(10 * time.millisecond)
			}
		}
		mut session := p.h2_session(key)
		if isnil(session) {
			mut conn := p.take(key) or { p.dial(target, proxy, key, req, mut watch)! }
			if !conn.h2 {
				if incoming := p.exchange(mut conn, target, req, mut watch) {
					return incoming
				} else {
					conn.close()
					// A pooled connection the server closed meanwhile fails
					// before anything arrives: try once more on a new one.
					if !(conn.reused && !h1_retried && err is io.Eof) {
						return err
					}
					h1_retried = true
					continue
				}
			}
			session = p.add_h2(mut conn, key)!
		}
		if incoming := session.round_trip(target, req, mut watch) {
			return incoming
		} else {
			if err is H2Retry {
				h2_retry++
				continue
			}
			return err
		}
	}
	return error('unreachable')
}

// parse_proxy_target reads a proxy's URL, with the port of its scheme when
// it names none.
fn parse_proxy_target(raw string) !Target {
	t := parse_target(raw)!
	if t.authority.contains(':') && !t.authority.ends_with(']') {
		return t
	}
	return Target{
		...t
		port: match t.scheme {
			'https' { 443 }
			'socks5', 'socks5h' { 1080 }
			else { 80 }
		}
	}
}

// Dialed is a connection a thread opens, and whether the request still
// waits for it.
@[heap]
struct Dialed {
mut:
	mu        &sync.Mutex = sync.new_mutex()
	done      bool
	abandoned bool
	conn      ?Wire
	h2        bool
	tls       &ssl.SSLConn = unsafe { nil }
	err       ?IError
	took      time.Duration
}

// dial opens a connection, waiting no longer than the request's connect
// timeout.
fn (mut p Pool) dial(target Target, proxy ?Target, key string, req &Request, mut watch Watch) !&Conn {
	mut dialed := &Dialed{}
	started := time.now()
	roots := p.roots
	spawn fn [mut dialed, target, proxy, started, roots] () {
		route := open_route(target, proxy, roots) or {
			dialed.mu.lock()
			dialed.err = err
			dialed.done = true
			dialed.took = time.now() - started
			dialed.mu.unlock()
			return
		}
		dialed.mu.lock()
		dialed.took = time.now() - started
		if dialed.abandoned {
			dialed.mu.unlock()
			mut w := route.wire
			w.close() or {}
			return
		}
		dialed.conn = route.wire
		dialed.h2 = route.h2
		dialed.tls = route.tls
		dialed.done = true
		dialed.mu.unlock()
	}()
	for {
		dialed.mu.lock()
		if dialed.done {
			conn := dialed.conn
			h2 := dialed.h2
			tls := dialed.tls
			failed := dialed.err
			took := dialed.took
			dialed.mu.unlock()
			if req.connect_timeout > 0 && took >= req.connect_timeout {
				if mut w := conn {
					w.close() or {}
				}
				return TimedOut{}
			}
			if wire := conn {
				mut c := &Conn{
					key:  key
					wire: wire
				}
				c.h2 = h2
				c.tls = tls
				if via := proxy {
					if target.scheme == 'http' && via.scheme in ['http', 'https'] {
						c.via_proxy = true
						c.proxy_auth = proxy_auth(via)
					}
				}
				return c
			}
			return failed or { error('the connection failed') }
		}
		dialed.mu.unlock()
		watch.check() or {
			abandon(mut dialed)
			return err
		}
		if req.connect_timeout > 0 && time.now() - started >= req.connect_timeout {
			abandon(mut dialed)
			return TimedOut{}
		}
		time.sleep(time.millisecond)
	}
	return error('the connection failed')
}

fn abandon(mut dialed Dialed) {
	dialed.mu.lock()
	dialed.abandoned = true
	if mut wire := dialed.conn {
		wire.close() or {}
	}
	dialed.mu.unlock()
}

fn address_of(t Target) string {
	return join_host_port(t.hostname, t.port.str())
}

// Route is an opened connection, and whether its TLS handshake chose
// HTTP/2.
struct Route {
	wire Wire
	h2   bool
	tls  &ssl.SSLConn = unsafe { nil }
}

fn open_wire(address string, target Target, roots string) !Route {
	mut tcp := net.dial_tcp(address) or { return dial_error(address, err) }
	if target.scheme != 'https' {
		return Route{
			wire: tcp
		}
	}
	return start_tls(mut tcp, target.hostname, roots, true)!
}

// start_tls runs a TLS handshake on tcp. When alpn is set it offers h2 and
// http/1.1, as Go's transport does for https:// targets, and reports
// whether the server chose h2.
fn start_tls(mut tcp net.TcpConn, hostname string, roots string, alpn bool) !Route {
	mut tls := ssl.new_ssl_conn(
		validate:               true
		verify:                 roots
		in_memory_verification: roots != ''
		alpn_protocols:         if alpn { ['h2', 'http/1.1'] } else { []string{} }
	) or {
		tcp.close() or {}
		return err
	}
	tls.connect(mut tcp, hostname) or {
		tcp.close() or {}
		return err
	}
	return Route{
		wire: tls
		h2:   alpn && tls.negotiated_alpn() == 'h2'
		tls:  tls
	}
}

// ProxyConnectError is a failure to reach a proxy, as Go's net.OpError
// with the proxyconnect operation.
pub struct ProxyConnectError {
	Error
pub:
	cause IError
}

pub fn (e ProxyConnectError) msg() string {
	return 'proxyconnect tcp: ${e.cause.msg()}'
}

pub fn (e ProxyConnectError) code() int {
	return e.cause.code()
}

pub fn (e ProxyConnectError) unwrap() IError {
	return e.cause
}

// open_route opens a connection to the target, or to it through the
// proxy, as Go's Transport.dialConn does: an HTTP proxy forwards http://
// requests and tunnels https:// ones with CONNECT, and a SOCKS5 proxy
// connects to either.
fn open_route(target Target, proxy ?Target, roots string) !Route {
	via := proxy or { return open_wire(address_of(target), target, roots) }
	if via.scheme !in ['http', 'https', 'socks5', 'socks5h'] {
		return error('httpclient: the proxy ${via.scheme}://${via.authority} has a scheme other than http, https or socks5')
	}
	address := address_of(via)
	mut tcp := net.dial_tcp(address) or {
		return ProxyConnectError{
			cause: dial_error(address, err)
		}
	}
	match via.scheme {
		'socks5', 'socks5h' {
			socks_connect(mut tcp, via, target) or {
				tcp.close() or {}
				return err
			}
			if target.scheme == 'https' {
				return start_tls(mut tcp, target.hostname, roots, true)!
			}
			return Route{
				wire: tcp
			}
		}
		else {}
	}
	if target.scheme == 'http' {
		if via.scheme == 'https' {
			return start_tls(mut tcp, via.hostname, roots, false) or {
				return ProxyConnectError{
					cause: err
				}
			}
		}
		return Route{
			wire: tcp
		}
	}
	if via.scheme == 'https' {
		// TLS to the proxy, CONNECT over it, then TLS to the target
		// inside that.
		outer_fd := tcp.sock.handle
		proxy_route := start_tls(mut tcp, via.hostname, roots, false) or {
			return ProxyConnectError{
				cause: err
			}
		}
		mut outer := proxy_route.tls
		mut outer_wire := Wire(outer)
		proxy_tunnel(mut outer_wire, via, target) or {
			outer.close() or {}
			return err
		}
		return tls_over(mut outer, outer_fd, target.hostname, roots)!
	}
	mut plain := Wire(tcp)
	proxy_tunnel(mut plain, via, target) or {
		tcp.close() or {}
		return err
	}
	return start_tls(mut tcp, target.hostname, roots, true)!
}

// proxy_auth is the Proxy-Authorization a proxy URL's credentials give.
fn proxy_auth(via Target) string {
	if via.userinfo == '' {
		return ''
	}
	user := urllib_unescape(via.userinfo.all_before(':'))
	password := if via.userinfo.contains(':') { urllib_unescape(via.userinfo.all_after(':')) } else { '' }
	return 'Basic ' + base64.encode_str(user + ':' + password)
}

// proxy_tunnel asks an HTTP proxy to CONNECT to the target, as Go does,
// and reads its answer byte by byte, so nothing of the TLS that follows
// is read.
fn proxy_tunnel(mut tcp Wire, via Target, target Target) ! {
	addr := address_of(target)
	mut head := 'CONNECT ${addr} HTTP/1.1\r\nHost: ${addr}\r\nUser-Agent: Go-http-client/1.1\r\n'
	auth := proxy_auth(via)
	if auth != '' {
		head += 'Proxy-Authorization: ${auth}\r\n'
	}
	head += '\r\n'
	tcp.write(head.bytes())!
	tcp.set_read_timeout(time.minute)
	mut got := []u8{}
	mut one := []u8{len: 1}
	for {
		n := tcp.read(mut one)!
		if n <= 0 {
			return io.Eof{}
		}
		got << one[0]
		if got.len > head_limit {
			return error('httpclient: the proxy\'s answer to CONNECT is too long')
		}
		if got.len >= 4 && got[got.len - 4..].bytestr() == '\r\n\r\n' {
			break
		}
	}
	status_line := got.bytestr().all_before('\r\n')
	status := status_line.all_after(' ')
	code := status.all_before(' ')
	if code != '200' {
		if !status.contains(' ') {
			return error('unknown status code')
		}
		return error(status.all_after(' '))
	}
}

// socks_connect asks a SOCKS5 proxy (RFC 1928) to connect to the target,
// with the proxy URL's credentials (RFC 1929) when it has them, as Go's
// socks dialer does: by name, the proxy looking it up.
fn socks_connect(mut tcp net.TcpConn, via Target, target Target) ! {
	tcp.set_read_timeout(time.minute)
	with_auth := via.userinfo != ''
	if with_auth {
		tcp.write([u8(5), 2, 0, 2])!
	} else {
		tcp.write([u8(5), 1, 0])!
	}
	choice := read_exactly(mut tcp, 2)!
	if choice[0] != 5 {
		return error('socks connect tcp ${address_of(via)}->${address_of(target)}: unexpected protocol version ${choice[0]}')
	}
	match choice[1] {
		0 {}
		2 {
			if !with_auth {
				return error('socks connect tcp ${address_of(via)}->${address_of(target)}: no acceptable authentication methods')
			}
			user := urllib_unescape(via.userinfo.all_before(':'))
			password := if via.userinfo.contains(':') { urllib_unescape(via.userinfo.all_after(':')) } else { '' }
			mut req := [u8(1), u8(user.len)]
			req << user.bytes()
			req << u8(password.len)
			req << password.bytes()
			tcp.write(req)!
			answer := read_exactly(mut tcp, 2)!
			if answer[1] != 0 {
				return error('socks connect tcp ${address_of(via)}->${address_of(target)}: username/password authentication failed')
			}
		}
		else {
			return error('socks connect tcp ${address_of(via)}->${address_of(target)}: no acceptable authentication methods')
		}
	}
	mut req := [u8(5), 1, 0]
	if ip := netip_parse(target.hostname) {
		if ip.is4 {
			req << u8(1)
			req << ip.bytes[12..16]
		} else {
			req << u8(4)
			req << ip.bytes
		}
	} else {
		if target.hostname.len > 255 {
			return error('socks connect tcp ${address_of(via)}->${address_of(target)}: FQDN too long')
		}
		req << u8(3)
		req << u8(target.hostname.len)
		req << target.hostname.bytes()
	}
	req << u8(target.port >> 8)
	req << u8(target.port & 0xff)
	tcp.write(req)!
	reply := read_exactly(mut tcp, 4)!
	if reply[1] != 0 {
		reasons := ['', 'general SOCKS server failure', 'connection not allowed by ruleset',
			'network unreachable', 'host unreachable', 'connection refused', 'TTL expired',
			'command not supported', 'address type not supported']
		reason := if reply[1] < reasons.len { reasons[reply[1]] } else { 'unknown code: ${reply[1]}' }
		return error('socks connect tcp ${address_of(via)}->${address_of(target)}: ${reason}')
	}
	// The bound address, which the client doesn't need.
	rest := match reply[3] {
		1 { 4 }
		4 { 16 }
		3 { int(read_exactly(mut tcp, 1)![0]) }
		else { return error('socks connect tcp ${address_of(via)}->${address_of(target)}: unknown address type ${reply[3]}') }
	}
	read_exactly(mut tcp, rest + 2)!
}

fn read_exactly(mut tcp net.TcpConn, n int) ![]u8 {
	mut out := []u8{}
	mut buf := []u8{len: n}
	for out.len < n {
		mut part := unsafe { buf[..n - out.len] }
		got := tcp.read(mut part)!
		if got <= 0 {
			return io.Eof{}
		}
		out << part[..got]
	}
	return out
}

// dial_error describes a failed dial as Go does, such as dial tcp
// 127.0.0.1:1: connect: connection refused, keeping the error's code.
fn dial_error(address string, err IError) IError {
	code := err.code()
	if code > 0 {
		reason := os.posix_get_error_msg(code)
		lowered := if reason.len > 0 { reason[..1].to_lower() + reason[1..] } else { reason }
		return error_with_code('dial tcp ${address}: connect: ${lowered}', code)
	}
	first := err.msg().all_before('\n').trim_space()
	if first.contains('could not resolve') || err.msg().contains('could not resolve') {
		return error_with_code('dial tcp: lookup ${address.all_before_last(':')}: no such host', code)
	}
	return error_with_code('dial tcp ${address}: ${first}', code)
}

// exchange writes the request and reads its response's head.
fn (mut p Pool) exchange(mut conn Conn, target Target, req &Request, mut watch Watch) !&Incoming {
	mut head := strings.new_builder(256)
	if conn.via_proxy {
		head.write_string('${req.method} ${target.scheme}://${target.authority}${target.path} HTTP/1.1\r\n')
	} else {
		head.write_string('${req.method} ${target.path} HTTP/1.1\r\n')
	}
	head.write_string('Host: ${target.authority}\r\n')
	mut header := req.header.clone()
	// As Go's Request.write: the first User-Agent, after Host, or Go's own
	// when the request names none; an empty one sends none.
	user_agent := if header.has('User-Agent') {
		header.get('User-Agent')
	} else {
		'Go-http-client/1.1'
	}
	if user_agent != '' {
		head.write_string('User-Agent: ${user_agent}\r\n')
	}
	if conn.via_proxy && conn.proxy_auth != '' {
		header.set('Proxy-Authorization', conn.proxy_auth)
	}
	// As Go's transport, ask for gzip, and undo it, unless the request
	// asks for an encoding or a range itself.
	added_gzip := header.get('Accept-Encoding') == '' && header.get('Range') == ''
		&& req.method != 'HEAD'
	if added_gzip {
		header.set('Accept-Encoding', 'gzip')
	}
	if target.userinfo != '' && !header.has('Authorization') {
		user := urllib_unescape(target.userinfo)
		header.set('Authorization', 'Basic ' + base64.encode_str(user))
	}
	body := req.body
	mut length := i64(0)
	if b := body {
		length = b.length
		if length >= 0 {
			header.set('Content-Length', length.str())
			header.del('Transfer-Encoding')
		} else {
			header.set('Transfer-Encoding', 'chunked')
			header.del('Content-Length')
		}
	} else if req.method in ['POST', 'PUT', 'PATCH'] {
		header.set('Content-Length', '0')
	}
	raw := map[string][]string(header)
	mut keys := raw.keys().filter(it != 'Host' && it != 'User-Agent')
	keys.sort()
	for k in keys {
		for v in raw[k] or { []string{} } {
			head.write_string('${k}: ${v}\r\n')
		}
	}
	head.write_string('\r\n')
	conn.write_all(head.str().bytes())!
	if b := body {
		if length >= 0 {
			mut w := &ConnWriter{
				conn: conn
			}
			b.write(mut w)!
		} else {
			mut w := &ChunkedWriter{
				conn: conn
			}
			b.write(mut w)!
			conn.write_all('0\r\n\r\n'.bytes())!
		}
	}
	for {
		status, response_header, keep := read_head(mut conn, mut watch)!
		if status >= 100 && status < 200 && status != 101 {
			continue
		}
		mut response_head := response_header.clone()
		reader := new_body_reader(mut p, mut conn, req.method, status, response_header,
			keep && !req.header.get('Connection').to_lower().contains('close'), mut watch)!
		has_body := req.method != 'HEAD' && response_head.get('Content-Length') != '0'
			&& status != 204 && status != 304
		if added_gzip && has_body && response_head.get('Content-Encoding').to_lower() == 'gzip' {
			response_head.del('Content-Encoding')
			response_head.del('Content-Length')
			return &Incoming{
				status: status
				header: response_head
				url:    req.url
				body:   &GzipBody{
					inner: reader
				}
			}
		}
		return &Incoming{
			status: status
			header: response_head
			url:    req.url
			body:   reader
		}
	}
	return error('no response')
}

fn urllib_unescape(s string) string {
	mut out := []u8{}
	mut i := 0
	for i < s.len {
		if s[i] == `%` && i + 2 < s.len {
			out << u8((s[i + 1..i + 3]).parse_uint(16, 8) or { u64(`%`) })
			i += 3
			continue
		}
		out << s[i]
		i++
	}
	return out.bytestr()
}

@[heap]
struct ConnWriter {
mut:
	conn &Conn
}

fn (mut w ConnWriter) write(data []u8) !int {
	w.conn.write_all(data)!
	return data.len
}

@[heap]
struct ChunkedWriter {
mut:
	conn &Conn
}

fn (mut w ChunkedWriter) write(data []u8) !int {
	if data.len == 0 {
		return 0
	}
	w.conn.write_all('${data.len:x}\r\n'.bytes())!
	w.conn.write_all(data)!
	w.conn.write_all('\r\n'.bytes())!
	return data.len
}

// read_head reads a status line and headers, and tells whether the
// connection may be used again.
fn read_head(mut conn Conn, mut watch Watch) !(int, Header, bool) {
	mut data := []u8{}
	mut buf := []u8{len: 4096}
	mut end := -1
	for end < 0 {
		n := conn.read(mut watch, mut buf)!
		data << buf[..n]
		end = index_of_blank_line(data)
		if end < 0 && data.len > head_limit {
			return error('the response head is longer than ${head_limit} bytes')
		}
	}
	conn.leftover = data[end + 4..].clone()
	lines := data[..end].bytestr().split('\r\n')
	status_line := lines[0]
	parts := status_line.split_nth(' ', 3)
	if parts.len < 2 || !parts[0].starts_with('HTTP/') {
		return error('malformed HTTP response ${quote(status_line)}')
	}
	status := parts[1].int()
	if status < 100 || status > 999 {
		return error('malformed HTTP status code ${quote(parts[1])}')
	}
	mut header := Header(map[string][]string{})
	for line in lines[1..] {
		colon := line.index(':') or { continue }
		header.add(line[..colon].trim_space(), line[colon + 1..].trim_space())
	}
	connection := header.get('Connection').to_lower()
	keep := if parts[0] == 'HTTP/1.0' {
		connection.contains('keep-alive')
	} else {
		!connection.contains('close')
	}
	return status, header, keep
}

fn index_of_blank_line(data []u8) int {
	if data.len < 4 {
		return -1
	}
	for i in 0 .. data.len - 3 {
		if data[i] == `\r` && data[i + 1] == `\n` && data[i + 2] == `\r` && data[i + 3] == `\n` {
			return i
		}
	}
	return -1
}

fn quote(s string) string {
	return '"' + s.replace('\\', '\\\\').replace('"', '\\"') + '"'
}

enum Framing {
	none_
	length
	chunked
	until_close
}

// WireBody reads a response's body from its connection, and gives the
// connection back to the pool once the whole body is read.
@[heap]
struct WireBody {
	framing Framing
	keep    bool
mut:
	pool   &Pool
	conn   &Conn
	watch  &Watch
	left   i64
	// chunk_left is what's left of the current chunk; -1 before the first.
	chunk_left i64 = -1
	done       bool
	closed     bool
}

fn new_body_reader(mut pool Pool, mut conn Conn, method string, status int, header Header, keep bool, mut watch Watch) !&WireBody {
	mut framing := Framing.until_close
	mut left := i64(0)
	if method == 'HEAD' || status == 204 || status == 304 {
		framing = .none_
	} else if header.get('Transfer-Encoding').to_lower().contains('chunked') {
		framing = .chunked
	} else if header.has('Content-Length') {
		framing = .length
		left = header.get('Content-Length').trim_space().i64()
		if left < 0 {
			return error('bad Content-Length ${quote(header.get('Content-Length'))}')
		}
	}
	mut body := &WireBody{
		framing: framing
		keep:    keep && framing != .until_close
		pool:    pool
		conn:    conn
		watch:   watch
		left:    left
	}
	if framing == .none_ || (framing == .length && left == 0) {
		body.finish()
	}
	return body
}

// finish ends a body read to its end, giving its connection back.
fn (mut b WireBody) finish() {
	if b.done {
		return
	}
	b.done = true
	if b.keep {
		b.pool.give(b.conn)
	} else {
		b.conn.close()
	}
}

pub fn (mut b WireBody) read(mut buf []u8) !int {
	if b.done || b.closed {
		return io.Eof{}
	}
	match b.framing {
		.none_ {
			return io.Eof{}
		}
		.length {
			if b.left <= 0 {
				b.finish()
				return io.Eof{}
			}
			want := if i64(buf.len) < b.left { buf.len } else { int(b.left) }
			mut part := unsafe { buf[..want] }
			n := b.conn.read(mut b.watch, mut part) or {
				if err is io.Eof {
					b.closed = true
					b.conn.close()
					return error('unexpected EOF')
				}
				return err
			}
			b.left -= n
			b.watch.reset_if_streaming()
			if b.left == 0 {
				b.finish()
			}
			return n
		}
		.chunked {
			return b.read_chunked(mut buf)
		}
		.until_close {
			n := b.conn.read(mut b.watch, mut buf) or {
				if err is io.Eof {
					b.finish()
				}
				return err
			}
			b.watch.reset_if_streaming()
			return n
		}
	}
}

fn (mut b WireBody) read_chunked(mut buf []u8) !int {
	if b.chunk_left <= 0 {
		if b.chunk_left == 0 {
			b.read_line()!
		}
		size_line := b.read_line()!
		size_text := size_line.all_before(';').trim_space()
		size := i64((size_text).parse_uint(16, 63) or {
			return error('malformed chunk size ${quote(size_text)}')
		})
		if size == 0 {
			for {
				trailer := b.read_line()!
				if trailer == '' {
					break
				}
			}
			b.finish()
			return io.Eof{}
		}
		b.chunk_left = size
	}
	want := if i64(buf.len) < b.chunk_left { buf.len } else { int(b.chunk_left) }
	mut part := unsafe { buf[..want] }
	n := b.conn.read(mut b.watch, mut part)!
	b.chunk_left -= n
	b.watch.reset_if_streaming()
	return n
}

fn (mut b WireBody) read_line() !string {
	mut line := []u8{}
	mut one := []u8{len: 1}
	for {
		b.conn.read(mut b.watch, mut one)!
		if one[0] == `\n` {
			break
		}
		line << one[0]
		if line.len > 4096 {
			return error('a chunk line is too long')
		}
	}
	return line.bytestr().trim_right('\r')
}

pub fn (mut b WireBody) close() {
	if b.closed || b.done {
		b.closed = true
		return
	}
	b.closed = true
	// A body left unread can't share its connection.
	b.conn.close()
}

// streaming_on makes the watch time each read on its own, as a streamed
// response's is.
fn (mut w Watch) streaming_on() {
	w.mu.lock()
	w.streaming = true
	w.mu.unlock()
	w.reset()
}

fn (mut w Watch) reset_if_streaming() {
	w.mu.lock()
	on := w.streaming
	w.mu.unlock()
	if on {
		w.reset()
	}
}

// GzipBody is a body the transport asked for in gzip, read decompressed,
// as Go's transport reads it: the gzip reader starts at the first read.
@[heap]
struct GzipBody {
mut:
	inner  Body
	reader &flate.GzipReader = unsafe { nil }
}

fn (mut g GzipBody) read(mut buf []u8) !int {
	if isnil(g.reader) {
		g.reader = flate.new_gzip_reader(g.inner)!
	}
	return g.reader.read(mut buf)
}

fn (mut g GzipBody) close() {
	g.inner.close()
}
