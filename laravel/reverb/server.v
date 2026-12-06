// Module reverb is a Reverb server, which speaks the Pusher protocol that
// Laravel Echo and pusher-js connect with, after the Go port's
// internal/reverb.
//
// The server keeps its connections and channels in memory, in one
// process. Browsers connect to /app/{key}, and applications publish
// events through the signed HTTP API under /apps/{id}, as they do with
// any Reverb server.
//
// Each connection has a thread that reads it and, while messages wait, one
// that writes them; the Go port also writes on a small pool of goroutines
// to connections that take writes without blocking. TLS uses net.mbedtls,
// whose connections can't read and write at once, so a TLS connection's
// reads hold it a few milliseconds at a time. The types have names of
// their own, such as Incoming and ChannelState, since V 0.5 confuses
// types that share a name with another module's.
module reverb

import context
import net.urllib
import sync
import time
import laravel.config

// close_timeout is how long connections may take to close once the server
// stops.
const close_timeout = 5 * time.second

// log_capacity is how many activities may wait to be printed before the
// server drops new ones.
const log_capacity = 1024

// header_timeout is how long a request may take to send its headers.
const header_timeout = 10 * time.second

// max_header_bytes limits a request's line and headers.
const max_header_bytes = 1 << 20

// serve serves the applications in settings on listener until ctx is
// done. It then sends every connection a close frame and waits a few
// seconds for them to close.
pub fn serve(ctx context.Context, mut listener Acceptor, settings config.Reverb, log ActivityLog) ! {
	mut s := new_server(settings, log)
	spawn accept_loop(mut s, mut listener)
	mut cx := ctx
	done := cx.done()
	mut failure := ''
	select {
		message := <-s.failed {
			failure = message
		}
		_ := <-done {}
	}
	s.stop_accepting()
	closed := s.open.stop()
	if failure != '' {
		listener.close()
		return error(failure)
	}
	select {
		_ := <-closed {}
		close_timeout {}
	}
	s.wait_accepting()
	listener.close()
}

fn accept_loop(mut s Server, mut listener Acceptor) {
	defer {
		s.accepting.done()
	}
	for !s.is_stopping() {
		stream := listener.accept(100 * time.millisecond) or {
			if is_timeout(err) {
				continue
			}
			if s.is_stopping() {
				return
			}
			s.failed <- err.msg()
			return
		}
		spawn handle_stream(mut s, stream)
	}
}

fn handle_stream(mut s Server, stream Stream) {
	s.handle(stream)
}

// Server holds the state that every request and connection shares.
@[heap]
struct Server {
	prefix           string
	max_request_size i64
mut:
	apps      []&AppState
	open      &Tracker = &Tracker{}
	failed    chan string = chan string{cap: 1}
	mu        &sync.Mutex     = sync.new_mutex()
	stopping  bool
	accepting &sync.WaitGroup = sync.new_waitgroup()
}

fn new_server(settings config.Reverb, log ActivityLog) &Server {
	mut prefix := settings.path.trim('/')
	if prefix != '' {
		prefix = '/' + prefix
	}
	mut s := &Server{
		prefix:           prefix
		max_request_size: settings.max_request_size
	}
	sequence := &Counter{}
	for app in settings.apps {
		s.apps << new_app(app, log, sequence)
	}
	s.accepting.add(1)
	return s
}

fn (mut s Server) is_stopping() bool {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	return s.stopping
}

fn (mut s Server) stop_accepting() {
	s.mu.lock()
	s.stopping = true
	s.mu.unlock()
}

fn (mut s Server) wait_accepting() {
	s.accepting.wait()
}

fn (s &Server) by_key(key string) ?&AppState {
	for a in s.apps {
		if a.settings.key == key {
			return a
		}
	}
	return none
}

fn (s &Server) by_id(id string) ?&AppState {
	for a in s.apps {
		if a.settings.id == id {
			return a
		}
	}
	return none
}

