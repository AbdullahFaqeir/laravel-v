// Module cloud talks to Laravel Cloud's sockets, which take the
// application's logs and its queue events as lines of JSON, as the Go
// port's internal/cloud.
module cloud

import net
import net.unix
import sync
import time

// timeout limits one write to a socket.
pub const timeout = 2 * time.second

// Socket is a connection to one of Laravel Cloud's sockets, made on the
// first write and made again once when a write on a reused one fails, such
// as after an idle disconnect or a restart of Cloud's daemon. It may be
// used from many threads.
@[heap]
pub struct Socket {
	address string
mut:
	mu     &sync.Mutex = sync.new_mutex()
	conn   ?Conn
	closed bool
}

// Conn is a TCP or Unix socket connection.
pub interface Conn {
mut:
	write(buf []u8) !int
	close() !
	set_write_timeout(t time.Duration)
}

// new_socket returns a socket of address: unix:///path, or tcp://host:port.
pub fn new_socket(address string) &Socket {
	return &Socket{
		address: address
	}
}

// address is the socket's address.
pub fn (s &Socket) address() string {
	return s.address
}

// is_closed reports whether close was called.
pub fn (mut s Socket) is_closed() bool {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	return s.closed
}

// close closes the connection; later sends fail.
pub fn (mut s Socket) close() {
	s.mu.lock()
	s.closed = true
	conn := s.conn
	s.conn = none
	s.mu.unlock()
	if mut c := conn {
		c.close() or {}
	}
}

// send writes a line, connecting first when there's no connection.
pub fn (mut s Socket) send(line []u8) ! {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	if s.closed {
		return error('use of closed network connection')
	}
	s.write(line)!
}

fn (mut s Socket) write(line []u8) ! {
	reused := s.conn != none
	if !reused {
		s.conn = dial(s.address)!
	}
	mut conn := s.conn or { return error('no connection') }
	conn.set_write_timeout(timeout)
	mut sent := 0
	for sent < line.len {
		n := conn.write(line[sent..]) or {
			conn.close() or {}
			s.conn = none
			if !reused {
				return err
			}
			return s.write(line)
		}
		if n <= 0 {
			conn.close() or {}
			s.conn = none
			if !reused {
				return error('the socket closed')
			}
			return s.write(line)
		}
		sent += n
	}
}

// dial opens a connection of its own to the socket at address, such as for
// a scheduled program's output.
pub fn dial(address string) !Conn {
	if address.starts_with('tcp://') {
		return Conn(net.dial_tcp(address['tcp://'.len..])!)
	}
	path := if address.starts_with('unix://') { address['unix://'.len..] } else { address }
	return Conn(unix.connect_stream(path)!)
}
