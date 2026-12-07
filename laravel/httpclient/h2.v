module httpclient

import encoding.base64
import io
import net.http
import net
import net.ssl
import strconv
import sync
import time

// HTTP/2, as Go's transport speaks it over a TLS connection whose
// handshake chose h2 (net/http's bundled x/net/http2 client): the requests
// to a host share one connection as streams. Frames and HPACK come from
// V's net.http.

// Go's client settings: no push, a 4 MiB stream window, 1 MiB frames and
// a 10 MiB header list, then a 1 GiB connection window.
const h2_stream_recv_window = u32(4 << 20)
const h2_conn_recv_window = u32(1 << 30)
const h2_max_read_frame = u32(1 << 20)
const h2_max_header_list = u32(10 << 20)
const h2_initial_window = i64(65535)
const h2_max_window = i64(0x7fffffff)
const h2_inflow_min_refresh = i64(4 << 10)
const h2_default_user_agent = 'Go-http-client/2.0'

// H2 error codes (RFC 9113 section 7).
const h2_no_error = u32(0x0)
const h2_protocol_error = u32(0x1)
const h2_flow_control_error = u32(0x3)
const h2_refused_stream = u32(0x7)
const h2_cancel = u32(0x8)
const h2_compression_error = u32(0x9)

// h2_code_name is an error code as Go's http2.ErrCode prints it.
fn h2_code_name(code u32) string {
	return match code {
		0x0 { 'NO_ERROR' }
		0x1 { 'PROTOCOL_ERROR' }
		0x2 { 'INTERNAL_ERROR' }
		0x3 { 'FLOW_CONTROL_ERROR' }
		0x4 { 'SETTINGS_TIMEOUT' }
		0x5 { 'STREAM_CLOSED' }
		0x6 { 'FRAME_SIZE_ERROR' }
		0x7 { 'REFUSED_STREAM' }
		0x8 { 'CANCEL' }
		0x9 { 'COMPRESSION_ERROR' }
		0xa { 'CONNECT_ERROR' }
		0xb { 'ENHANCE_YOUR_CALM' }
		0xc { 'INADEQUATE_SECURITY' }
		0xd { 'HTTP_1_1_REQUIRED' }
		else { 'unknown error code 0x${code:x}' }
	}
}

// H2StreamError is a failed stream, as Go's http2.StreamError.
pub struct H2StreamError {
	Error
pub:
	stream_id u32
	code      u32
	cause     string
}

pub fn (e H2StreamError) msg() string {
	if e.cause != '' {
		return 'stream error: stream ID ${e.stream_id}; ${h2_code_name(e.code)}; ${e.cause}'
	}
	return 'stream error: stream ID ${e.stream_id}; ${h2_code_name(e.code)}'
}

// H2ConnError is a failed connection, as Go's http2.ConnectionError.
pub struct H2ConnError {
	Error
pub:
	code u32
}

pub fn (e H2ConnError) msg() string {
	return 'connection error: ${h2_code_name(e.code)}'
}

// H2GoAwayError is a connection the server closed after a GOAWAY, as
// Go's http2.GoAwayError.
pub struct H2GoAwayError {
	Error
pub:
	last_stream_id u32
	code           u32
	debug          string
}

pub fn (e H2GoAwayError) msg() string {
	return 'http2: server sent GOAWAY and closed the connection; LastStreamID=${e.last_stream_id}, ErrCode=${h2_code_name(e.code)}, debug=${quote(e.debug)}'
}

// H2Retry is a request the server never processed, which Go's transport
// sends again on a new connection.
struct H2Retry {
	Error
	cause IError
}

fn (e H2Retry) msg() string {
	return e.cause.msg()
}

// Inflow is a receive window, as Go's http2.inflow: what the peer may still
// send, and what was read but not yet given back.
struct Inflow {
mut:
	avail  i64
	unsent i64
}

// add gives back n bytes read, returning the window update to send: none
// until at least 4 KiB is owed, unless the window ran dry.
fn (mut f Inflow) add(n int) i64 {
	unsent := f.unsent + i64(n)
	f.unsent = unsent
	if f.unsent < h2_inflow_min_refresh && f.unsent < f.avail {
		return 0
	}
	f.avail += f.unsent
	f.unsent = 0
	return unsent
}

fn (mut f Inflow) take(n i64) bool {
	if n > f.avail {
		return false
	}
	f.avail -= n
	return true
}


// Go's client allows 100 streams until the server's first SETTINGS, then
// 1000 unless the server names a limit.
const h2_initial_max_streams = u32(100)
const h2_default_max_streams = u32(1000)
// h2_poll is how often the reader looks up from an idle connection.
const h2_poll = 50 * time.millisecond
// h2_write_stall is how long a write may wait for the server to take it.
const h2_write_stall = 30 * time.second
const h2_read_chunk = 64 * 1024

const h2_err_unusable = 'http2: client conn not usable'
const h2_err_got_goaway = "http2: Transport received Server's graceful shutdown GOAWAY"
const h2_err_closed_body = 'http2: response body closed'
const h2_err_body_too_long = 'http2: request body larger than specified content length'

