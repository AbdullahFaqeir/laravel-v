module redis

import context
import io
import net
import net.mbedtls as ssl
import net.unix
import sync
import time

const read_slice = 25 * time.millisecond

// ssl_timeout is mbedtls's MBEDTLS_ERR_SSL_TIMEOUT.
const ssl_timeout = -0x6800

// TimedOut is a command that waited past its deadline.
pub struct TimedOut {
	Error
}

pub fn (e TimedOut) msg() string {
	return 'redis: i/o timeout'
}

// Wire is a connection, over TCP, a Unix socket or TLS.
interface Wire {
mut:
	read(mut buf []u8) !int
	write(buf []u8) !int
	close() !
	set_read_timeout(t time.Duration)
}

// Conn is a connection to one server and the bytes read from it but not
// yet used.
@[heap]
struct Conn {
mut:
	wire   Wire
	buf    []u8
	pos    int
	broken bool
	closed bool
}

// Deadline is when a command stops waiting: its context's deadline, or the
// client's read timeout.
struct Deadline {
	ctx context.Context
	at  time.Time
}

fn deadline_for(ctx context.Context, timeout time.Duration) Deadline {
	mut at := time.now().add(timeout)
	if d := ctx.deadline() {
		if d < at {
			at = d
		}
	}
	return Deadline{
		ctx: ctx
		at:  at
	}
}

fn (d Deadline) check() ! {
	mut c := d.ctx
	if c.err() !is none {
		return context.cause(d.ctx)
	}
	if time.now() >= d.at {
		return TimedOut{}
	}
}

fn (d Deadline) slice() time.Duration {
	left := d.at - time.now()
	if left < read_slice {
		return if left > 0 { left } else { time.millisecond }
	}
	return read_slice
}

// fill reads more bytes from the connection.
fn (mut c Conn) fill(d Deadline) ! {
	if c.pos > 0 && c.pos == c.buf.len {
		c.buf.clear()
		c.pos = 0
	}
	mut chunk := []u8{len: 16 * 1024}
	for {
		d.check() or {
			c.broken = true
			return err
		}
		c.wire.set_read_timeout(d.slice())
		n := c.wire.read(mut chunk) or {
			if err.code() == net.err_timed_out_code || err.code() == ssl_timeout {
				continue
			}
			c.broken = true
			return err
		}
		if n <= 0 {
			c.broken = true
			return io.Eof{}
		}
		c.buf << chunk[..n]
		return
	}
}

fn (mut c Conn) read_line(d Deadline) !string {
	for {
		for i := c.pos; i + 1 < c.buf.len; i++ {
			if c.buf[i] == `\r` && c.buf[i + 1] == `\n` {
				line := c.buf[c.pos..i].bytestr()
				c.pos = i + 2
				return line
			}
		}
		c.fill(d)!
	}
	return ''
}

fn (mut c Conn) read_bytes(n int, d Deadline) ![]u8 {
	for c.buf.len - c.pos < n + 2 {
		c.fill(d)!
	}
	data := c.buf[c.pos..c.pos + n].clone()
	c.pos += n + 2
	return data
}

// read_reply reads one reply. An error reply is returned as a
// ServerError value in the second result, so a pipeline keeps reading.
fn (mut c Conn) read_reply(d Deadline) !(Value, ?IError) {
	line := c.read_line(d)!
	if line == '' {
		c.broken = true
		return error('redis: an empty reply line')
	}
	rest := line[1..]
	match line[0] {
		`+` {
			return Value(rest), none
		}
		`-` {
			return Value(Null{}), IError(ServerError{
				message: rest
			})
		}
		`:` {
			return Value(rest.i64()), none
		}
		`$` {
			n := rest.int()
			if n < 0 {
				return Value(Null{}), none
			}
			return Value(c.read_bytes(n, d)!.bytestr()), none
		}
		`*` {
			n := rest.int()
			if n < 0 {
				return Value(Null{}), none
			}
			mut items := []Value{cap: n}
			mut first_err := ?IError(none)
			for _ in 0 .. n {
				v, e := c.read_reply(d)!
				if failed := e {
					if first_err == none {
						first_err = failed
					}
					items << Value(failed.msg())
				} else {
					items << v
				}
			}
			return Value(items), first_err
		}
		`_` {
			return Value(Null{}), none
		}
		`#` {
			return Value(i64(if rest == 't' { 1 } else { 0 })), none
		}
		`,` {
			return Value(rest), none
		}
		else {
			c.broken = true
			return error('redis: a reply of an unknown type ${go_quote(line[..1])}')
		}
	}
}

fn (mut c Conn) write_all(data []u8) ! {
	mut sent := 0
	for sent < data.len {
		n := c.wire.write(data[sent..]) or {
			c.broken = true
			return err
		}
		if n <= 0 {
			c.broken = true
			return error('redis: the connection closed')
		}
		sent += n
	}
}

// close closes the connection once: a second close could close another
// connection that has the same file descriptor by then.
fn (mut c Conn) close() {
	if c.closed {
		return
	}
	c.closed = true
	c.wire.close() or {}
}

// Dialed is a dial in progress, which a deadline may abandon.
struct Dialed {
mut:
	mu        &sync.Mutex = sync.new_mutex()
	done      bool
	abandoned bool
	wire      ?Wire
	err       ?IError
}

// dial opens a connection to the server within the dial timeout.
fn dial(ctx context.Context, opts Options) !&Conn {
	mut dialed := &Dialed{}
	spawn fn [mut dialed, opts] () {
		wire := open_wire(opts) or {
			dialed.mu.lock()
			dialed.err = err
			dialed.done = true
			dialed.mu.unlock()
			return
		}
		dialed.mu.lock()
		if dialed.abandoned {
			dialed.mu.unlock()
			mut w := wire
			w.close() or {}
			return
		}
		dialed.wire = wire
		dialed.done = true
		dialed.mu.unlock()
	}()
	d := deadline_for(ctx, opts.dial_timeout)
	for {
		dialed.mu.lock()
		if dialed.done {
			wire := dialed.wire
			failed := dialed.err
			dialed.mu.unlock()
			if w := wire {
				return &Conn{
					wire: w
				}
			}
			return failed or { error('redis: the connection failed') }
		}
		dialed.mu.unlock()
		d.check() or {
			dialed.mu.lock()
			dialed.abandoned = true
			dialed.mu.unlock()
			return err
		}
		time.sleep(time.millisecond)
	}
	return error('redis: the connection failed')
}

fn open_wire(opts Options) !Wire {
	if opts.network == 'unix' {
		conn := unix.connect_stream(opts.addr) or {
			return error('dial unix ${opts.addr}: ${err.msg()}')
		}
		return Wire(conn)
	}
	mut tcp := net.dial_tcp(opts.addr) or { return error('dial tcp ${opts.addr}: ${err.msg()}') }
	if !opts.tls {
		return Wire(tcp)
	}
	mut tls := ssl.new_ssl_conn(validate: true) or {
		tcp.close() or {}
		return err
	}
	tls.connect(mut tcp, opts.host) or {
		tcp.close() or {}
		return err
	}
	return Wire(tls)
}