// handle reads one request from stream and answers it, or upgrades it to
// a WebSocket.
fn (mut s Server) handle(stream Stream) {
	mut r := &Buffered{
		stream: stream
	}
	mut st := stream
	st.set_read_deadline(time.now().add(header_timeout))
	mut req := read_request(mut r) or {
		if err.code() == 431 {
			write_answer(mut st, text_error(431, 'Request Header Fields Too Large'))
		} else if err.code() == 400 {
			write_answer(mut st, text_error(400, 'Bad Request'))
		}
		st.close()
		return
	}
	segments, ok := s.route_segments(req.path)
	if !ok {
		write_answer(mut st, not_found())
		st.close()
		return
	}
	method := if req.method == 'HEAD' { 'GET' } else { req.method }
	match segments.len {
		1 {
			if segments[0] == 'up' {
				s.answer(mut st, method, 'GET', fn (mut _ Server, mut _ HttpRequest) Answer {
					return json_answer(200, '{"health":"OK"}')
				}, mut req)
				return
			}
		}
		2 {
			if segments[0] == 'app' {
				if method != 'GET' {
					write_answer(mut st, method_not_allowed('GET, HEAD'))
					st.close()
					return
				}
				req.values['key'] = segments[1]
				s.connect(mut req, mut r)
				return
			}
		}
		3 {
			if segments[0] == 'apps' {
				req.values['app'] = segments[1]
				match segments[2] {
					'events' {
						s.signed(mut st, method, 'POST', events, mut req, mut r)
						return
					}
					'batch_events' {
						s.signed(mut st, method, 'POST', batch_events, mut req, mut r)
						return
					}
					'connections' {
						s.signed(mut st, method, 'GET', connections, mut req, mut r)
						return
					}
					'channels' {
						s.signed(mut st, method, 'GET', list_channels, mut req, mut r)
						return
					}
					else {}
				}
			}
		}
		4 {
			if segments[0] == 'apps' && segments[2] == 'channels' {
				req.values['app'] = segments[1]
				req.values['channel'] = segments[3]
				s.signed(mut st, method, 'GET', channel_details, mut req, mut r)
				return
			}
		}
		5 {
			if segments[0] == 'apps' && segments[2] == 'channels' && segments[4] == 'users' {
				req.values['app'] = segments[1]
				req.values['channel'] = segments[3]
				s.signed(mut st, method, 'GET', channel_users, mut req, mut r)
				return
			}
			if segments[0] == 'apps' && segments[2] == 'users'
				&& segments[4] == 'terminate_connections' {
				req.values['app'] = segments[1]
				req.values['user'] = segments[3]
				s.signed(mut st, method, 'POST', terminate_user, mut req, mut r)
				return
			}
		}
		else {}
	}
	write_answer(mut st, not_found())
	st.close()
}

// route_segments returns the path's segments after the server's prefix,
// or false when the path isn't under it.
fn (s &Server) route_segments(path string) ([]string, bool) {
	if !path.starts_with(s.prefix + '/') {
		return []string{}, false
	}
	rest := path[s.prefix.len + 1..]
	if rest == '' {
		return []string{}, false
	}
	segments := rest.split('/')
	for segment in segments {
		if segment == '' {
			return []string{}, false
		}
	}
	return segments, true
}

fn (mut s Server) answer(mut st Stream, method string, want string, handle fn (mut s Server, mut req HttpRequest) Answer, mut req HttpRequest) {
	if method != want {
		write_answer(mut st, method_not_allowed(if want == 'GET' { 'GET, HEAD' } else { want }))
	} else {
		write_answer(mut st, handle(mut s, mut req))
	}
	st.close()
}