// H2Session is an HTTP/2 connection shared by the requests to one host,
// as Go's http2.ClientConn: each request is a stream, and a reader thread
// hands the frames that arrive to them.
@[heap]
struct H2Session {
	key string
mut:
	pool &Pool        = unsafe { nil }
	conn &Conn        = unsafe { nil }
	tls  &ssl.SSLConn = unsafe { nil }
	// mu guards the session's state and its streams'; wmu orders frame
	// writes and the HPACK encoder; io_mu takes turns at the TLS
	// connection, which can't read and write at once, and io_admission
	// lets a waiting writer in before the reader's next read.
	mu           &sync.Mutex = sync.new_mutex()
	wmu          &sync.Mutex = sync.new_mutex()
	io_mu        &sync.Mutex = sync.new_mutex()
	io_admission &sync.Mutex = sync.new_mutex()
	// io_closed, under io_mu, marks the connection closed.
	io_closed bool
	// Under wmu.
	encoder http.H2HpackEncoder
	werr    ?IError
	// The reader's own.
	decoder      http.H2HpackDecoder
	rbuf         []u8
	got_settings bool
	// Under mu.
	next_id              u32 = 1
	want_settings_ack    bool
	seen_settings        bool
	max_frame_size       u32 = 16384
	initial_window       i64 = h2_initial_window
	peer_max_header_list u64 = max_u64
	max_streams          u32 = h2_initial_max_streams
	send_window          i64 = h2_initial_window
	inflow               Inflow
	streams              map[u32]&H2Stream
	reserved             int
	goaway               bool
	goaway_last          u32
	goaway_code          u32
	goaway_debug         string
	do_not_reuse         bool
	closed               bool
	closing              bool
	reused               bool
	last_active          time.Time
}

// H2Stream is one request on a session.
@[heap]
struct H2Stream {
	id             u32
	is_head        bool
	requested_gzip bool
mut:
	notify chan bool = chan bool{cap: 1}
	// Under the session's mu.
	send_window      i64
	inflow           Inflow
	past_headers     bool
	got_response     bool
	status           int
	header           Header
	ended_at_headers bool
	chunks           [][]u8
	peer_closed      bool
	err              ?IError
	sent_headers     bool
	sent_end         bool
	body_writing     bool
	body_aborted     bool
	reset            bool
	forgotten        bool
}

// wake tells the stream's waiter that something changed.
fn (mut st H2Stream) wake() {
	select {
		st.notify <- true {}
		else {}
	}
}

fn (st &H2Stream) buffered() int {
	mut n := 0
	for c in st.chunks {
		n += c.len
	}
	return n
}

// wait_change waits for the stream to change, or a moment, then checks
// the watch.
fn (mut st H2Stream) wait_change(mut watch Watch) ! {
	select {
		_ := <-st.notify {}
		h2_poll {}
	}
	watch.check()!
}

// h2_session returns a shared HTTP/2 connection to the host that can take
// another request, reserving a stream on it.
fn (mut p Pool) h2_session(key string) &H2Session {
	p.mu.lock()
	defer {
		p.mu.unlock()
	}
	mut list := p.h2[key] or { return unsafe { nil } }
	for mut session in list {
		session.mu.lock()
		if session.can_take_new_request() {
			session.reserved++
			session.reused = true
			session.mu.unlock()
			return session
		}
		session.mu.unlock()
	}
	return unsafe { nil }
}

// add_h2 starts an HTTP/2 session on a connection whose handshake chose
// h2. When another request has meanwhile made one that can take this
// request, the new connection closes and that one serves, as Go's
// addConnIfNeeded does.
fn (mut p Pool) add_h2(mut conn Conn, key string) !&H2Session {
	if existing := p.h2_session_or_none(key) {
		conn.close()
		return existing
	}
	mut s := &H2Session{
		key:         key
		pool:        p
		conn:        conn
		tls:         conn.tls
		last_active: time.now()
		inflow:      Inflow{
			avail: i64(h2_conn_recv_window) + h2_initial_window
		}
		reserved:    1
	}
	s.start() or {
		conn.close()
		return err
	}
	p.mu.lock()
	mut list := p.h2[key] or { []&H2Session{} }
	list << s
	p.h2[key] = list
	p.mu.unlock()
	spawn s.read_loop()
	return s
}

fn (mut p Pool) h2_session_or_none(key string) ?&H2Session {
	s := p.h2_session(key)
	if isnil(s) {
		return none
	}
	return s
}

fn (mut p Pool) forget_h2(s &H2Session) {
	p.mu.lock()
	list := p.h2[s.key] or { []&H2Session{} }
	p.h2[s.key] = list.filter(voidptr(it) != voidptr(s))
	p.mu.unlock()
}

// can_take_new_request is Go's canTakeNewRequestLocked; mu is held.
fn (s &H2Session) can_take_new_request() bool {
	if s.goaway || s.closed || s.closing || s.do_not_reuse || s.werr != none {
		return false
	}
	if s.streams.len == 0 && s.reserved == 0 && time.now() - s.last_active > idle_conn_timeout {
		return false
	}
	return u64(s.streams.len) + u64(s.reserved) < u64(s.max_streams)
		&& s.next_id < 0x7fffffff
}

// start sends the client preface and settings, as Go's newClientConn.
fn (mut s H2Session) start() ! {
	mut out := http.h2_client_preface.bytes()
	out << http.H2Frame(http.H2SettingsFrame{
		settings: [
			http.H2Setting{http.h2_settings_enable_push, 0},
			http.H2Setting{http.h2_settings_initial_window_size, h2_stream_recv_window},
			http.H2Setting{http.h2_settings_max_frame_size, h2_max_read_frame},
			http.H2Setting{http.h2_settings_max_header_list_size, h2_max_header_list},
		]
	}).encode()
	out << http.H2Frame(http.H2WindowUpdateFrame{
		stream_id:             0
		window_size_increment: h2_conn_recv_window
	}).encode()
	s.want_settings_ack = true
	s.wmu.lock()
	defer {
		s.wmu.unlock()
	}
	s.write_bytes(out)!
}

fn (mut s H2Session) lock_io() {
	s.io_admission.lock()
	s.io_mu.lock()
	s.io_admission.unlock()
}

