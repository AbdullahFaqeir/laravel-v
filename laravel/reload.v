module laravel

import sync.stdatomic
import laravel.fasthttp
import time
import laravel.log
import laravel.view

// keep_alive is how often an idle reload stream sends a comment, so
// proxies keep it open.
const keep_alive = 15 * time.second

// ReloadStreams are the reload streams the server keeps open, until it
// stops, and counts the streamed responses it is sending.
@[heap]
struct ReloadStreams {
mut:
	stopped &stdatomic.AtomicVal[bool] = stdatomic.new_atomic(false)
	active  &stdatomic.AtomicVal[int]  = stdatomic.new_atomic(0)
	// server is the server whose taken-over connections are counted.
	server &fasthttp.Server = unsafe { nil }
}

// released closes a connection a handler took over, ending its count
// against SERVER_MAX_CONNECTIONS.
fn (s &ReloadStreams) released(fd int) {
	C.close(fd)
	if !isnil(s.server) {
		s.server.release_connection()
	}
}

fn (mut s ReloadStreams) stop() {
	s.stopped.store(true)
}

fn (s &ReloadStreams) is_stopped() bool {
	mut streams := unsafe { s }
	return streams.stopped.load()
}

// open_reload_stream answers a reload stream on a connection the server
// handed over: the boot event, then a comment every 15 seconds, until the
// visitor leaves or the server stops.
fn (a &Application) open_reload_stream(fd int) {
	head := 'HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\nConnection: keep-alive\r\n\r\n'
	a.logger.in_package('laravel/web').debug(a.base, 'GET ${view.reload_path} 200', log.attr('status', 200))
	streams := a.reload_streams
	if !send_all(fd, head + view.boot_event()) {
		streams.released(fd)
		return
	}
	spawn fn [fd, streams] () {
		mut since := time.now()
		for !streams.is_stopped() {
			time.sleep(250 * time.millisecond)
			if time.since(since) >= keep_alive {
				since = time.now()
				if !send_all(fd, ':\n\n') {
					break
				}
			}
		}
		streams.released(fd)
	}()
}

// send_all writes text to a socket, and reports false once the other side
// is gone.
fn send_all(fd int, text string) bool {
	mut sent := 0
	for sent < text.len {
		n := C.send(fd, unsafe { text.str + sent }, uint(text.len - sent), C.MSG_NOSIGNAL)
		if n <= 0 {
			return false
		}
		sent += n
	}
	return true
}
