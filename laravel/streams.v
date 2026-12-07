module laravel

import time
import laravel.web

// send_streamed sends a streamed response on a connection the server
// handed over: the head, then the body as it is made, in chunks unless its
// length is known. A body that fails part way cuts the connection without
// the last chunk, so the client knows the body is short. The connection
// closes when the body ends.
fn (a &Application) send_streamed(fd int, head_lines string, res web.Response, mut r web.Request) {
	is_head := r.method == 'HEAD'
	body_allowed := res.status >= 200 && res.status != 204 && res.status != 304
	length := res.stream_length()
	chunked := body_allowed && length < 0
	mut head := head_lines
	if body_allowed && length >= 0 {
		head += 'Content-Length: ${length}\r\n'
	} else if chunked {
		head += 'Transfer-Encoding: chunked\r\n'
	}
	head += 'Connection: close\r\n\r\n'
	streams := a.reload_streams
	mut active := streams.active
	active.add(1)
	req := unsafe { &r }
	spawn fn [fd, head, res, req, chunked, is_head, body_allowed, streams] () {
		mut r := unsafe { req }
		mut counter := streams.active
		defer {
			counter.sub(1)
		}
		// The event loop's sockets don't block; this thread may wait for a
		// slow client instead.
		flags := C.fcntl(fd, C.F_GETFL, 0)
		C.fcntl(fd, C.F_SETFL, flags & ~C.O_NONBLOCK)
		if !send_all(fd, head) {
			streams.released(fd)
			r.finish()
			return
		}
		mut sink := &SocketSink{
			fd:      fd
			chunked: chunked
			discard: is_head
			closed:  !body_allowed
			streams: streams
		}
		mut ok := true
		res.send_stream(mut r, mut sink) or { ok = false }
		if ok && chunked && !is_head && !sink.gone {
			send_all(fd, '0\r\n\r\n')
		}
		C.shutdown(fd, C.SHUT_RDWR)
		streams.released(fd)
		r.finish()
	}()
}

// SocketSink sends a streamed body on a connection.
struct SocketSink {
	fd      int
	chunked bool
	// discard drops the body of a HEAD request, as Go's server does.
	discard bool
	// closed refuses a body that the status doesn't allow.
	closed  bool
	streams &ReloadStreams
mut:
	gone bool
}

fn (mut s SocketSink) send(data []u8) bool {
	if s.gone || s.closed {
		return false
	}
	if s.discard || data.len == 0 {
		return true
	}
	if s.chunked && !send_all(s.fd, '${data.len.hex()}\r\n') {
		s.gone = true
		return false
	}
	if !send_bytes(s.fd, data) || (s.chunked && !send_all(s.fd, '\r\n')) {
		s.gone = true
		return false
	}
	return true
}

// hung_up reports a client that closed its side of the connection, by
// peeking at it without waiting.
fn (s &SocketSink) hung_up() bool {
	if s.gone {
		return true
	}
	mut buf := [1]u8{}
	n := C.recv(s.fd, &buf[0], 1, C.MSG_PEEK | C.MSG_DONTWAIT)
	if n == 0 {
		return true
	}
	if n < 0 {
		code := C.errno
		return code != C.EAGAIN && code != C.EWOULDBLOCK && code != C.EINTR
	}
	return false
}

fn (s &SocketSink) stopping() bool {
	return s.streams.is_stopped()
}

// send_bytes writes data to a socket, and reports false once the other
// side is gone.
fn send_bytes(fd int, data []u8) bool {
	mut sent := 0
	for sent < data.len {
		n := C.send(fd, unsafe { &data[sent] }, uint(data.len - sent), C.MSG_NOSIGNAL)
		if n <= 0 {
			return false
		}
		sent += n
	}
	return true
}

// wait_for_streams waits for the streamed responses still being sent,
// for up to timeout, once the server has stopped taking requests.
fn (a &Application) wait_for_streams(timeout time.Duration) {
	streams := a.reload_streams
	mut active := streams.active
	deadline := time.now().add(timeout)
	for active.load() > 0 && time.now() < deadline {
		time.sleep(20 * time.millisecond)
	}
}