// write_bytes writes to the connection; wmu is held. A failed write ends
// the session for new requests.
fn (mut s H2Session) write_bytes(data []u8) ! {
	if e := s.werr {
		return e
	}
	s.lock_io()
	if s.io_closed {
		s.io_mu.unlock()
		return error(h2_err_unusable)
	}
	s.tls.set_read_timeout(h2_write_stall)
	mut sent := 0
	for sent < data.len {
		n := s.tls.write(data[sent..]) or {
			s.tls.set_read_timeout(h2_poll)
			s.io_mu.unlock()
			s.werr = err
			s.mark_closing()
			return err
		}
		if n <= 0 {
			break
		}
		sent += n
	}
	s.tls.set_read_timeout(h2_poll)
	s.io_mu.unlock()
	if sent < data.len {
		e := error('the connection closed while a frame was being written')
		s.werr = e
		s.mark_closing()
		return e
	}
}

fn (mut s H2Session) mark_closing() {
	s.mu.lock()
	s.closing = true
	s.mu.unlock()
}

// write sends frames in order.
fn (mut s H2Session) write(frames ...http.H2Frame) ! {
	mut out := []u8{}
	for f in frames {
		out << f.encode()
	}
	s.wmu.lock()
	defer {
		s.wmu.unlock()
	}
	s.write_bytes(out)!
}

// --- The reader -------------------------------------------------------

// read_loop reads frames until the connection ends, as Go's readLoop,
// then fails what is left on it.
fn (mut s H2Session) read_loop() {
	mut failure := ?IError(none)
	for {
		frame := s.read_frame() or {
			failure = err
			break
		}
		if !s.got_settings {
			if frame !is http.H2SettingsFrame {
				failure = H2ConnError{
					code: h2_protocol_error
				}
				break
			}
			s.got_settings = true
		}
		s.handle(frame) or {
			failure = err
			break
		}
	}
	s.cleanup(failure)
}

// read_frame reads the next frame. While none arrives, it waits on the
// socket without holding the connection, and ends a session that is
// closing or has idled 90 seconds.
fn (mut s H2Session) read_frame() !http.H2Frame {
	for {
		if s.rbuf.len >= http.h2_frame_header_len {
			hdr := http.h2_parse_frame_header(s.rbuf)!
			if hdr.length > h2_max_read_frame {
				return error('http2: frame too large')
			}
			total := http.h2_frame_header_len + int(hdr.length)
			if s.rbuf.len >= total {
				frame := http.h2_parse_frame(hdr, s.rbuf[http.h2_frame_header_len..total]) or {
					return H2ConnError{
						code: h2_protocol_error
					}
				}
				s.rbuf = s.rbuf[total..].clone()
				return frame
			}
		}
		// A buffer bigger than a TLS record leaves nothing decrypted
		// behind, so the socket says truly when more has come.
		s.tls.wait_for_read(h2_poll) or {
			if is_timeout(err) {
				s.mu.lock()
				idle := s.streams.len == 0 && s.reserved == 0
					&& time.now() - s.last_active > idle_conn_timeout
				stop := s.closing || idle
				if idle {
					s.closed = true
				}
				s.mu.unlock()
				if stop {
					return H2Stopped{}
				}
				continue
			}
			return err
		}
		mut buf := []u8{len: h2_read_chunk}
		s.lock_io()
		if s.io_closed {
			s.io_mu.unlock()
			return error(h2_err_unusable)
		}
		s.tls.set_read_timeout(h2_poll)
		n := s.tls.read(mut buf) or {
			s.io_mu.unlock()
			if is_timeout(err) {
				continue
			}
			return err
		}
		s.io_mu.unlock()
		if n <= 0 {
			return io.Eof{}
		}
		s.rbuf << buf[..n]
	}
	return error('unreachable')
}

fn is_timeout(err IError) bool {
	return err.code() == net.err_timed_out_code || err.code() == ssl_timeout
		|| err.msg().contains('timed out') || err.msg().contains('deadline exceeded')
}

// H2Stopped ends a reader whose session closes on purpose.
struct H2Stopped {
	Error
}

fn (e H2Stopped) msg() string {
	return h2_err_unusable
}

// cleanup ends the session, as Go's cleanup: streams not finished by the
// server fail with the connection's error.
fn (mut s H2Session) cleanup(failure ?IError) {
	given := failure or { IError(H2Stopped{}) }
	if given is H2ConnError {
		s.write(http.H2GoawayFrame{
			last_stream_id: 0
			error_code:     given.code
		}) or {}
	}
	mut err := given
	s.mu.lock()
	if s.goaway && given !is H2ConnError && given !is H2Stopped {
		err = H2GoAwayError{
			last_stream_id: s.goaway_last
			code:           s.goaway_code
			debug:          s.goaway_debug
		}
	} else if given is io.Eof {
		err = error('unexpected EOF')
	}
	s.closed = true
	for _, mut stream in s.streams {
		if !stream.peer_closed && stream.err == none {
			stream.err = err
		}
		stream.wake()
	}
	s.mu.unlock()
	s.pool.forget_h2(s)
	s.lock_io()
	s.io_closed = true
	s.conn.close()
	s.io_mu.unlock()
}

