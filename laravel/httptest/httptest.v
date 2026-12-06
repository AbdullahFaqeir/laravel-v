// Module httptest runs a small HTTP/1.1 server for tests, as Go's
// net/http/httptest does: a handler answers each request, and can stream
// its answer, stall, or watch for the client to go away.
module httptest

import io
import net
import strings
import sync
import time

// Handler answers a request.
pub type Handler = fn (mut w ResponseWriter, r &Request)

// Server is a running test server; url is where it listens, such as
// http://127.0.0.1:41234.
@[heap]
pub struct Server {
pub:
	url string
mut:
	listener &net.TcpListener = unsafe { nil }
	handler  Handler          = unsafe { nil }
	mu       &sync.Mutex      = sync.new_mutex()
	accepted int
	closed   bool
	conns    []&net.TcpConn
	serving  &sync.WaitGroup = sync.new_waitgroup()
}

// new_server starts a server on a free port of 127.0.0.1.
pub fn new_server(handler Handler) !&Server {
	mut listener := net.listen_tcp(.ip, '127.0.0.1:0')!
	// The accept loop wakes up often, so close can stop it before the
	// listener's descriptor is closed and given to another socket.
	listener.set_accept_timeout(20 * time.millisecond)
	addr := listener.addr()!
	mut s := &Server{
		url:      'http://${addr}'
		listener: listener
		handler:  handler
	}
	s.serving.add(1)
	spawn s.serve()
	return s
}

// accepted returns how many connections the server has accepted.
pub fn (mut s Server) accepted() int {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	return s.accepted
}

// close stops the server and closes its connections.
pub fn (mut s Server) close() {
	s.mu.lock()
	if s.closed {
		s.mu.unlock()
		return
	}
	s.closed = true
	s.mu.unlock()
	s.serving.wait()
	s.listener.close() or {}
	s.mu.lock()
	mut conns := s.conns.clone()
	s.conns = []
	s.mu.unlock()
	for mut c in conns {
		c.close() or {}
	}
}

// untrack forgets a connection, and tells whether it was still tracked,
// so the caller is the one to close it.
fn (mut s Server) untrack(conn &net.TcpConn) bool {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	for i, c in s.conns {
		if voidptr(c) == voidptr(conn) {
			s.conns.delete(i)
			return true
		}
	}
	return false
}

fn (mut s Server) serve() {
	defer {
		s.serving.done()
	}
	for {
		s.mu.lock()
		stopping := s.closed
		s.mu.unlock()
		if stopping {
			return
		}
		mut conn := s.accept_one() or { continue }
		s.mu.lock()
		if s.closed {
			s.mu.unlock()
			conn.close() or {}
			return
		}
		s.accepted++
		s.conns << conn
		s.mu.unlock()
		spawn s.handle(mut conn)
	}
}

fn (mut s Server) accept_one() !&net.TcpConn {
	return s.listener.accept()
}

// Request is a request the server read.
@[heap]
pub struct Request {
pub:
	method string
	// uri is the request target, as sent: the path and query.
	uri    string
	path   string
	query  string
	header map[string][]string
	body   []u8
mut:
	conn &Conn = unsafe { nil }
}

// header_value returns the first value of a request header.
pub fn (r &Request) header_value(name string) string {
	values := r.header[canonical(name)] or { return '' }
	return if values.len > 0 { values[0] } else { '' }
}

// query_value returns the first value of a query parameter, decoded.
pub fn (r &Request) query_value(name string) string {
	for part in r.query.split('&') {
		key, value := if i := part.index('=') { part[..i], part[i + 1..] } else { part, '' }
		if unescape(key) == name {
			return unescape(value)
		}
	}
	return ''
}

// wait_closed waits until the client closes the connection or timeout
// passes, and tells whether it closed.
pub fn (r &Request) wait_closed(timeout time.Duration) bool {
	mut c := r.conn
	return c.wait_closed(timeout)
}

fn unescape(s string) string {
	mut out := []u8{}
	mut i := 0
	for i < s.len {
		if s[i] == `+` {
			out << ` `
		} else if s[i] == `%` && i + 2 < s.len {
			out << u8((s[i + 1..i + 3]).parse_uint(16, 8) or { u64(`%`) })
			i += 3
			continue
		} else {
			out << s[i]
		}
		i++
	}
	return out.bytestr()
}

