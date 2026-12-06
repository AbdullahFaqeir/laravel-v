module reverb

import crypto.sha1
import encoding.base64
import encoding.utf8
import net

// The WebSocket protocol, RFC 6455, as a server speaks it: the opening
// handshake, reading the frames a browser sends, and encoding the frames
// the server sends.

// The opcodes of WebSocket frames.
const op_continuation = u8(0x0)
const op_text = u8(0x1)
const op_binary = u8(0x2)
const op_close = u8(0x8)
const op_ping = u8(0x9)
const op_pong = u8(0xA)

// The status codes a close frame may carry.
const close_protocol_error = u16(1002)
const close_invalid_data = u16(1007)
const close_too_big = u16(1009)

// accept_guid is the value the handshake's Sec-WebSocket-Accept hashes
// with the client's key.
const accept_guid = '258EAFA5-E914-47DA-95CA-C5AB0DC85B11'

// handshake checks that req opens a WebSocket, and returns the response
// that accepts it, or the answer that refuses it.
fn handshake(req &HttpRequest) (string, ?Answer) {
	if !req.has_token('Connection', 'upgrade') || !req.has_token('Upgrade', 'websocket') {
		return '', text_error(426, 'Expected a WebSocket upgrade.')
	}
	if req.header('Sec-WebSocket-Version') != '13' {
		mut answer := text_error(426, 'Unsupported WebSocket version.')
		answer.headers << ['Sec-WebSocket-Version', '13']
		return '', answer
	}
	key := req.header('Sec-WebSocket-Key')
	if !is_websocket_key(key) {
		return '', text_error(400, 'Invalid Sec-WebSocket-Key header.')
	}
	digest := sha1.sum((key + accept_guid).bytes())
	return 'HTTP/1.1 101 Switching Protocols\r\n' + 'Upgrade: websocket\r\n' +
		'Connection: Upgrade\r\n' + 'Sec-WebSocket-Accept: ' + base64.encode(digest) + '\r\n\r\n', none
}

// is_websocket_key reports whether key is base64 of 16 bytes.
fn is_websocket_key(key string) bool {
	if key.len != 24 || !key.ends_with('==') {
		return false
	}
	for b in key[..22].bytes() {
		if !((b >= `A` && b <= `Z`) || (b >= `a` && b <= `z`) || (b >= `0` && b <= `9`)
			|| b == `+` || b == `/`) {
			return false
		}
	}
	return base64.decode(key).len == 16
}

// PeerClosed reports that the browser sent a close frame.
struct PeerClosed {
	Error
}

fn (e PeerClosed) msg() string {
	return 'the connection sent a close frame'
}

// Silent reports that the browser stayed silent past its ping, or that
// the server stopped reading it for another reason.
struct Silent {
	Error
}

fn (e Silent) msg() string {
	return 'the connection stopped being read'
}

// ProtocolError is a frame that breaks the WebSocket protocol, which the
// server answers by closing the connection with its status.
struct ProtocolError {
	Error
	status u16
}

fn (e ProtocolError) msg() string {
	return 'the connection broke the WebSocket protocol'
}

// is_timeout reports whether err is a read or write deadline passing.
// The code alone isn't enough: a socket error such as EBADF, 9, can carry
// the same code as net.err_timed_out.
fn is_timeout(err IError) bool {
	return err.code() == net.err_timed_out_code && err.msg() == net.err_timed_out.msg()
}

// Peer is the connection a FrameReader reads for, which answers the
// control frames that arrive between a message's frames and decides what
// happens when the read deadline passes.
interface Peer {
mut:
	// ping answers a ping frame with a pong frame carrying payload.
	ping(payload []u8)
	// pong notes a pong frame.
	pong()
	// expired runs when the read deadline passes, even in the middle of a
	// frame, and reports whether to keep reading.
	expired() bool
}

// NoPeer is the peer of a stream that isn't a WebSocket yet: a deadline
// that passes ends the read.
struct NoPeer {}

fn (mut p NoPeer) ping(_ []u8) {}

fn (mut p NoPeer) pong() {}

fn (mut p NoPeer) expired() bool {
	return false
}

// Buffered reads a stream through a buffer, which first holds the HTTP
// request that opened it, then the frames that follow.
struct Buffered {
mut:
	stream Stream
	peer   Peer = NoPeer{}
	buf    []u8 = []u8{len: 4096}
	start  int
	end    int
}

// buffered returns the bytes read and not yet taken.
fn (b &Buffered) buffered() int {
	return b.end - b.start
}

// fill reads more of the stream into the buffer. When the read deadline
// passes, it asks the peer whether to keep reading.
fn (mut b Buffered) fill() ! {
	if b.start > 0 {
		if b.end > b.start {
			copy(mut b.buf[0..], b.buf[b.start..b.end])
		}
		b.end -= b.start
		b.start = 0
	}
	if b.end == b.buf.len {
		b.buf << []u8{len: b.buf.len}
	}
	for {
		mut space := unsafe { b.buf[b.end..] }
		n := b.stream.read(mut space) or {
			if is_timeout(err) {
				if b.peer.expired() {
					continue
				}
				return Silent{}
			}
			return err
		}
		if n <= 0 {
			return error('the connection ended')
		}
		b.end += n
		return
	}
}