// handle handles one frame.
fn (mut s H2Session) handle(frame http.H2Frame) ! {
	match frame {
		http.H2HeadersFrame {
			mut block := frame.fragment.clone()
			mut ended := frame.end_headers
			for !ended {
				next := s.read_frame()!
				if next is http.H2ContinuationFrame && next.stream_id == frame.stream_id {
					block << next.fragment
					ended = next.end_headers
				} else {
					return H2ConnError{
						code: h2_protocol_error
					}
				}
			}
			// Every block is decoded, to keep the HPACK table in step.
			fields := s.decoder.decode(block) or {
				return H2ConnError{
					code: h2_compression_error
				}
			}
			s.on_headers(frame.stream_id, frame.end_stream, fields)!
		}
		http.H2ContinuationFrame {
			return H2ConnError{
				code: h2_protocol_error
			}
		}
		http.H2DataFrame {
			s.on_data(frame)!
		}
		http.H2SettingsFrame {
			s.on_settings(frame)!
		}
		http.H2WindowUpdateFrame {
			s.on_window_update(frame)!
		}
		http.H2PingFrame {
			if !frame.ack {
				s.write(http.H2PingFrame{
					ack:  true
					data: frame.data
				})!
			}
		}
		http.H2RstStreamFrame {
			s.mu.lock()
			mut st := s.streams[frame.stream_id] or {
				s.mu.unlock()
				return
			}
			if frame.error_code == h2_protocol_error {
				s.do_not_reuse = true
			}
			if st.err == none {
				st.err = H2StreamError{
					stream_id: st.id
					code:      frame.error_code
					cause:     'received from peer'
				}
			}
			st.wake()
			s.mu.unlock()
		}
		http.H2GoawayFrame {
			s.on_goaway(frame)
		}
		http.H2PushPromiseFrame {
			// Push was turned off in the settings.
			return H2ConnError{
				code: h2_protocol_error
			}
		}
		else {}
	}
}

// on_goaway is Go's setGoAway: streams the server never took are sent
// again elsewhere, except a connection's first when the server erred.
fn (mut s H2Session) on_goaway(f http.H2GoawayFrame) {
	s.mu.lock()
	old := s.goaway
	old_code := s.goaway_code
	s.goaway = true
	if s.goaway_debug == '' {
		s.goaway_debug = f.debug_data.bytestr()
	}
	s.goaway_code = if old && old_code != h2_no_error { old_code } else { f.error_code }
	s.goaway_last = f.last_stream_id
	for id, mut stream in s.streams {
		if id <= f.last_stream_id {
			continue
		}
		if stream.err == none {
			stream.err = if id == 1 && s.goaway_code != h2_no_error {
				error('http2: Transport received GOAWAY from server ErrCode:${h2_code_name(s.goaway_code)}')
			} else {
				H2Retry{
					cause: error(h2_err_got_goaway)
				}
			}
		}
		stream.wake()
	}
	if s.streams.len == 0 && s.reserved == 0 {
		s.closing = true
	}
	s.mu.unlock()
	s.pool.forget_h2(s)
}

// on_headers handles a header block, as Go's processHeaders and
// handleResponse.
fn (mut s H2Session) on_headers(id u32, end_stream bool, fields []http.H2HeaderField) ! {
	s.mu.lock()
	mut st := s.streams[id] or {
		// A response to a request given up on.
		s.mu.unlock()
		return
	}
	if st.err != none {
		s.mu.unlock()
		return
	}
	if st.peer_closed {
		s.mu.unlock()
		s.stream_error(mut st, H2StreamError{
			stream_id: id
			code:      h2_protocol_error
			cause:     'protocol error: headers after END_STREAM'
		})
		return
	}
	if cause := h2_check_fields(fields, !st.past_headers) {
		s.mu.unlock()
		s.stream_error(mut st, H2StreamError{
			stream_id: id
			code:      h2_protocol_error
			cause:     cause
		})
		return
	}
	if st.past_headers {
		// Trailers, which Go keeps apart from the header and the Go port
		// doesn't read.
		if !end_stream {
			s.mu.unlock()
			return H2ConnError{
				code: h2_protocol_error
			}
		}
		st.peer_closed = true
		st.wake()
		s.mu.unlock()
		s.maybe_forget(mut st)
		return
	}
	st.past_headers = true
	mut status := ''
	mut header := Header(map[string][]string{})
	for f in fields {
		if f.name == ':status' {
			status = f.value
		} else if !f.name.starts_with(':') {
			key := canonical_key(f.name)
			if key != 'Trailer' {
				header.add(key, f.value)
			}
		}
	}
	mut cause := ''
	mut code := 0
	if status == '' {
		cause = 'malformed response from server: missing status pseudo header'
	} else {
		code = strconv.atoi(status) or {
			cause = 'malformed response from server: malformed non-numeric status pseudo header'
			0
		}
	}
	if cause == '' && code >= 100 && code <= 199 {
		if end_stream {
			cause = '1xx informational response with END_STREAM flag'
		} else {
			st.past_headers = false
			s.mu.unlock()
			return
		}
	}
	if cause != '' {
		s.mu.unlock()
		s.stream_error(mut st, H2StreamError{
			stream_id: id
			code:      h2_protocol_error
			cause:     cause
		})
		return
	}
	st.status = code
	st.header = header
	st.got_response = true
	if end_stream {
		st.ended_at_headers = true
		st.peer_closed = true
	}
	st.wake()
	s.mu.unlock()
	if end_stream {
		s.maybe_forget(mut st)
	}
}

// stream_error fails a stream for something the server sent, and resets
// it, as Go's endStreamError and cleanup.
fn (mut s H2Session) stream_error(mut st H2Stream, e H2StreamError) {
	s.mu.lock()
	if st.err != none {
		s.mu.unlock()
		return
	}
	st.err = e
	send := !st.reset && st.sent_headers
	st.reset = true
	st.wake()
	s.mu.unlock()
	if send {
		s.write(http.H2RstStreamFrame{
			stream_id:  st.id
			error_code: e.code
		}) or {}
	}
	s.forget(mut st)
}

