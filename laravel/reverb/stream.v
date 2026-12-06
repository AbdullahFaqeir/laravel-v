module reverb

import net
import time

// Stream is a connection to a browser or an application: plain TCP, or
// TLS over it.
interface Stream {
mut:
	read(mut buf []u8) !int
	write(buf []u8) !int
	set_read_deadline(t time.Time)
	set_write_deadline(t time.Time)
	// shutdown ends both directions at once, which wakes a read or a write
	// blocked in another thread.
	shutdown()
	close()
}

// Acceptor accepts the server's streams.
interface Acceptor {
mut:
	// accept waits up to timeout for a new stream; it fails with
	// net.err_timed_out_code when none arrives.
	accept(timeout time.Duration) !Stream
	close()
	addr() string
}

// TcpStream is a plain TCP connection.
@[heap]
struct TcpStream {
mut:
	conn &net.TcpConn = unsafe { nil }
}

fn new_tcp_stream(mut conn net.TcpConn) &TcpStream {
	conn.set_read_timeout(net.infinite_timeout)
	conn.set_write_timeout(net.infinite_timeout)
	return &TcpStream{
		conn: conn
	}
}

fn (mut s TcpStream) read(mut buf []u8) !int {
	return s.conn.read(mut buf)
}

fn (mut s TcpStream) write(buf []u8) !int {
	return s.conn.write(buf)
}

fn (mut s TcpStream) set_read_deadline(t time.Time) {
	s.conn.set_read_deadline(t)
}

fn (mut s TcpStream) set_write_deadline(t time.Time) {
	s.conn.set_write_deadline(t)
}

fn (mut s TcpStream) shutdown() {
	net.shutdown(s.conn.sock.handle)
}

fn (mut s TcpStream) close() {
	s.conn.close() or {}
}

// TcpListener accepts plain TCP connections.
@[heap]
pub struct TcpListener {
mut:
	listener &net.TcpListener = unsafe { nil }
}

// listen_tcp listens for plain TCP connections on address, such as
// 0.0.0.0:8080 or 127.0.0.1:0 for any free port.
pub fn listen_tcp(address string) !&TcpListener {
	l := net.listen_tcp(.ip, address)!
	return &TcpListener{
		listener: l
	}
}

fn (mut l TcpListener) accept(timeout time.Duration) !Stream {
	l.listener.set_accept_timeout(timeout)
	mut conn := l.listener.accept()!
	return new_tcp_stream(mut conn)
}

fn (mut l TcpListener) close() {
	l.listener.close() or {}
}

// addr returns the address the listener listens on, such as
// 127.0.0.1:41234.
pub fn (mut l TcpListener) addr() string {
	a := l.listener.addr() or { return '' }
	return a.str()
}
