module reverb

import net.urllib
import sync
import time
import laravel.config

// outbox_capacity is how many messages may wait for a connection before
// the server closes it as too slow.
const outbox_capacity = 1024

// write_timeout is about how long one write to a connection may take
// before the server closes it.
const write_timeout = 10 * time.second

enum OutboxState {
	// open takes messages.
	open
	// closing writes the messages queued already, then closes the
	// connection with a close frame.
	closing
	// ended writes only its final frame, if it has one, since the
	// connection stopped being read.
	ended
}

// Outbox queues the messages for one connection, and writes them in order
// only while there's something to write, on a writer thread that runs
// while messages wait. An idle connection holds no thread, and its queue
// grows only as messages wait.
//
// The Go port also writes, on a small pool of goroutines, to connections
// that take writes without blocking; here every outbox has a writer of its
// own, which ends when its queue is empty.
@[heap]
struct Outbox {
mut:
	mu    &sync.Mutex = sync.new_mutex()
	queue [][]u8
	state OutboxState
	final []u8
	// writing reports whether a writer runs, or the writer has closed the
	// connection.
	writing bool
	// conn writes what's queued; none for an outbox that only queues, in
	// tests.
	conn ?&WsConnection
}

// kick starts the writer, unless it runs already. The caller holds o.mu.
fn (mut o Outbox) kick() {
	if o.writing {
		return
	}
	if c := o.conn {
		o.writing = true
		spawn write_connection(c)
	}
}

fn write_connection(c &WsConnection) {
	mut conn := unsafe { c }
	conn.write()
}

// send queues f. A connection whose queue is full isn't reading its
// messages, so the server drops it at once, in place of buffering
// without limit or waiting for it to read what's queued.
fn (mut o Outbox) send(f []u8) {
	o.mu.lock()
	defer {
		o.mu.unlock()
	}
	if o.state != .open {
		return
	}
	if o.queue.len >= outbox_capacity {
		o.state = .ended
		o.queue = [][]u8{}
		// Cut short the write the writer is stuck in.
		if c := o.conn {
			mut stream := c.stream
			stream.shutdown()
		}
		return
	}
	o.queue << f
	o.kick()
}

// close asks the connection to close, after writing the messages queued
// already.
fn (mut o Outbox) close() {
	o.mu.lock()
	defer {
		o.mu.unlock()
	}
	if o.state == .open {
		o.state = .closing
	}
	o.kick()
}

// end tells the writer the connection stopped being read, so it writes
// final, if it isn't empty, and closes the connection. A connection
// closing already finishes writing its queue instead.
fn (mut o Outbox) end(final []u8) {
	o.mu.lock()
	defer {
		o.mu.unlock()
	}
	if o.state == .open {
		o.state = .ended
		o.final = final
	}
	o.kick()
}

// Taken is what the writer takes from the outbox.
struct Taken {
	frames [][]u8
	state  OutboxState
	final  []u8
}

// take returns the queued messages and the outbox's state. When there's
// nothing to write, it returns none, and the writer stops.
fn (mut o Outbox) take() ?Taken {
	o.mu.lock()
	defer {
		o.mu.unlock()
	}
	if o.queue.len == 0 && o.state == .open {
		o.writing = false
		return none
	}
	frames := o.queue
	o.queue = [][]u8{}
	return Taken{frames, o.state, o.final}
}

// dropped reports whether the outbox overflowed, or the connection
// otherwise stopped being read.
fn (mut o Outbox) dropped() bool {
	o.mu.lock()
	defer {
		o.mu.unlock()
	}
	return o.state == .ended
}

// finished marks the connection closed, so no writer starts again.
fn (mut o Outbox) finished() {
	o.mu.lock()
	defer {
		o.mu.unlock()
	}
	o.state = .ended
	o.queue = [][]u8{}
	o.writing = true
}

// WsConnection is a browser's WebSocket connection, from the upgrade until
// it closes. One thread reads it, and its outbox writes what it queues.
@[heap]
struct WsConnection {
mut:
	stream  Stream
	frames  FrameReader
	out     &Outbox  = unsafe { nil }
	session &SocketSession = unsafe { nil }
	// written is closed once the writer has closed the connection.
	written chan bool = chan bool{}
	// interval is how long the connection may stay silent before the
	// server pings it, and active when it last sent something.
	interval time.Duration
	active   time.Time
	pinged   bool
	// control_frames reports whether the browser sends WebSocket pings, so
	// the server pings it the same way.
	control_frames bool
	rate           ?Window
}

// read handles the browser's messages until the connection closes, then
// unsubscribes it from its channels.
fn (mut c WsConnection) read() {
	c.stream.set_read_deadline(c.active.add(c.interval))
	mut final := []u8{}
	for {
		text := c.frames.next() or {
			if err is PeerClosed {
				final = close_frame.clone()
			} else if err is ProtocolError {
				final = closing(err.status)
			}
			break
		}
		if !c.receive(text) {
			break
		}
	}
	c.session.close()
	c.out.end(final)
	c.wait_written()
}

// wait_written waits until the writer has closed the connection.
fn (mut c WsConnection) wait_written() {
	_ := <-c.written or { false }
}