// on_data handles a DATA frame, as Go's processData.
fn (mut s H2Session) on_data(f http.H2DataFrame) ! {
	s.mu.lock()
	mut st := s.streams[f.stream_id] or {
		if f.stream_id >= s.next_id {
			// Data for a stream never opened.
			s.mu.unlock()
			return H2ConnError{
				code: h2_protocol_error
			}
		}
		// Data for a request given up on: give its window back.
		mut add := i64(0)
		if f.flow_size > 0 {
			ok := s.inflow.take(i64(f.flow_size))
			add = s.inflow.add(f.flow_size)
			if !ok {
				s.mu.unlock()
				return H2ConnError{
					code: h2_flow_control_error
				}
			}
		}
		s.mu.unlock()
		if add > 0 {
			s.write(http.H2WindowUpdateFrame{
				stream_id:             0
				window_size_increment: u32(add)
			})!
		}
		return
	}
	if st.err != none {
		// A failed stream still owes the connection its window.
		mut add := i64(0)
		if f.flow_size > 0 {
			s.inflow.take(i64(f.flow_size))
			add = s.inflow.add(f.flow_size)
		}
		s.mu.unlock()
		if add > 0 {
			s.write(http.H2WindowUpdateFrame{
				stream_id:             0
				window_size_increment: u32(add)
			})!
		}
		return
	}
	if st.peer_closed || !st.past_headers || (st.is_head && f.data.len > 0) {
		s.mu.unlock()
		s.stream_error(mut st, H2StreamError{
			stream_id: f.stream_id
			code:      h2_protocol_error
		})
		return
	}
	mut updates := []http.H2Frame{}
	if f.flow_size > 0 {
		if i64(f.flow_size) > s.inflow.avail || i64(f.flow_size) > st.inflow.avail {
			s.mu.unlock()
			return H2ConnError{
				code: h2_flow_control_error
			}
		}
		s.inflow.take(i64(f.flow_size))
		st.inflow.take(i64(f.flow_size))
		// Padding is given back now, as no read will.
		pad := f.flow_size - f.data.len
		if pad > 0 {
			conn_add := s.inflow.add(pad)
			stream_add := st.inflow.add(pad)
			if conn_add > 0 {
				updates << http.H2WindowUpdateFrame{
					stream_id:             0
					window_size_increment: u32(conn_add)
				}
			}
			if stream_add > 0 {
				updates << http.H2WindowUpdateFrame{
					stream_id:             st.id
					window_size_increment: u32(stream_add)
				}
			}
		}
		if f.data.len > 0 {
			st.chunks << f.data.clone()
		}
	}
	if f.end_stream {
		st.peer_closed = true
	}
	st.wake()
	s.mu.unlock()
	if updates.len > 0 {
		s.write(...updates)!
	}
	if f.end_stream {
		s.maybe_forget(mut st)
	}
}

// on_settings applies the server's settings, as Go's processSettings.
fn (mut s H2Session) on_settings(f http.H2SettingsFrame) ! {
	s.mu.lock()
	if f.ack {
		if s.want_settings_ack {
			s.want_settings_ack = false
			s.mu.unlock()
			return
		}
		s.mu.unlock()
		return H2ConnError{
			code: h2_protocol_error
		}
	}
	mut seen_max_streams := false
	for setting in f.settings {
		match setting.id {
			http.h2_settings_max_frame_size {
				if setting.value < http.h2_default_max_frame_size
					|| setting.value > http.h2_max_max_frame_size {
					s.mu.unlock()
					return H2ConnError{
						code: h2_protocol_error
					}
				}
				s.max_frame_size = setting.value
			}
			http.h2_settings_max_concurrent_streams {
				s.max_streams = setting.value
				seen_max_streams = true
			}
			http.h2_settings_max_header_list_size {
				s.peer_max_header_list = u64(setting.value)
			}
			http.h2_settings_initial_window_size {
				if i64(setting.value) > h2_max_window {
					s.mu.unlock()
					return H2ConnError{
						code: h2_flow_control_error
					}
				}
				delta := i64(setting.value) - s.initial_window
				for _, mut stream in s.streams {
					stream.send_window += delta
					stream.wake()
				}
				s.initial_window = i64(setting.value)
			}
			http.h2_settings_enable_push {
				if setting.value > 1 {
					s.mu.unlock()
					return H2ConnError{
						code: h2_protocol_error
					}
				}
			}
			else {}
		}
	}
	if !s.seen_settings {
		if !seen_max_streams {
			s.max_streams = h2_default_max_streams
		}
		s.seen_settings = true
	}
	s.mu.unlock()
	s.write(http.H2SettingsFrame{
		ack: true
	})!
}

// on_window_update adds to a send window, as Go's processWindowUpdate.
fn (mut s H2Session) on_window_update(f http.H2WindowUpdateFrame) ! {
	inc := i64(f.window_size_increment)
	s.mu.lock()
	if f.stream_id == 0 {
		if inc == 0 || s.send_window + inc > h2_max_window {
			s.mu.unlock()
			return H2ConnError{
				code: if inc == 0 { h2_protocol_error } else { h2_flow_control_error }
			}
		}
		s.send_window += inc
		for _, mut stream in s.streams {
			stream.wake()
		}
		s.mu.unlock()
		return
	}
	mut st := s.streams[f.stream_id] or {
		s.mu.unlock()
		return
	}
	if inc == 0 || st.send_window + inc > h2_max_window {
		s.mu.unlock()
		s.stream_error(mut st, H2StreamError{
			stream_id: f.stream_id
			code:      if inc == 0 { h2_protocol_error } else { h2_flow_control_error }
		})
		return
	}
	st.send_window += inc
	st.wake()
	s.mu.unlock()
}

// --- Streams ----------------------------------------------------------

