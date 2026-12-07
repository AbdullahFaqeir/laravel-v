module httpclient

import encoding.base64
import io
import net.http
import strconv

// HTTP/2, as Go's transport speaks it over a TLS connection whose
// handshake chose h2 (net/http's bundled x/net/http2 client). Frames and
// HPACK come from V's net.http. One request runs on a connection at a
// time: the pool lends it out as it does an HTTP/1.1 one, where Go
// multiplexes concurrent requests on it.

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

// H2Session is the HTTP/2 state of one connection.
@[heap]
struct H2Session {
mut:
	encoder              http.H2HpackEncoder
	decoder              http.H2HpackDecoder
	rbuf                 []u8
	started              bool
	got_settings         bool
	want_settings_ack    bool
	next_id              u32 = 1
	max_frame_size       u32 = 16384
	initial_window       i64 = h2_initial_window
	peer_max_header_list u64 = max_u64
	send_window          i64 = h2_initial_window
	inflow               Inflow
	goaway               bool
	goaway_last          u32
	goaway_code          u32
	goaway_debug         string
	// unusable marks a connection no request may use again.
	unusable bool
	stream   &H2Stream = unsafe { nil }
}

fn new_h2_session() &H2Session {
	return &H2Session{}
}

// H2Stream is the request in flight on a connection.
@[heap]
struct H2Stream {
	id             u32
	is_head        bool
	requested_gzip bool
mut:
	send_window  i64
	inflow       Inflow
	past_headers bool
	got_response bool
	status       int
	header       Header
	// ended_at_headers marks a response whose HEADERS ended the stream.
	ended_at_headers bool
	chunks           [][]u8
	read_closed      bool
	err              ?IError
	// sent_reset marks a stream this side reset.
	sent_reset bool
}

fn (s &H2Stream) buffered() int {
	mut n := 0
	for c in s.chunks {
		n += c.len
	}
	return n
}

// h2_write sends frames.
fn (mut c Conn) h2_write(frames ...http.H2Frame) ! {
	mut out := []u8{}
	for f in frames {
		out << f.encode()
	}
	c.write_all(out) or {
		c.h2.unusable = true
		return err
	}
}

// h2_start sends the client preface and settings, as Go's newClientConn.
fn (mut c Conn) h2_start() ! {
	mut s := c.h2
	if s.started {
		return
	}
	s.started = true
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
	s.inflow = Inflow{
		avail: i64(h2_conn_recv_window) + h2_initial_window
	}
	s.want_settings_ack = true
	c.write_all(out) or {
		s.unusable = true
		return err
	}
}

// h2_read_frame reads the next frame, waiting as the watch allows.
fn (mut c Conn) h2_read_frame(mut watch Watch) !http.H2Frame {
	mut s := c.h2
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
		mut buf := []u8{len: 32 * 1024}
		n := c.read(mut watch, mut buf)!
		s.rbuf << buf[..n]
	}
	return error('unreachable')
}

// h2_fail ends the connection after a connection error, telling the
// server with a GOAWAY as Go does.
fn (mut c Conn) h2_fail(err IError) IError {
	mut s := c.h2
	s.unusable = true
	if err is H2ConnError {
		c.h2_write(http.H2GoawayFrame{
			last_stream_id: 0
			error_code:     err.code
		}) or {}
	}
	return err
}

// h2_step reads and handles one frame. A stream error lands on the stream;
// a connection error is returned.
fn (mut c Conn) h2_step(mut watch Watch) ! {
	mut s := c.h2
	frame := c.h2_read_frame(mut watch) or {
		s.unusable = true
		if s.goaway && (err is io.Eof || err.msg().contains('closed')) {
			return H2GoAwayError{
				last_stream_id: s.goaway_last
				code:           s.goaway_code
				debug:          s.goaway_debug
			}
		}
		if err is H2ConnError {
			return c.h2_fail(err)
		}
		return err
	}
	if !s.got_settings {
		if frame !is http.H2SettingsFrame {
			return c.h2_fail(H2ConnError{
				code: h2_protocol_error
			})
		}
		s.got_settings = true
	}
	c.h2_handle(frame, mut watch) or {
		if err is H2ConnError {
			return c.h2_fail(err)
		}
		s.unusable = true
		return err
	}
}