// take returns the next n bytes.
fn (mut b Buffered) take(n int) ![]u8 {
	for b.buffered() < n {
		b.fill()!
	}
	out := b.buf[b.start..b.start + n].clone()
	b.start += n
	return out
}

// FrameReader reads the frames a browser sends, which RFC 6455 requires
// clients to mask.
struct FrameReader {
mut:
	r &Buffered = unsafe { nil }
	// limit is the largest message the browser may send, in bytes.
	limit int
}

// FrameHeader is what precedes a frame's payload.
struct FrameHeader {
	fin    bool
	opcode u8
	length int
	mask   []u8
}

// next returns the next text or binary message. It hands ping and pong
// frames to the peer on the way, and fails with PeerClosed when the
// browser closes the connection.
fn (mut f FrameReader) next() ![]u8 {
	mut message := []u8{}
	mut opcode := u8(0)
	for {
		header := f.header()!
		match header.opcode {
			op_close, op_ping, op_pong {
				payload := f.payload(header)!
				if header.opcode == op_close {
					return PeerClosed{}
				}
				if header.opcode == op_ping {
					f.r.peer.ping(payload)
				} else {
					f.r.peer.pong()
				}
				continue
			}
			op_continuation {
				if opcode == 0 {
					return ProtocolError{
						status: close_protocol_error
					}
				}
			}
			op_text, op_binary {
				if opcode != 0 {
					return ProtocolError{
						status: close_protocol_error
					}
				}
				opcode = header.opcode
			}
			else {
				return ProtocolError{
					status: close_protocol_error
				}
			}
		}
		if header.length > f.limit - message.len {
			return ProtocolError{
				status: close_too_big
			}
		}
		message << f.payload(header)!
		if header.fin {
			if opcode == op_text && !utf8.validate(message.data, message.len) {
				return ProtocolError{
					status: close_invalid_data
				}
			}
			return message
		}
	}
	return error('unreachable')
}

fn (mut f FrameReader) header() !FrameHeader {
	b := f.r.take(2)!
	fin := b[0] & 0x80 != 0
	opcode := b[0] & 0x0F
	// No extension was negotiated, so the reserved bits stay clear, and
	// clients must mask what they send.
	if b[0] & 0x70 != 0 || b[1] & 0x80 == 0 {
		return ProtocolError{
			status: close_protocol_error
		}
	}
	mut length := 0
	match b[1] & 0x7F {
		126 {
			ext := f.r.take(2)!
			length = int(u32(ext[0]) << 8 | u32(ext[1]))
		}
		127 {
			ext := f.r.take(8)!
			mut n := u64(0)
			for x in ext {
				n = n << 8 | u64(x)
			}
			if n > u64(1) << 62 || n > u64(max_int) {
				return ProtocolError{
					status: close_protocol_error
				}
			}
			length = int(n)
		}
		else {
			length = int(b[1] & 0x7F)
		}
	}
	if opcode >= op_close && (!fin || length > 125) {
		return ProtocolError{
			status: close_protocol_error
		}
	}
	mask := f.r.take(4)!
	return FrameHeader{
		fin:    fin
		opcode: opcode
		length: length
		mask:   mask
	}
}

// payload reads the frame's payload, unmasked.
fn (mut f FrameReader) payload(header FrameHeader) ![]u8 {
	mut data := f.r.take(header.length)!
	for i in 0 .. data.len {
		data[i] ^= header.mask[i & 3]
	}
	return data
}

// finish returns a whole frame of opcode carrying payload, ready to
// write. The server never masks what it sends, so a frame is the same for
// every connection, and a broadcast encodes it once for all of them.
fn finish(payload []u8, opcode u8) []u8 {
	mut b := []u8{cap: payload.len + 10}
	b << (0x80 | opcode)
	if payload.len <= 125 {
		b << u8(payload.len)
	} else if payload.len <= 0xFFFF {
		b << u8(126)
		b << u8(payload.len >> 8)
		b << u8(payload.len)
	} else {
		b << u8(127)
		n := u64(payload.len)
		for shift := 56; shift >= 0; shift -= 8 {
			b << u8(n >> u64(shift))
		}
	}
	b << payload
	return b
}

// text_frame returns a text frame carrying s.
fn text_frame(s string) []u8 {
	return finish(s.bytes(), op_text)
}

// control returns a frame of opcode carrying payload.
fn control(opcode u8, payload []u8) []u8 {
	return finish(payload, opcode)
}

// closing returns a close frame with the status, or with no status when
// it's zero.
fn closing(status u16) []u8 {
	if status == 0 {
		return control(op_close, []u8{})
	}
	return control(op_close, [u8(status >> 8), u8(status)])
}

// frame_payload returns a frame's payload, without its header.
fn frame_payload(f []u8) []u8 {
	return match f[1] & 0x7F {
		126 { f[4..] }
		127 { f[10..] }
		else { f[2..] }
	}
}