// maybe_forget drops a stream both sides have finished. When the server
// finished before the request body did, the stream is reset with
// NO_ERROR, as Go's cleanupWriteRequest.
fn (mut s H2Session) maybe_forget(mut st H2Stream) {
	s.mu.lock()
	done := st.peer_closed && (st.sent_end || st.body_aborted) && !st.body_writing
		&& !st.forgotten
	reset := done && !st.sent_end && st.sent_headers && !st.reset && st.err == none
	if reset {
		st.reset = true
	}
	s.mu.unlock()
	if reset {
		s.write(http.H2RstStreamFrame{
			stream_id:  st.id
			error_code: h2_no_error
		}) or {}
	}
	if done {
		s.forget(mut st)
	}
}

// forget is Go's forgetStreamID: the stream leaves the session, and a
// session that may not be reused closes once it has none.
fn (mut s H2Session) forget(mut st H2Stream) {
	s.mu.lock()
	if st.forgotten {
		s.mu.unlock()
		return
	}
	st.forgotten = true
	s.streams.delete(st.id)
	s.last_active = time.now()
	for _, mut stream in s.streams {
		stream.wake()
	}
	if (s.do_not_reuse || s.goaway) && s.reserved == 0 && s.streams.len == 0 {
		s.closing = true
	}
	s.mu.unlock()
}

// abandon ends a stream this side gives up on, as Go's
// cleanupWriteRequest: reset with CANCEL, or with NO_ERROR when the
// server finished first, unless the server reset it.
fn (mut s H2Session) abandon(mut st H2Stream, err IError) {
	s.mu.lock()
	mut code := i64(-1)
	if !st.reset && st.sent_headers && !(st.peer_closed && st.sent_end) {
		if err is H2StreamError {
			if err.cause != 'received from peer' {
				code = i64(err.code)
			}
		} else {
			code = i64(h2_cancel)
		}
	}
	if code >= 0 {
		st.reset = true
	}
	st.body_aborted = true
	if st.err == none {
		st.err = err
	}
	unread := st.buffered()
	st.chunks.clear()
	mut add := i64(0)
	if unread > 0 {
		add = s.inflow.add(unread)
	}
	st.wake()
	s.mu.unlock()
	mut frames := []http.H2Frame{}
	if code >= 0 {
		frames << http.H2RstStreamFrame{
			stream_id:  st.id
			error_code: u32(code)
		}
	}
	if add > 0 {
		frames << http.H2WindowUpdateFrame{
			stream_id:             0
			window_size_increment: u32(add)
		}
	}
	if frames.len > 0 {
		s.write(...frames) or {}
	}
	s.forget(mut st)
}

// round_trip sends a request as a stream and waits for its response's
// head, as Go's ClientConn.RoundTrip; the request body is written beside
// it, so a server may answer before reading it all.
fn (mut s H2Session) round_trip(target Target, req &Request, mut watch Watch) !&Incoming {
	mut header := req.header.clone()
	add_gzip := header.get('Accept-Encoding') == '' && header.get('Range') == ''
		&& req.method != 'HEAD'
	if target.userinfo != '' && !header.has('Authorization') {
		user := urllib_unescape(target.userinfo)
		header.set('Authorization', 'Basic ' + base64.encode_str(user))
	}
	mut content_length := i64(0)
	if b := req.body {
		content_length = b.length
	}
	has_body := content_length != 0
	fields := h2_fields(req, target, header, content_length, add_gzip)
	mut size := u64(0)
	for f in fields {
		size += u64(f.name.len + f.value.len + 32)
	}
	s.wmu.lock()
	s.mu.lock()
	s.reserved--
	if s.closed || s.closing || s.goaway || s.werr != none {
		s.mu.unlock()
		s.wmu.unlock()
		return H2Retry{
			cause: error(h2_err_unusable)
		}
	}
	if size > s.peer_max_header_list {
		s.mu.unlock()
		s.wmu.unlock()
		return error("http2: request header list larger than peer's advertised limit")
	}
	id := s.next_id
	s.next_id += 2
	mut st := &H2Stream{
		id:             id
		is_head:        req.method == 'HEAD'
		requested_gzip: add_gzip
		send_window:    s.initial_window
		inflow:         Inflow{
			avail: i64(h2_stream_recv_window)
		}
		sent_headers:   true
		sent_end:       !has_body
		body_writing:   has_body
	}
	s.streams[id] = st
	max := int(s.max_frame_size)
	s.mu.unlock()
	block := s.encoder.encode(fields)
	mut out := []u8{}
	first := if block.len > max { block[..max] } else { block }
	out << http.H2Frame(http.H2HeadersFrame{
		stream_id:   id
		fragment:    first
		end_stream:  !has_body
		end_headers: block.len <= max
	}).encode()
	mut at := first.len
	for at < block.len {
		end := if block.len - at > max { at + max } else { block.len }
		out << http.H2Frame(http.H2ContinuationFrame{
			stream_id:   id
			fragment:    block[at..end]
			end_headers: end == block.len
		}).encode()
		at = end
	}
	s.write_bytes(out) or {
		s.wmu.unlock()
		s.mu.lock()
		st.sent_headers = false
		st.body_writing = false
		s.mu.unlock()
		s.abandon(mut st, err)
		return err
	}
	s.wmu.unlock()
	if b := req.body {
		if has_body {
			spawn s.write_body(mut st, b, content_length, mut watch)
		}
	}
	for {
		s.mu.lock()
		if st.got_response {
			s.mu.unlock()
			break
		}
		if e := st.err {
			s.mu.unlock()
			s.abandon(mut st, e)
			// A stream the server refused, or reset as a protocol error,
			// goes again on another connection, as Go's canRetryError.
			if e is H2StreamError {
				if e.cause == 'received from peer'
					&& (e.code == h2_refused_stream || e.code == h2_protocol_error) {
					return H2Retry{
						cause: e
					}
				}
			}
			return e
		}
		s.mu.unlock()
		st.wait_change(mut watch) or {
			s.abandon(mut st, err)
			return err
		}
	}
	s.mu.lock()
	status := st.status
	mut response_header := st.header
	ended := st.ended_at_headers
	if status > 299 {
		// The server answered with an error: it doesn't want the body.
		st.body_aborted = true
	}
	s.mu.unlock()
	if st.is_head || ended {
		missing := !st.is_head && response_header.get('Content-Length').trim_space() !in ['', '0']
		s.maybe_forget(mut st)
		return &Incoming{
			status: status
			header: response_header
			proto:  'HTTP/2.0'
			url:    req.url
			body:   &H2Body{
				missing: missing
				done:    true
			}
		}
	}
	mut remain := i64(-1)
	cls := response_header.values('Content-Length')
	if cls.len == 1 {
		if n := strconv.parse_uint(cls[0], 10, 63) {
			remain = i64(n)
		}
	}
	reader := &H2Body{
		session: s
		stream:  st
		watch:   watch
		remain:  remain
	}
	if add_gzip && response_header.get('Content-Encoding').to_lower() == 'gzip' {
		response_header.del('Content-Encoding')
		response_header.del('Content-Length')
		return &Incoming{
			status: status
			header: response_header
			proto:  'HTTP/2.0'
			url:    req.url
			body:   &GzipBody{
				inner: reader
			}
		}
	}
	return &Incoming{
		status: status
		header: response_header
		proto:  'HTTP/2.0'
		url:    req.url
		body:   reader
	}
}