// Conn is a server connection with the bytes read ahead of a request.
@[heap]
struct Conn {
mut:
	tcp      &net.TcpConn
	buffered []u8
	mu       &sync.Mutex = sync.new_mutex()
}

fn (mut c Conn) fill() !int {
	mut buf := []u8{len: 4096}
	c.tcp.set_read_timeout(30 * time.second)
	n := c.tcp.read(mut buf)!
	if n <= 0 {
		return io.Eof{}
	}
	c.buffered << buf[..n]
	return n
}

fn (mut c Conn) wait_closed(timeout time.Duration) bool {
	end := time.now().add(timeout)
	mut buf := []u8{len: 512}
	for time.now() < end {
		c.tcp.set_read_timeout(20 * time.millisecond)
		n := c.read_or_timeout(mut buf)
		if n == -1 {
			continue
		}
		if n <= 0 {
			return true
		}
		c.buffered << buf[..n]
	}
	return false
}

// read_or_timeout reads, and returns -1 for a timeout and -2 for an end.
fn (mut c Conn) read_or_timeout(mut buf []u8) int {
	return c.tcp.read(mut buf) or {
		if err.code() == net.err_timed_out_code {
			return -1
		}
		return -2
	}
}

fn (mut c Conn) write(data []u8) ! {
	mut sent := 0
	for sent < data.len {
		n := c.tcp.write(data[sent..])!
		sent += n
	}
}

fn (mut s Server) handle(mut tcp net.TcpConn) {
	mut conn := &Conn{
		tcp: tcp
	}
	defer {
		// A descriptor closed twice may close another socket that took
		// its number meanwhile, so only the one that untracks it closes
		// it.
		if s.untrack(tcp) {
			tcp.close() or {}
		}
	}
	for {
		mut req := read_request(mut conn) or { return }
		mut w := &ResponseWriter{
			conn:      conn
			head_only: req.method == 'HEAD'
		}
		s.handler(mut w, req)
		w.finish() or { return }
		if req.header_value('Connection').to_lower() == 'close' || w.close_after {
			return
		}
	}
}

fn read_request(mut conn Conn) !&Request {
	mut end := -1
	for {
		end = blank_line(conn.buffered)
		if end >= 0 {
			break
		}
		conn.fill()!
	}
	head := conn.buffered[..end].bytestr()
	conn.buffered = conn.buffered[end + 4..].clone()
	lines := head.split('\r\n')
	parts := lines[0].split(' ')
	if parts.len < 3 {
		return error('bad request line')
	}
	mut header := map[string][]string{}
	for line in lines[1..] {
		colon := line.index(':') or { continue }
		key := canonical(line[..colon].trim_space())
		mut list := header[key] or { []string{} }
		list << line[colon + 1..].trim_space()
		header[key] = list
	}
	mut body := []u8{}
	te := (header['Transfer-Encoding'] or { []string{} }).join(',').to_lower()
	if te.contains('chunked') {
		for {
			line := read_line(mut conn)!
			size := int((line.all_before(';').trim_space()).parse_uint(16, 63)!)
			if size == 0 {
				for {
					if read_line(mut conn)! == '' {
						break
					}
				}
				break
			}
			for conn.buffered.len < size + 2 {
				conn.fill()!
			}
			body << conn.buffered[..size]
			conn.buffered = conn.buffered[size + 2..].clone()
		}
	} else if lengths := header['Content-Length'] {
		length := lengths[0].int()
		for conn.buffered.len < length {
			conn.fill()!
		}
		body = conn.buffered[..length].clone()
		conn.buffered = conn.buffered[length..].clone()
	}
	uri := parts[1]
	path, query := if i := uri.index('?') { uri[..i], uri[i + 1..] } else { uri, '' }
	return &Request{
		method: parts[0]
		uri:    uri
		path:   path
		query:  query
		header: header
		body:   body
		conn:   conn
	}
}