// signed verifies each request's signature before handle answers it. The
// signature covers the path without the server's prefix, which is how
// the application's broadcaster signs it.
fn (mut s Server) signed(mut st Stream, method string, want string, handle fn (mut r SignedRequest) Answer, mut req HttpRequest, mut r Buffered) {
	defer {
		st.close()
	}
	if method != want {
		write_answer(mut st, method_not_allowed(if want == 'GET' { 'GET, HEAD' } else { want }))
		return
	}
	id := req.values['app'] or { '' }
	app := s.by_id(id) or {
		write_answer(mut st, text_error(404, 'No matching application for ID [${id}].'))
		return
	}
	body := read_body(mut r, req, s.max_request_size) or {
		if err.code() == 413 {
			write_answer(mut st, text_error(413, 'The request body is too large.'))
		} else {
			write_answer(mut st, text_error(400, "The request body couldn't be read."))
		}
		return
	}
	// A malformed pair doesn't stop the others being read, and the
	// signature then decides.
	query := parse_query(req.raw_query)
	path := req.raw_path.trim_string_left(s.prefix)
	if !verify(app.settings.secret, req.method, path, query, body, time.now().unix()) {
		write_answer(mut st, text_error(401, 'Authentication signature invalid.'))
		return
	}
	mut signed := SignedRequest{
		app:   app
		req:   req
		query: query
		body:  body
	}
	write_answer(mut st, handle(mut signed))
}

// connect answers GET /app/{key} by upgrading the request to a WebSocket
// for the application with that key.
fn (mut s Server) connect(mut req HttpRequest, mut r Buffered) {
	mut st := r.stream
	accept, refusal := handshake(req)
	if answer := refusal {
		write_answer(mut st, answer)
		st.close()
		return
	}
	mut out := &Outbox{}
	mut c := &WsConnection{
		stream: st
		out:    out
	}
	out.conn = c
	if !s.open.add(out) {
		st.close()
		return
	}
	defer {
		s.open.done(out)
	}
	// The handshake's answer goes out with the first messages.
	out.send(accept.bytes())

	mut failure := PusherError.unknown_application
	mut found := &AppState(unsafe { nil })
	if a := s.by_key(req.values['key'] or { '' }) {
		found = a
		failure = .origin_not_allowed
		if allows(a.settings.allowed_origins, req.header('Origin')) {
			mut app := unsafe { a }
			if session := app.open(mut out) {
				c.session = session
				failure = .none_
			} else {
				failure = .over_connection_quota
			}
		}
	}
	if failure != .none_ {
		// Tell the browser why the server won't serve it, then close.
		out.send(failure.frame())
		out.close()
		c.wait_written()
		return
	}
	c.interval = found.settings.ping_interval
	c.active = time.now()
	r.peer = Peer(c)
	c.frames = FrameReader{
		r:     r
		limit: found.settings.max_message_size
	}
	if limit := found.settings.rate_limit {
		c.rate = Window{
			limit: limit
		}
	}
	c.read()
}

// Tracker holds the open connections' outboxes, so the server can close
// them and wait for them when it stops.
@[heap]
struct Tracker {
mut:
	mu       &sync.Mutex = sync.new_mutex()
	open     []&Outbox
	stopping bool
	closed   chan bool = chan bool{}
}

// add tracks a new connection's outbox. It's false once the server is
// stopping.
fn (mut t Tracker) add(out &Outbox) bool {
	t.mu.lock()
	defer {
		t.mu.unlock()
	}
	if t.stopping {
		return false
	}
	t.open << out
	return true
}

fn (mut t Tracker) done(out &Outbox) {
	t.mu.lock()
	defer {
		t.mu.unlock()
	}
	for i, o in t.open {
		if voidptr(o) == voidptr(out) {
			t.open.delete(i)
			break
		}
	}
	if t.stopping && t.open.len == 0 && !t.closed.closed {
		t.closed.close()
	}
}

// stop asks every connection to close, and returns a channel that's
// closed once they all have.
fn (mut t Tracker) stop() chan bool {
	t.mu.lock()
	defer {
		t.mu.unlock()
	}
	if !t.stopping {
		t.stopping = true
		if t.open.len == 0 {
			t.closed.close()
		}
		for o in t.open {
			mut out := unsafe { o }
			out.close()
		}
	}
	return t.closed
}