// write_body writes a request's body in DATA frames as the windows allow,
// as Go's writeRequestBody, on a thread of its own.
fn (mut s H2Session) write_body(mut st H2Stream, body &Outgoing, length i64, mut watch Watch) {
	mut w := &H2BodyWriter{
		session: s
		stream:  st
		watch:   watch
		remain:  length
	}
	mut failed := ?IError(none)
	body.write(mut w) or { failed = err }
	if failed == none && !w.sent_end {
		s.mu.lock()
		stop := st.body_aborted || st.err != none
		s.mu.unlock()
		if !stop {
			s.write(http.H2DataFrame{
				stream_id:  st.id
				end_stream: true
			}) or { failed = err }
			if failed == none {
				w.sent_end = true
			}
		}
	}
	s.mu.lock()
	st.body_writing = false
	if w.sent_end {
		st.sent_end = true
	}
	stopped := st.body_aborted
	s.mu.unlock()
	if e := failed {
		if !(stopped && e.msg() == 'http2: aborting request body write') {
			s.abandon(mut st, e)
			return
		}
	}
	s.maybe_forget(mut st)
}

// H2BodyWriter frames what a request body writes.
@[heap]
struct H2BodyWriter {
mut:
	session  &H2Session = unsafe { nil }
	stream   &H2Stream  = unsafe { nil }
	watch    &Watch     = unsafe { nil }
	remain   i64
	sent_end bool
}

fn (mut w H2BodyWriter) write(data []u8) !int {
	mut s := w.session
	mut st := w.stream
	if w.remain >= 0 {
		if i64(data.len) > w.remain {
			return error(h2_err_body_too_long)
		}
	}
	mut at := 0
	for at < data.len {
		mut n := 0
		for {
			s.mu.lock()
			if st.body_aborted || st.err != none || s.closed {
				s.mu.unlock()
				return error('http2: aborting request body write')
			}
			mut take := i64(data.len - at)
			if take > i64(s.max_frame_size) {
				take = i64(s.max_frame_size)
			}
			if take > st.send_window {
				take = st.send_window
			}
			if take > s.send_window {
				take = s.send_window
			}
			if take > 0 {
				st.send_window -= take
				s.send_window -= take
				n = int(take)
				s.mu.unlock()
				break
			}
			s.mu.unlock()
			st.wait_change(mut w.watch)!
		}
		if w.remain >= 0 {
			w.remain -= n
		}
		// With the declared length reached, this frame ends the stream.
		end := w.remain == 0 && at + n == data.len
		s.write(http.H2DataFrame{
			stream_id:  st.id
			data:       data[at..at + n]
			end_stream: end
		})!
		if end {
			w.sent_end = true
		}
		at += n
	}
	return data.len
}

// H2Body reads a response's body from its stream, as Go's
// transportResponseBody.
@[heap]
struct H2Body {
mut:
	session &H2Session = unsafe { nil }
	stream  &H2Stream  = unsafe { nil }
	watch   &Watch     = unsafe { nil }
	// remain is what the Content-Length says is left, -1 when unknown.
	remain i64 = -1
	// missing marks a body that ended at the headers though its
	// Content-Length promised one.
	missing  bool
	done     bool
	read_err ?IError
}