// write writes what the outbox queues, until the queue is empty or the
// connection closes.
fn (mut c WsConnection) write() {
	if c.drain() {
		return
	}
	c.out.finished()
	// Shutting down wakes the reader blocked in a read, which closing
	// alone doesn't.
	c.stream.shutdown()
	c.stream.close()
	c.written.close()
}

// drain writes what the outbox queues until the queue is empty, and
// reports true, or until the connection must close, and reports false.
fn (mut c WsConnection) drain() bool {
	for {
		taken := c.out.take() or { return true }
		match taken.state {
			.ended {
				if taken.final.len > 0 {
					c.stream.set_write_deadline(time.now().add(write_timeout))
					c.stream.write(taken.final) or {}
				}
				return false
			}
			.closing {
				if !c.flush(taken.frames) {
					return false
				}
				c.flush([close_frame])
				return false
			}
			.open {
				if !c.flush(taken.frames) {
					return false
				}
			}
		}
	}
	return false
}

// flush writes frames to the connection in one write.
fn (mut c WsConnection) flush(frames [][]u8) bool {
	c.stream.set_write_deadline(time.now().add(write_timeout))
	if c.out.dropped() {
		return false
	}
	mut total := 0
	for f in frames {
		total += f.len
	}
	mut buf := []u8{cap: total}
	for f in frames {
		buf << f
	}
	c.stream.write(buf) or { return false }
	return true
}

// receive handles one message from the browser, and reports whether to
// keep reading.
fn (mut c WsConnection) receive(text []u8) bool {
	now := time.now()
	c.touch(now, false)
	if mut w := c.rate {
		allowed := w.allows(now)
		c.rate = w
		if !allowed {
			c.out.send(PusherError.rate_limited.frame())
			if w.limit.terminate {
				c.out.close()
				return false
			}
			return true
		}
	}
	m := parse(text.bytestr())
	mut failure := PusherError.invalid_message
	if !m.invalid {
		failure = c.handle(m)
	}
	if failure != .none_ {
		c.session.app.log.record(Activity{
			kind:   .failed
			socket: c.session.id
			err:    failure
		})
		c.out.send(failure.frame())
	}
	return true
}

fn (mut c WsConnection) handle(m &Incoming) PusherError {
	match m.kind {
		.ping {
			c.out.send(pong_frame)
		}
		.established {
			c.out.send(connection_established(c.session.id, c.session.app.settings.activity_timeout))
		}
		.subscribe {
			return c.session.subscribe(m)
		}
		.unsubscribe {
			c.session.unsubscribe(m.channel)
		}
		.client_event {
			return c.session.whisper(m)
		}
		else {}
	}
	return .none_
}

fn (mut c WsConnection) touch(now time.Time, control_frame bool) {
	c.active = now
	c.pinged = false
	c.control_frames = c.control_frames || control_frame
}

fn (mut c WsConnection) ping(payload []u8) {
	c.touch(time.now(), true)
	c.out.send(control(op_pong, payload))
}

fn (mut c WsConnection) pong() {
	c.touch(time.now(), true)
}

// expired pings a connection that has been silent for the ping interval,
// and closes one that stays silent as long again. The read deadline only
// moves when it passes, so a busy connection doesn't move it for each
// message.
fn (mut c WsConnection) expired() bool {
	now := time.now()
	due := c.active.add(c.interval)
	if now < due {
		c.stream.set_read_deadline(due)
		return true
	}
	if c.pinged {
		c.out.send(PusherError.pong_not_received.frame())
		c.out.close()
		return false
	}
	c.pinged = true
	c.active = now
	if c.control_frames {
		c.out.send(control(op_ping, []u8{}))
	} else {
		c.out.send(ping_frame)
	}
	c.stream.set_read_deadline(now.add(c.interval))
	return true
}

// Window counts a connection's messages in the current rate limit
// window, which starts with its first message.
struct Window {
	limit config.ReverbRateLimit
mut:
	started  time.Time
	attempts int
}

fn (mut w Window) allows(now time.Time) bool {
	if now >= w.started.add(w.limit.decay) {
		w.started = now
		w.attempts = 0
	}
	if w.attempts >= w.limit.max_attempts {
		return false
	}
	w.attempts++
	return true
}

// allows reports whether a connection from origin may connect. A * in an
// allowed origin matches any run of characters in the origin's host.
fn allows(allowed []string, origin string) bool {
	if '*' in allowed {
		return true
	}
	if origin == '' {
		return false
	}
	parsed := urllib.parse(origin) or { return false }
	host := parsed.hostname().to_lower()
	if host == '' {
		return false
	}
	for pattern in allowed {
		if matches(pattern.to_lower(), host) {
			return true
		}
	}
	return false
}

fn matches(pattern string, value string) bool {
	if !pattern.contains('*') {
		return pattern == value
	}
	prefix := pattern.all_before('*')
	rest := pattern.all_after('*')
	if !value.starts_with(prefix) {
		return false
	}
	remaining := value[prefix.len..]
	for start in 0 .. remaining.len + 1 {
		if matches(rest, remaining[start..]) {
			return true
		}
	}
	return false
}