// ActivityLog reports what happens on the server's connections, when the
// reverb:start command's --debug flag asks for it. The zero ActivityLog reports
// nothing.
pub struct ActivityLog {
	enabled    bool
	activities chan Activity
}

// new_log returns an ActivityLog and the channel it reports activities on. When
// the channel's reader falls behind, the ActivityLog drops new activities rather
// than slow the server down.
pub fn new_log() (ActivityLog, chan Activity) {
	activities := chan Activity{cap: log_capacity}
	return ActivityLog{
		enabled:    true
		activities: activities
	}, activities
}

fn (l ActivityLog) record(a Activity) {
	if !l.enabled {
		return
	}
	ch := l.activities
	select {
		ch <- a {}
		else {}
	}
}

enum ActivityKind {
	opened
	closed
	subscribed
	unsubscribed
	whispered
	published
	failed
}

// Activity is something that happened on the server.
pub struct Activity {
	kind       ActivityKind
	socket     string
	channel    string
	event      string
	recipients int
	err        PusherError
}

// failed reports whether the activity is an error the server sent a
// connection.
pub fn (a Activity) failed() bool {
	return a.kind == .failed
}

pub fn (a Activity) str() string {
	count := if a.recipients == 1 { '1 connection' } else { '${a.recipients} connections' }
	return match a.kind {
		.opened { 'Connection `${a.socket}` opened.' }
		.closed { 'Connection `${a.socket}` closed.' }
		.subscribed { 'Connection `${a.socket}` subscribed to `${a.channel}`.' }
		.unsubscribed { 'Connection `${a.socket}` unsubscribed from `${a.channel}`.' }
		.whispered { 'Connection `${a.socket}` sent `${a.event}` on `${a.channel}` to ${count}.' }
		.published { 'Event `${a.event}` published on `${a.channel}` to ${count}.' }
		.failed { 'Connection `${a.socket}` received error ${a.err.code()}: ${a.err.message()}' }
	}
}

// HttpRequest is one HTTP request: its line, headers and, once read, its
// body.
struct HttpRequest {
mut:
	method    string
	raw_path  string
	path      string
	raw_query string
	headers   [][]string
	values    map[string]string
}

// header returns the first value of the header name, in any case.
fn (r &HttpRequest) header(name string) string {
	for h in r.headers {
		if h[0].to_lower() == name.to_lower() {
			return h[1]
		}
	}
	return ''
}

// has_token reports whether the comma-separated header name lists token,
// in any case.
fn (r &HttpRequest) has_token(name string, token string) bool {
	for h in r.headers {
		if h[0].to_lower() != name.to_lower() {
			continue
		}
		for item in h[1].split(',') {
			if item.trim_space().to_lower() == token.to_lower() {
				return true
			}
		}
	}
	return false
}

// read_request reads a request's line and headers from r. Its error has
// the code 431 for headers that are too large, and 400 for a malformed
// request.
fn read_request(mut r Buffered) !HttpRequest {
	mut end := -1
	for {
		text := r.buf[r.start..r.end].bytestr()
		end = text.index('\r\n\r\n') or { -1 }
		if end >= 0 {
			break
		}
		if r.buffered() > max_header_bytes {
			return error_with_code('headers too large', 431)
		}
		r.fill()!
	}
	head := r.buf[r.start..r.start + end].bytestr()
	r.start += end + 4
	lines := head.split('\r\n')
	parts := lines[0].split(' ')
	if parts.len != 3 || !parts[2].starts_with('HTTP/1.') {
		return error_with_code('malformed request line', 400)
	}
	mut req := HttpRequest{
		method: parts[0]
	}
	target := parts[1]
	req.raw_path = target.all_before('?')
	if target.contains('?') {
		req.raw_query = target.all_after('?')
	}
	req.path = urllib.path_unescape(req.raw_path) or {
		return error_with_code('malformed path', 400)
	}
	for line in lines[1..] {
		if !line.contains(':') {
			return error_with_code('malformed header', 400)
		}
		req.headers << [line.all_before(':').trim_space(), line.all_after(':').trim_space()]
	}
	return req
}