pub fn (mut b H2Body) read(mut buf []u8) !int {
	if e := b.read_err {
		return e
	}
	if b.done {
		if b.missing {
			return error('unexpected EOF')
		}
		return io.Eof{}
	}
	mut s := b.session
	mut st := b.stream
	for {
		s.mu.lock()
		if st.chunks.len > 0 {
			break
		}
		if e := st.err {
			s.mu.unlock()
			b.read_err = e
			b.done = true
			s.abandon(mut st, e)
			return e
		}
		if st.peer_closed {
			s.mu.unlock()
			b.done = true
			s.maybe_forget(mut st)
			if b.remain > 0 {
				b.read_err = error('unexpected EOF')
				return error('unexpected EOF')
			}
			return io.Eof{}
		}
		s.mu.unlock()
		st.wait_change(mut b.watch) or {
			b.read_err = err
			return err
		}
	}
	// mu is held here.
	mut n := 0
	for n < buf.len && st.chunks.len > 0 {
		chunk := st.chunks[0]
		take := if chunk.len <= buf.len - n { chunk.len } else { buf.len - n }
		mut part := unsafe { buf[n..] }
		copy(mut part, chunk[..take])
		n += take
		if take == chunk.len {
			st.chunks.delete(0)
		} else {
			st.chunks[0] = chunk[take..].clone()
		}
	}
	mut truncated := false
	if b.remain != -1 {
		if i64(n) > b.remain {
			n = int(b.remain)
			truncated = true
		} else {
			b.remain -= n
		}
	}
	conn_add := s.inflow.add(n)
	stream_add := st.inflow.add(n)
	s.mu.unlock()
	b.watch.reset_if_streaming()
	if truncated {
		e := error('net/http: server replied with more than declared Content-Length; truncated')
		b.read_err = e
		b.done = true
		s.abandon(mut st, e)
		return n
	}
	mut updates := []http.H2Frame{}
	if conn_add > 0 {
		updates << http.H2WindowUpdateFrame{
			stream_id:             0
			window_size_increment: u32(conn_add)
		}
	}
	if stream_add > 0 {
		updates << http.H2WindowUpdateFrame{
			stream_id:             st.id
			window_size_increment: u32(stream_add)
		}
	}
	if updates.len > 0 {
		s.write(...updates) or {
			b.read_err = err
			return err
		}
	}
	return n
}

// close stops reading: a stream the server is still sending is reset,
// and the window of what it left unread given back, as Go's Close does.
pub fn (mut b H2Body) close() {
	if b.done {
		return
	}
	b.done = true
	b.read_err = error(h2_err_closed_body)
	mut s := b.session
	mut st := b.stream
	s.mu.lock()
	finished := st.peer_closed && st.sent_end && st.err == none
	s.mu.unlock()
	if finished {
		s.mu.lock()
		unread := st.buffered()
		st.chunks.clear()
		add := if unread > 0 { s.inflow.add(unread) } else { i64(0) }
		s.mu.unlock()
		if add > 0 {
			s.write(http.H2WindowUpdateFrame{
				stream_id:             0
				window_size_increment: u32(add)
			}) or {}
		}
		s.forget(mut st)
		return
	}
	s.abandon(mut st, error(h2_err_closed_body))
}

// h2_check_fields checks a received header block as Go's Framer does:
// pseudo-headers first, only :status in a response and none in trailers,
// and field names and values that may be sent.
fn h2_check_fields(fields []http.H2HeaderField, response bool) ?string {
	mut regular := false
	mut seen := map[string]bool{}
	for f in fields {
		if f.name.starts_with(':') {
			if regular {
				return 'pseudo header field after regular'
			}
			if !response || f.name != ':status' {
				return 'invalid pseudo-header ${quote(f.name)}'
			}
			if seen[f.name] {
				return 'duplicate pseudo-header ${quote(f.name)}'
			}
			seen[f.name] = true
			continue
		}
		regular = true
		if !h2_valid_field_name(f.name) {
			return 'invalid header field name ${quote(f.name)}'
		}
		if !h2_valid_field_value(f.value) {
			return 'invalid header field value for ${quote(f.name)}'
		}
	}
	return none
}

fn h2_valid_field_name(name string) bool {
	if name.len == 0 {
		return false
	}
	for c in name {
		if !is_token_byte(c) || (c >= `A` && c <= `Z`) {
			return false
		}
	}
	return true
}

fn h2_valid_field_value(value string) bool {
	for c in value {
		if (c < 0x20 && c != `\t`) || c == 0x7f {
			return false
		}
	}
	return true
}


// h2_fields are a request's header fields, as Go's encodeHeaders lists
// them: the pseudo-headers, then the request's headers in lower case less
// the connection-specific ones, cookies split at semicolons,
// content-length, accept-encoding and a default user-agent.
fn h2_fields(req &Request, target Target, header Header, content_length i64, add_gzip bool) []http.H2HeaderField {
	mut out := []http.H2HeaderField{}
	out << http.H2HeaderField{':authority', target.authority}
	out << http.H2HeaderField{':method', if req.method == '' { 'GET' } else { req.method }}
	out << http.H2HeaderField{':path', if target.path == '' { '/' } else { target.path }}
	out << http.H2HeaderField{':scheme', target.scheme}
	mut did_ua := false
	raw := map[string][]string(header)
	mut keys := raw.keys()
	keys.sort()
	for k in keys {
		mut list := raw[k] or { []string{} }
		lower := k.to_lower()
		match lower {
			'host', 'content-length', 'connection', 'proxy-connection', 'transfer-encoding',
			'upgrade', 'keep-alive' {
				continue
			}
			'user-agent' {
				did_ua = true
				if list.len < 1 || list[0] == '' {
					continue
				}
				list = [list[0]]
			}
			'cookie' {
				for value in list {
					mut v := value
					for {
						p := v.index(';') or { break }
						out << http.H2HeaderField{'cookie', v[..p]}
						mut q := p + 1
						for q < v.len && v[q] == ` ` {
							q++
						}
						v = v[q..]
					}
					if v.len > 0 {
						out << http.H2HeaderField{'cookie', v}
					}
				}
				continue
			}
			else {}
		}
		if !lower.is_ascii() {
			continue
		}
		for v in list {
			out << http.H2HeaderField{lower, v}
		}
	}
	if content_length > 0
		|| (content_length == 0 && req.method in ['POST', 'PUT', 'PATCH']) {
		out << http.H2HeaderField{'content-length', content_length.str()}
	}
	if add_gzip {
		out << http.H2HeaderField{'accept-encoding', 'gzip'}
	}
	if !did_ua {
		out << http.H2HeaderField{'user-agent', h2_default_user_agent}
	}
	return out
}