fn read_line(mut conn Conn) !string {
	for {
		i := conn.buffered.index(`\n`)
		if i >= 0 {
			line := conn.buffered[..i].bytestr().trim_right('\r')
			conn.buffered = conn.buffered[i + 1..].clone()
			return line
		}
		conn.fill()!
	}
	return ''
}

fn blank_line(data []u8) int {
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

fn canonical(name string) string {
	mut out := []u8{len: name.len}
	mut upper := true
	for i, c in name.bytes() {
		mut b := c
		if upper && b >= `a` && b <= `z` {
			b -= 32
		} else if !upper && b >= `A` && b <= `Z` {
			b += 32
		}
		out[i] = b
		upper = b == `-`
	}
	return out.bytestr()
}

// ResponseWriter writes a handler's answer: buffered and sent when the
// handler returns, or streamed chunk by chunk after flush.
@[heap]
pub struct ResponseWriter {
mut:
	conn        &Conn
	header      map[string][]string
	status      int
	body        []u8
	streaming   bool
	sent_head   bool
	close_after bool
	head_only   bool
}

// set_header sets a response header.
pub fn (mut w ResponseWriter) set_header(name string, value string) {
	w.header[canonical(name)] = [value]
}

// write_header sets the status.
pub fn (mut w ResponseWriter) write_header(status int) {
	if w.status == 0 {
		w.status = status
	}
}

// write adds to the body; after flush it's sent at once.
pub fn (mut w ResponseWriter) write(data []u8) {
	if w.streaming {
		if data.len > 0 {
			w.conn.write('${data.len:x}\r\n'.bytes()) or { return }
			w.conn.write(data) or { return }
			w.conn.write('\r\n'.bytes()) or { return }
		}
		return
	}
	w.body << data
}

// write_string adds text to the body.
pub fn (mut w ResponseWriter) write_string(text string) {
	w.write(text.bytes())
}

// flush sends the head and what's written so far, and streams the rest.
pub fn (mut w ResponseWriter) flush() {
	if !w.streaming {
		w.streaming = true
		w.header['Transfer-Encoding'] = ['chunked']
		w.header.delete('Content-Length')
		w.send_head() or { return }
		pending := w.body.clone()
		w.body = []u8{}
		w.write(pending)
	}
}

// close_connection makes the server close the connection after this
// response.
pub fn (mut w ResponseWriter) close_connection() {
	w.close_after = true
}

fn (mut w ResponseWriter) send_head() ! {
	if w.sent_head {
		return
	}
	w.sent_head = true
	status := if w.status == 0 { 200 } else { w.status }
	mut head := strings.new_builder(256)
	head.write_string('HTTP/1.1 ${status} ${reason(status)}\r\n')
	mut keys := w.header.keys()
	keys.sort()
	for k in keys {
		for v in w.header[k] or { []string{} } {
			head.write_string('${k}: ${v}\r\n')
		}
	}
	if w.close_after {
		head.write_string('Connection: close\r\n')
	}
	head.write_string('\r\n')
	w.conn.write(head.str().bytes())!
}

fn (mut w ResponseWriter) finish() ! {
	if w.streaming {
		w.conn.write('0\r\n\r\n'.bytes())!
		return
	}
	status := if w.status == 0 { 200 } else { w.status }
	if status != 204 && status != 304 {
		w.header['Content-Length'] = [w.body.len.str()]
	}
	w.send_head()!
	if w.body.len > 0 && !w.head_only {
		w.conn.write(w.body)!
	}
}

fn reason(status int) string {
	return match status {
		200 { 'OK' }
		201 { 'Created' }
		204 { 'No Content' }
		301 { 'Moved Permanently' }
		302 { 'Found' }
		303 { 'See Other' }
		307 { 'Temporary Redirect' }
		308 { 'Permanent Redirect' }
		400 { 'Bad Request' }
		401 { 'Unauthorized' }
		403 { 'Forbidden' }
		404 { 'Not Found' }
		422 { 'Unprocessable Entity' }
		429 { 'Too Many Requests' }
		500 { 'Internal Server Error' }
		503 { 'Service Unavailable' }
		else { 'Status' }
	}
}