// read_body reads the request's body, of at most limit bytes. Its error
// has the code 413 for a body over the limit.
fn read_body(mut r Buffered, req &HttpRequest, limit i64) ![]u8 {
	if req.header('Transfer-Encoding').to_lower().contains('chunked') {
		mut body := []u8{}
		for {
			line := read_line(mut r)!
			size := line.all_before(';').trim_space().parse_int(16, 64) or {
				return error('malformed chunk')
			}
			if size == 0 {
				for {
					if read_line(mut r)! == '' {
						break
					}
				}
				return body
			}
			if i64(body.len) + size > limit {
				return error_with_code('too large', 413)
			}
			body << r.take(int(size))!
			read_line(mut r)!
		}
	}
	length_text := req.header('Content-Length')
	if length_text == '' {
		return []u8{}
	}
	length := length_text.parse_int(10, 64) or { return error('malformed length') }
	if length < 0 {
		return error('malformed length')
	}
	if length > limit {
		return error_with_code('too large', 413)
	}
	return r.take(int(length))!
}

fn read_line(mut r Buffered) !string {
	for {
		text := r.buf[r.start..r.end].bytestr()
		if i := text.index('\r\n') {
			r.start += i + 2
			return text[..i]
		}
		if r.buffered() > max_header_bytes {
			return error('line too long')
		}
		r.fill()!
	}
	return ''
}

// parse_query reads a query string, skipping the pairs that don't decode.
fn parse_query(raw string) map[string][]string {
	mut values := map[string][]string{}
	for pair in raw.split('&') {
		if pair == '' {
			continue
		}
		key := urllib.query_unescape(pair.all_before('=')) or { continue }
		value := if pair.contains('=') {
			urllib.query_unescape(pair.all_after('=')) or { continue }
		} else {
			''
		}
		mut list := values[key] or { []string{} }
		list << value
		values[key] = list
	}
	return values
}

fn query_get(query map[string][]string, key string) string {
	list := query[key] or { return '' }
	return if list.len > 0 { list[0] } else { '' }
}

// Answer is an HTTP response.
struct Answer {
	status int
mut:
	headers [][]string
	body    string
}

// text_error answers with a plain text message, as Go's http.Error does.
fn text_error(status int, message string) Answer {
	return Answer{
		status:  status
		headers: [['Content-Type', 'text/plain; charset=utf-8'],
			['X-Content-Type-Options', 'nosniff']]
		body:    message + '\n'
	}
}

fn json_answer(status int, body string) Answer {
	return Answer{
		status:  status
		headers: [['Content-Type', 'application/json']]
		body:    body
	}
}

fn not_found() Answer {
	return text_error(404, '404 page not found')
}

fn method_not_allowed(allow string) Answer {
	mut answer := text_error(405, 'Method Not Allowed')
	answer.headers << ['Allow', allow]
	return answer
}

fn reason(status int) string {
	return match status {
		200 { 'OK' }
		400 { 'Bad Request' }
		401 { 'Unauthorized' }
		404 { 'Not Found' }
		405 { 'Method Not Allowed' }
		413 { 'Request Entity Too Large' }
		422 { 'Unprocessable Entity' }
		426 { 'Upgrade Required' }
		431 { 'Request Header Fields Too Large' }
		else { 'Status' }
	}
}

fn write_answer(mut st Stream, answer Answer) {
	mut text := 'HTTP/1.1 ${answer.status} ${reason(answer.status)}\r\n'
	for h in answer.headers {
		text += '${h[0]}: ${h[1]}\r\n'
	}
	text += 'Content-Length: ${answer.body.len}\r\nConnection: close\r\n\r\n' + answer.body
	st.set_write_deadline(time.now().add(write_timeout))
	st.write(text.bytes()) or {}
}