fn (mut c Conn) h2_handle(frame http.H2Frame, mut watch Watch) ! {
	mut s := c.h2
	match frame {
		http.H2HeadersFrame {
			mut block := frame.fragment.clone()
			mut ended := frame.end_headers
			for !ended {
				next := c.h2_read_frame(mut watch)!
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
			c.h2_headers(frame.stream_id, frame.end_stream, fields)!
		}
		http.H2ContinuationFrame {
			return H2ConnError{
				code: h2_protocol_error
			}
		}
		http.H2DataFrame {
			c.h2_data(frame)!
		}
		http.H2SettingsFrame {
			c.h2_settings(frame)!
		}
		http.H2WindowUpdateFrame {
			c.h2_window_update(frame)!
		}
		http.H2PingFrame {
			if !frame.ack {
				c.h2_write(http.H2PingFrame{
					ack:  true
					data: frame.data
				})!
			}
		}
		http.H2RstStreamFrame {
			mut st := s.stream
			if !isnil(st) && st.id == frame.stream_id && !st.read_closed {
				if frame.error_code == h2_protocol_error {
					s.unusable = true
				}
				st.err = H2StreamError{
					stream_id: st.id
					code:      frame.error_code
					cause:     'received from peer'
				}
			}
		}
		http.H2GoawayFrame {
			old := s.goaway
			s.goaway = true
			if s.goaway_debug == '' {
				s.goaway_debug = frame.debug_data.bytestr()
			}
			if !(old && s.goaway_code != h2_no_error) {
				s.goaway_code = frame.error_code
			}
			s.goaway_last = frame.last_stream_id
			mut st := s.stream
			if !isnil(st) && st.id > frame.last_stream_id && st.err == none && !st.read_closed {
				if st.id == 1 && s.goaway_code != h2_no_error {
					st.err = error('http2: Transport received GOAWAY from server ErrCode:${h2_code_name(s.goaway_code)}')
				} else {
					st.err = H2Retry{
						cause: error("http2: Transport received Server's graceful shutdown GOAWAY")
					}
				}
			}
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

// h2_headers handles a header block, as Go's processHeaders and
// handleResponse.
fn (mut c Conn) h2_headers(id u32, end_stream bool, fields []http.H2HeaderField) ! {
	mut s := c.h2
	mut st := s.stream
	if isnil(st) || st.id != id || st.err != none {
		// A response to a request given up on.
		return
	}
	if st.read_closed {
		c.h2_stream_error(H2StreamError{
			stream_id: id
			code:      h2_protocol_error
			cause:     'protocol error: headers after END_STREAM'
		})
		return
	}
	if cause := h2_check_fields(fields, !st.past_headers) {
		c.h2_stream_error(H2StreamError{
			stream_id: id
			code:      h2_protocol_error
			cause:     cause
		})
		return
	}
	if st.past_headers {
		// Trailers, which the client drops.
		if !end_stream {
			return H2ConnError{
				code: h2_protocol_error
			}
		}
		st.read_closed = true
		return
	}
	st.past_headers = true
	mut status := ''
	mut has_status := false
	mut header := Header(map[string][]string{})
	for f in fields {
		if f.name == ':status' {
			status = f.value
			has_status = true
		} else if !f.name.starts_with(':') {
			key := canonical_key(f.name)
			if key != 'Trailer' {
				header.add(key, f.value)
			}
		}
	}
	if !has_status || status == '' {
		c.h2_stream_error(H2StreamError{
			stream_id: id
			code:      h2_protocol_error
			cause:     'malformed response from server: missing status pseudo header'
		})
		return
	}
	code := strconv.atoi(status) or {
		c.h2_stream_error(H2StreamError{
			stream_id: id
			code:      h2_protocol_error
			cause:     'malformed response from server: malformed non-numeric status pseudo header'
		})
		return
	}
	if code >= 100 && code <= 199 {
		if end_stream {
			c.h2_stream_error(H2StreamError{
				stream_id: id
				code:      h2_protocol_error
				cause:     '1xx informational response with END_STREAM flag'
			})
			return
		}
		st.past_headers = false
		return
	}
	st.status = code
	st.header = header
	st.got_response = true
	if end_stream {
		st.ended_at_headers = true
		st.read_closed = true
	}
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

// h2_stream_error fails the stream, and resets it on the server, as Go's
// endStreamError does.
fn (mut c Conn) h2_stream_error(e H2StreamError) {
	mut st := c.h2.stream
	if isnil(st) || st.err != none {
		return
	}
	st.err = e
	c.h2_reset(e.code)
}

fn (mut c Conn) h2_reset(code u32) {
	mut st := c.h2.stream
	if isnil(st) || st.sent_reset || st.read_closed {
		return
	}
	st.sent_reset = true
	c.h2_write(http.H2RstStreamFrame{
		stream_id:  st.id
		error_code: code
	}) or {}
}

// h2_data handles a DATA frame, as Go's processData.
fn (mut c Conn) h2_data(f http.H2DataFrame) ! {
	mut s := c.h2
	mut st := s.stream
	if isnil(st) || st.id != f.stream_id || st.err != none {
		if f.stream_id >= s.next_id {
			// Data for a stream never opened.
			return H2ConnError{
				code: h2_protocol_error
			}
		}
		// Data for a request given up on: give its window back.
		if f.flow_size > 0 {
			ok := s.inflow.take(i64(f.flow_size))
			add := s.inflow.add(f.flow_size)
			if !ok {
				return H2ConnError{
					code: h2_flow_control_error
				}
			}
			if add > 0 {
				c.h2_write(http.H2WindowUpdateFrame{
					stream_id:             0
					window_size_increment: u32(add)
				})!
			}
		}
		return
	}
	if st.read_closed || !st.past_headers {
		c.h2_stream_error(H2StreamError{
			stream_id: f.stream_id
			code:      h2_protocol_error
		})
		return
	}
	if f.flow_size > 0 {
		if st.is_head && f.data.len > 0 {
			c.h2_stream_error(H2StreamError{
				stream_id: f.stream_id
				code:      h2_protocol_error
			})
			return
		}
		if i64(f.flow_size) > s.inflow.avail || i64(f.flow_size) > st.inflow.avail {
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
				c.h2_write(...updates)!
			}
		}
		if f.data.len > 0 {
			st.chunks << f.data.clone()
		}
	}
	if f.end_stream {
		st.read_closed = true
	}
}

// h2_settings applies the server's settings, as Go's processSettings.
fn (mut c Conn) h2_settings(f http.H2SettingsFrame) ! {
	mut s := c.h2
	if f.ack {
		if s.want_settings_ack {
			s.want_settings_ack = false
			return
		}
		return H2ConnError{
			code: h2_protocol_error
		}
	}
	for setting in f.settings {
		match setting.id {
			http.h2_settings_max_frame_size {
				if setting.value < http.h2_default_max_frame_size
					|| setting.value > http.h2_max_max_frame_size {
					return H2ConnError{
						code: h2_protocol_error
					}
				}
				s.max_frame_size = setting.value
			}
			http.h2_settings_max_header_list_size {
				s.peer_max_header_list = u64(setting.value)
			}
			http.h2_settings_initial_window_size {
				if i64(setting.value) > h2_max_window {
					return H2ConnError{
						code: h2_flow_control_error
					}
				}
				delta := i64(setting.value) - s.initial_window
				mut st := s.stream
				if !isnil(st) {
					st.send_window += delta
				}
				s.initial_window = i64(setting.value)
			}
			http.h2_settings_enable_push {
				if setting.value > 1 {
					return H2ConnError{
						code: h2_protocol_error
					}
				}
			}
			else {}
		}
	}
	c.h2_write(http.H2SettingsFrame{
		ack: true
	})!
}

// h2_window_update adds to a send window, as Go's processWindowUpdate.
fn (mut c Conn) h2_window_update(f http.H2WindowUpdateFrame) ! {
	mut s := c.h2
	inc := i64(f.window_size_increment)
	if f.stream_id == 0 {
		if inc == 0 || s.send_window + inc > h2_max_window {
			return H2ConnError{
				code: if inc == 0 { h2_protocol_error } else { h2_flow_control_error }
			}
		}
		s.send_window += inc
		return
	}
	mut st := s.stream
	if isnil(st) || st.id != f.stream_id || st.err != none {
		return
	}
	if inc == 0 {
		c.h2_stream_error(H2StreamError{
			stream_id: f.stream_id
			code:      h2_protocol_error
		})
		return
	}
	if st.send_window + inc > h2_max_window {
		c.h2_stream_error(H2StreamError{
			stream_id: f.stream_id
			code:      h2_flow_control_error
		})
		return
	}
	st.send_window += inc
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

// exchange_h2 sends a request as one HTTP/2 stream and reads its
// response's head, as Go's ClientConn.RoundTrip.
fn (mut p Pool) exchange_h2(mut conn Conn, target Target, req &Request, mut watch Watch) !&Incoming {
	mut s := conn.h2
	if s.unusable || s.goaway {
		return io.Eof{}
	}
	conn.h2_start()!
	mut header := req.header.clone()
	add_gzip := header.get('Accept-Encoding') == '' && header.get('Range') == ''
		&& req.method != 'HEAD'
	if target.userinfo != '' && !header.has('Authorization') {
		user := urllib_unescape(target.userinfo)
		header.set('Authorization', 'Basic ' + base64.encode_str(user))
	}
	mut body := []u8{}
	mut content_length := i64(0)
	if b := req.body {
		body = b.bytes()!
		content_length = b.length
	}
	has_body := content_length != 0
	fields := h2_fields(req, target, header, content_length, add_gzip)
	mut size := u64(0)
	for f in fields {
		size += u64(f.name.len + f.value.len + 32)
	}
	if size > s.peer_max_header_list {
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
	}
	s.stream = st
	block := s.encoder.encode(fields)
	max := int(s.max_frame_size)
	mut frames := []http.H2Frame{}
	first := if block.len > max { block[..max] } else { block }
	frames << http.H2HeadersFrame{
		stream_id:   id
		fragment:    first
		end_stream:  !has_body
		end_headers: block.len <= max
	}
	mut at := first.len
	for at < block.len {
		end := if block.len - at > max { at + max } else { block.len }
		frames << http.H2ContinuationFrame{
			stream_id:   id
			fragment:    block[at..end]
			end_headers: end == block.len
		}
		at = end
	}
	conn.h2_write(...frames)!
	if has_body {
		p.h2_send_body(mut conn, mut st, body, mut watch) or { return p.h2_head_error(mut conn, err) }
	}
	for !st.got_response {
		if e := st.err {
			return p.h2_head_error(mut conn, e)
		}
		conn.h2_step(mut watch) or { return p.h2_head_error(mut conn, err) }
	}
	mut response_header := st.header
	if st.is_head || st.ended_at_headers {
		missing := !st.is_head && response_header.get('Content-Length').trim_space() != ''
			&& response_header.get('Content-Length').trim_space() != '0'
		p.h2_finish(mut conn)
		return &Incoming{
			status: st.status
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
		pool:   p
		conn:   conn
		stream: st
		watch:  watch
		remain: remain
	}
	if add_gzip && response_header.get('Content-Encoding').to_lower() == 'gzip' {
		response_header.del('Content-Encoding')
		response_header.del('Content-Length')
		return &Incoming{
			status: st.status
			header: response_header
			proto:  'HTTP/2.0'
			url:    req.url
			body:   &GzipBody{
				inner: reader
			}
		}
	}
	return &Incoming{
		status: st.status
		header: response_header
		proto:  'HTTP/2.0'
		url:    req.url
		body:   reader
	}
}

// h2_head_error ends a request that failed before its response: a refused
// or unprocessed stream is tried again, and a reused connection that ended
// before answering is too, as for HTTP/1.1.
fn (mut p Pool) h2_head_error(mut conn Conn, err IError) IError {
	mut s := conn.h2
	mut st := s.stream
	s.stream = unsafe { nil }
	if err is H2Retry {
		conn.close()
		return err
	}
	if err is H2StreamError {
		if err.cause == 'received from peer'
			&& (err.code == h2_refused_stream || err.code == h2_protocol_error) {
			conn.close()
			return H2Retry{
				cause: err
			}
		}
	}
	if !isnil(st) && st.err != none && !s.unusable {
		// The stream failed but the connection is fine.
		p.give(conn)
		return err
	}
	if err is io.Eof {
		// close is left to round_trip, which tries a reused connection
		// once more.
		return if conn.reused { err } else { error('unexpected EOF') }
	}
	conn.close()
	return err
}

// h2_send_body sends a request's body in DATA frames as the windows allow.
fn (mut p Pool) h2_send_body(mut conn Conn, mut st H2Stream, body []u8, mut watch Watch) ! {
	mut s := conn.h2
	mut at := 0
	for {
		if e := st.err {
			return e
		}
		if st.read_closed {
			// The server answered in full without the rest of the body.
			conn.h2_reset(h2_no_error)
			return
		}
		left := body.len - at
		mut n := left
		if n > int(s.max_frame_size) {
			n = int(s.max_frame_size)
		}
		if i64(n) > st.send_window {
			n = int(st.send_window)
		}
		if i64(n) > s.send_window {
			n = int(s.send_window)
		}
		if n <= 0 && left > 0 {
			conn.h2_step(mut watch)!
			continue
		}
		st.send_window -= n
		s.send_window -= n
		end := at + n == body.len
		conn.h2_write(http.H2DataFrame{
			stream_id:  st.id
			data:       body[at..at + n]
			end_stream: end
		})!
		at += n
		if end {
			return
		}
	}
}

// h2_finish ends the stream in flight and gives the connection back, or
// closes it when no request may use it again.
fn (mut p Pool) h2_finish(mut conn Conn) {
	mut s := conn.h2
	s.stream = unsafe { nil }
	if s.unusable || s.goaway {
		conn.close()
		return
	}
	p.give(conn)
}

// H2Body reads a response's body from its stream, as Go's
// transportResponseBody.
@[heap]
struct H2Body {
mut:
	pool   &Pool     = unsafe { nil }
	conn   &Conn     = unsafe { nil }
	stream &H2Stream = unsafe { nil }
	watch  &Watch    = unsafe { nil }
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
	mut st := b.stream
	for st.chunks.len == 0 {
		if e := st.err {
			b.read_err = e
			b.end()
			return e
		}
		if st.read_closed {
			b.end()
			if b.remain > 0 {
				b.read_err = error('unexpected EOF')
				return error('unexpected EOF')
			}
			return io.Eof{}
		}
		b.conn.h2_step(mut b.watch) or {
			// The connection ending mid-body is an unexpected end.
			e := if err is io.Eof { error('unexpected EOF') } else { err }
			b.read_err = e
			b.conn.h2.stream = unsafe { nil }
			b.conn.close()
			b.done = true
			return e
		}
	}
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
	b.watch.reset_if_streaming()
	if b.remain != -1 {
		if i64(n) > b.remain {
			n = int(b.remain)
			e := error('net/http: server replied with more than declared Content-Length; truncated')
			b.read_err = e
			b.conn.h2_reset(h2_cancel)
			b.end()
			return n
		}
		b.remain -= n
	}
	if n > 0 {
		mut s := b.conn.h2
		conn_add := s.inflow.add(n)
		stream_add := st.inflow.add(n)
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
			b.conn.h2_write(...updates) or {
				b.read_err = err
				return err
			}
		}
	}
	return n
}

// end gives the connection back once the stream is over.
fn (mut b H2Body) end() {
	if b.done {
		return
	}
	b.done = true
	b.pool.h2_finish(mut b.conn)
}

// close stops reading: a stream still open is reset with CANCEL and the
// window of what it left unread given back, as Go's Close does, and the
// connection serves the next request.
pub fn (mut b H2Body) close() {
	if b.done {
		return
	}
	mut st := b.stream
	mut s := b.conn.h2
	unread := st.buffered()
	st.chunks.clear()
	if st.err == none {
		b.conn.h2_reset(h2_cancel)
	}
	if unread > 0 {
		add := s.inflow.add(unread)
		if add > 0 {
			b.conn.h2_write(http.H2WindowUpdateFrame{
				stream_id:             0
				window_size_increment: u32(add)
			}) or {}
		}
	}
	b.read_err = error('http2: response body closed')
	b.end()
}
