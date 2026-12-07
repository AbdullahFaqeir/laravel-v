module httpclient

import net
import net.ssl
import time

#include <poll.h>
#include <sys/socket.h>
#include <fcntl.h>

struct C.pollfd {
	fd      i32
	events  i16
	revents i16
}

fn C.poll(fds &C.pollfd, nfds u64, timeout int) int
fn C.socketpair(domain int, typ int, protocol int, sockets &i32) int
fn C.fcntl(fd int, cmd int, arg ...voidptr) int
fn C.recv(fd int, buf voidptr, n uint, flags int) int
fn C.send(fd int, buf voidptr, n uint, flags int) int

// tunnel_buffer caps what the pump holds for each direction.
const tunnel_buffer = 1 << 20

// tls_over runs a TLS session inside the TLS connection to an https://
// proxy, as Go's transport does after a CONNECT through one. The inner
// session runs on one end of a socket pair; a pump thread moves its bytes
// to and from the outer connection, which only that thread then touches.
fn tls_over(mut outer ssl.SSLConn, outer_fd int, hostname string, roots string) !Route {
	// socketpair writes two C ints; V's int is wider here.
	mut fds := [i32(-1), -1]
	if C.socketpair(C.AF_UNIX, C.SOCK_STREAM, 0, unsafe { &fds[0] }) != 0 {
		return error('httpclient: could not make a socket pair for the TLS tunnel')
	}
	C.fcntl(int(fds[1]), C.F_SETFL, C.fcntl(int(fds[1]), C.F_GETFL) | C.O_NONBLOCK)
	spawn tunnel_pump(mut outer, outer_fd, int(fds[1]))
	mut inner := net.TcpConn{
		sock:   net.TcpSocket{
			Socket: net.Socket{
				handle: int(fds[0])
			}
		}
		handle: int(fds[0])
	}
	inner.set_read_timeout(net.tcp_default_read_timeout)
	inner.set_write_timeout(net.tcp_default_write_timeout)
	return start_tls(mut inner, hostname, roots, true)!
}

// tunnel_pump copies between the inner session's socket and the outer TLS
// connection until either side ends, then closes both.
fn tunnel_pump(mut outer ssl.SSLConn, outer_fd int, fd int) {
	defer {
		outer.close() or {}
		C.close(fd)
	}
	outer.set_read_timeout(time.millisecond)
	mut to_outer := []u8{}
	mut to_inner := []u8{}
	mut buf := []u8{len: 64 * 1024}
	mut inner_open := true
	for {
		if !inner_open && to_outer.len == 0 {
			return
		}
		mut fds := [
			C.pollfd{
				fd:     fd
				events: 0
			},
			C.pollfd{
				fd:     outer_fd
				events: 0
			},
		]
		if inner_open && to_outer.len < tunnel_buffer {
			fds[0].events |= i16(C.POLLIN)
		}
		if to_inner.len > 0 {
			fds[0].events |= i16(C.POLLOUT)
		}
		if to_inner.len < tunnel_buffer {
			fds[1].events = i16(C.POLLIN)
		}
		ready := C.poll(unsafe { &fds[0] }, 2, if to_outer.len > 0 { 0 } else { 50 })
		if ready < 0 {
			return
		}
		if fds[0].revents & i16(C.POLLIN | C.POLLHUP | C.POLLERR) != 0 && inner_open
			&& to_outer.len < tunnel_buffer {
			n := C.recv(fd, buf.data, uint(buf.len), 0)
			if n > 0 {
				to_outer << buf[..int(n)]
			} else if n == 0 || (C.errno != C.EAGAIN && C.errno != C.EWOULDBLOCK) {
				inner_open = false
			}
		}
		if to_outer.len > 0 {
			mut sent := 0
			for sent < to_outer.len {
				n := outer.write(to_outer[sent..]) or { return }
				if n <= 0 {
					return
				}
				sent += n
			}
			to_outer.clear()
		}
		if !inner_open {
			continue
		}
		if fds[1].revents & i16(C.POLLIN | C.POLLHUP | C.POLLERR) != 0 {
			// A read bigger than a TLS record leaves nothing decrypted
			// behind for the next poll to miss.
			n := outer.read(mut buf) or {
				if is_timeout(err) {
					0
				} else {
					return
				}
			}
			if n > 0 {
				to_inner << buf[..n]
			}
		}
		if to_inner.len > 0 {
			n := C.send(fd, to_inner.data, uint(to_inner.len), C.MSG_NOSIGNAL)
			if n > 0 {
				to_inner = to_inner[int(n)..].clone()
			} else if n < 0 && C.errno != C.EAGAIN && C.errno != C.EWOULDBLOCK {
				return
			}
		}
	}
}
