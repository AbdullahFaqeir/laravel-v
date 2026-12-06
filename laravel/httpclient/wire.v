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
}

// new_pool returns a transport with its own connections.
pub fn new_pool() &Pool {
	return &Pool{}
}

const idle_per_host = 8

fn (mut p Pool) take(key string) ?&Conn {
	p.mu.lock()
	defer {
		p.mu.unlock()
	}
	mut list := p.idle[key] or { return none }
	if list.len == 0 {
		return none
	}
	mut conn := list.pop()
	p.idle[key] = list
	conn.reused = true
	return conn
}

fn (mut p Pool) give(conn &Conn) {
	p.mu.lock()
	mut list := p.idle[conn.key] or { []&Conn{} }
	if list.len >= idle_per_host {
		p.mu.unlock()
		mut c := unsafe { conn }
		c.close()
		return
	}
	list << conn
	p.idle[conn.key] = list
	p.mu.unlock()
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
	key := '${target.scheme}://${target.hostname}:${target.port}'
	mut watch := req.watch
	if isnil(watch) {
		watch = new_watch(req.ctx, 0)
	}
	for attempt in 0 .. 2 {
		mut conn := p.take(key) or { p.dial(target, key, req, mut watch)! }
		if incoming := p.exchange(mut conn, target, req, mut watch) {
			return incoming
		} else {
			conn.close()
			// A pooled connection the server closed meanwhile fails
			// before anything arrives: try once more on a new one.
			if !(conn.reused && attempt == 0 && err is io.Eof) {
				return err
			}
		}
	}
	return error('the connection closed before the response arrived')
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
	err       ?IError
	took      time.Duration
}

// dial opens a connection, waiting no longer than the request's connect
// timeout.
fn (mut p Pool) dial(target Target, key string, req &Request, mut watch Watch) !&Conn {
	mut dialed := &Dialed{}
	address := if target.hostname.contains(':') {
		'[${target.hostname}]:${target.port}'
	} else {
		'${target.hostname}:${target.port}'
	}
	started := time.now()
	spawn fn [mut dialed, address, target, started] () {
		wire := open_wire(address, target) or {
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
			mut w := wire
			w.close() or {}
			return
		}
		dialed.conn = wire
		dialed.done = true
		dialed.mu.unlock()
	}()
	for {
		dialed.mu.lock()
		if dialed.done {
			conn := dialed.conn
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
				return &Conn{
					key:  key
					wire: wire
				}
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

fn open_wire(address string, target Target) !Wire {
	mut tcp := net.dial_tcp(address) or { return dial_error(address, err) }
	if target.scheme != 'https' {
		return Wire(tcp)
	}
	mut tls := ssl.new_ssl_conn(validate: true) or {
		tcp.close() or {}
		return err
	}
	tls.connect(mut tcp, target.hostname) or {
		tcp.close() or {}
		return err
	}
	return Wire(tls)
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
	head.write_string('${req.method} ${target.path} HTTP/1.1\r\n')
	head.write_string('Host: ${target.authority}\r\n')
	mut header := req.header.clone()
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
	mut keys := raw.keys().filter(it != 'Host')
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
		mut reader := new_body_reader(mut p, mut conn, req.method, status, response_header,
			keep && !req.header.get('Connection').to_lower().contains('close'), mut watch)!
		return &Incoming{
			status: status
			header: response_header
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
