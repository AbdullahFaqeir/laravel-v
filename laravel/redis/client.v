module redis

import context
import crypto.sha1
import sync
import time
import laravel.tracing

// Client sends commands to one Redis server, or to the nodes of a cluster,
// keeping idle connections for the next command. It may be used from many
// threads at once.
@[heap]
pub struct Client {
mut:
	mu      &sync.Mutex = sync.new_mutex()
	node    ?&Node
	cluster ?&Cluster
	closed  bool
}

// Node is one server and its idle connections.
@[heap]
struct Node {
	opts Options
mut:
	mu     &sync.Mutex = sync.new_mutex()
	idle   []&Conn
	closed bool
}

// new_client returns a client of the server opts describe. It connects on
// its first command.
pub fn new_client(opts Options) &Client {
	return &Client{
		node: &Node{
			opts: opts
		}
	}
}

// Reply is one command's reply in a pipeline: its value, or its error.
pub struct Reply {
pub:
	value Value = Value(Null{})
	err   ?IError
}

// SetArgs are SET's options.
@[params]
pub struct SetArgs {
pub:
	// ttl is how long the key lives; zero keeps it until it's deleted.
	ttl time.Duration
	// mode is NX, to set a key that doesn't exist, or XX, one that does.
	mode string
}

// do sends a command, such as do(ctx, 'HSET', 'user:1', 'name', 'Taylor'),
// and returns its reply. A nil reply is NilReply, and an error reply a
// ServerError.
pub fn (mut c Client) do(ctx context.Context, args ...string) !Value {
	return c.command(ctx, 0, args)
}

// do_blocking sends a command that may wait up to block on the server, such
// as BLPOP, waiting for its reply that much longer.
pub fn (mut c Client) do_blocking(ctx context.Context, block time.Duration, args ...string) !Value {
	return c.command(ctx, block, args)
}

fn (mut c Client) command(ctx context.Context, block time.Duration, args []string) !Value {
	if args.len == 0 {
		return error('redis: a command needs a name')
	}
	mut span := c.start_span(ctx, args[0].to_upper())
	value := c.route(ctx, block, args) or {
		span.end(err)
		return err
	}
	if value is Null && !returns_null_quietly(args[0]) {
		span.end(none)
		return NilReply{}
	}
	span.end(none)
	return value
}

// returns_null_quietly is a command whose nil reply is a value, not
// NilReply: a script's or a transaction's.
fn returns_null_quietly(name string) bool {
	return name.to_upper() in ['EVAL', 'EVALSHA', 'EXEC']
}

fn (mut c Client) route(ctx context.Context, block time.Duration, args []string) !Value {
	if c.is_closed() {
		return Closed{}
	}
	if mut cluster := c.cluster {
		return cluster.do(ctx, block, args)
	}
	mut node := c.node or { return Closed{} }
	return node.do(ctx, block, args)
}

fn (mut c Client) is_closed() bool {
	c.mu.lock()
	defer {
		c.mu.unlock()
	}
	return c.closed
}

// pipeline sends commands together and returns their replies in order; it
// fails only when the connection does.
pub fn (mut c Client) pipeline(ctx context.Context, commands [][]string) ![]Reply {
	mut span := c.start_span(ctx, 'PIPELINE')
	replies := c.pipe(ctx, commands, false) or {
		span.end(err)
		return err
	}
	span.end(none)
	return replies
}

// tx runs commands as a transaction, in MULTI and EXEC, and returns their
// replies.
pub fn (mut c Client) tx(ctx context.Context, commands [][]string) ![]Reply {
	mut span := c.start_span(ctx, 'MULTI')
	replies := c.pipe(ctx, commands, true) or {
		span.end(err)
		return err
	}
	span.end(none)
	return replies
}

fn (mut c Client) pipe(ctx context.Context, commands [][]string, transaction bool) ![]Reply {
	if c.is_closed() {
		return Closed{}
	}
	if mut cluster := c.cluster {
		return cluster.pipe(ctx, commands, transaction)
	}
	mut node := c.node or { return Closed{} }
	return node.pipe(ctx, commands, transaction)
}

// close closes the client's connections; its commands then fail with
// Closed.
pub fn (mut c Client) close() ! {
	c.mu.lock()
	c.closed = true
	c.mu.unlock()
	if mut cluster := c.cluster {
		cluster.close()
	}
	if mut node := c.node {
		node.close()
	}
}

// db is the database the client selects; 0 for a cluster.
pub fn (c &Client) db() int {
	if node := c.node {
		return node.opts.db
	}
	return 0
}

// options are the client's server's options; a cluster's first seed's.
pub fn (c &Client) options() Options {
	if node := c.node {
		return node.opts
	}
	if cluster := c.cluster {
		return cluster.seeds[0]
	}
	return Options{}
}

// is_cluster reports whether the client is a cluster's.
pub fn (c &Client) is_cluster() bool {
	return c.cluster != none
}

// Commands go-redis names, as their replies are read most.

pub fn (mut c Client) ping(ctx context.Context) ! {
	c.do(ctx, 'PING')!
}

// get returns the string at key, or NilReply when there's none.
pub fn (mut c Client) get(ctx context.Context, key string) !string {
	return c.do(ctx, 'GET', key)!.text()
}

// set stores value at key, for ttl when it's more than zero.
pub fn (mut c Client) set(ctx context.Context, key string, value string, ttl time.Duration) ! {
	c.set_args(ctx, key, value, ttl: ttl)!
}

// set_args stores value at key with SET's options. NX or XX that didn't
// set is NilReply.
pub fn (mut c Client) set_args(ctx context.Context, key string, value string, args SetArgs) ! {
	c.do(ctx, ...set_command(key, value, args))!
}

// set_command is the SET command for set_args, as go-redis writes it.
fn set_command(key string, value string, args SetArgs) []string {
	mut command := ['SET', key, value]
	if args.ttl > 0 {
		if args.ttl < time.second || args.ttl % time.second != 0 {
			command << ['PX', i64(args.ttl / time.millisecond).str()]
		} else {
			command << ['EX', i64(args.ttl / time.second).str()]
		}
	}
	if args.mode != '' {
		command << args.mode.to_upper()
	}
	return command
}

pub fn (mut c Client) del(ctx context.Context, keys ...string) !i64 {
	mut command := ['DEL']
	command << keys
	return c.do(ctx, ...command)!.int()
}

pub fn (mut c Client) exists(ctx context.Context, keys ...string) !i64 {
	mut command := ['EXISTS']
	command << keys
	return c.do(ctx, ...command)!.int()
}

pub fn (mut c Client) incr(ctx context.Context, key string) !i64 {
	return c.do(ctx, 'INCR', key)!.int()
}

pub fn (mut c Client) incr_by(ctx context.Context, key string, by i64) !i64 {
	return c.do(ctx, 'INCRBY', key, by.str())!.int()
}

pub fn (mut c Client) expire(ctx context.Context, key string, ttl time.Duration) !bool {
	return c.do(ctx, 'PEXPIRE', key, i64(ttl / time.millisecond).str())!.int()! == 1
}

// pttl returns how long key lives: -1 when it doesn't expire, and -2 when
// there's no key, as Redis answers.
pub fn (mut c Client) pttl(ctx context.Context, key string) !time.Duration {
	ms := c.do(ctx, 'PTTL', key)!.int()!
	if ms < 0 {
		return time.Duration(ms)
	}
	return ms * time.millisecond
}

pub fn (mut c Client) keys(ctx context.Context, pattern string) ![]string {
	return c.do(ctx, 'KEYS', pattern)!.strings()
}

pub fn (mut c Client) flush_db(ctx context.Context) ! {
	c.do(ctx, 'FLUSHDB')!
}

// blpop waits up to timeout for a value on one of the lists and returns
// the list's key and the value, or NilReply when none came.
pub fn (mut c Client) blpop(ctx context.Context, timeout time.Duration, keys ...string) !(string, string) {
	mut command := ['BLPOP']
	command << keys
	command << seconds(timeout)
	popped := c.do_blocking(ctx, timeout, ...command)!.strings()!
	if popped.len != 2 {
		return NilReply{}
	}
	return popped[0], popped[1]
}

fn seconds(d time.Duration) string {
	whole := i64(d / time.second)
	ms := i64((d % time.second) / time.millisecond)
	if ms == 0 {
		return whole.str()
	}
	return '${whole}.${ms:03d}'
}

// Script is a Lua script, sent by its SHA-1 and loaded when the server
// doesn't have it.
pub struct Script {
pub:
	src  string
	hash string
}

// new_script returns a script of src.
pub fn new_script(src string) Script {
	return Script{
		src:  src
		hash: sha1.hexhash(src)
	}
}

// run runs the script with its keys and arguments, as EVALSHA, or EVAL
// when the server lacks it.
pub fn (s Script) run(ctx context.Context, mut c Client, keys []string, args ...string) !Value {
	mut command := ['EVALSHA', s.hash, keys.len.str()]
	command << keys
	command << args
	return c.do(ctx, ...command) or {
		if err is ServerError && err.prefix() == 'NOSCRIPT' {
			command[0] = 'EVAL'
			command[1] = s.src
			return c.do(ctx, ...command)
		}
		return err
	}
}

// The single server's connections.

fn (mut n Node) take(ctx context.Context) !&Conn {
	n.mu.lock()
	if n.closed {
		n.mu.unlock()
		return Closed{}
	}
	if n.idle.len > 0 {
		conn := n.idle.pop()
		n.mu.unlock()
		return conn
	}
	n.mu.unlock()
	mut conn := dial(ctx, n.opts)!
	n.handshake(ctx, mut conn) or {
		conn.close()
		return err
	}
	return conn
}

// handshake logs in and selects the database on a new connection, outside
// the traces.
fn (n &Node) handshake(ctx context.Context, mut conn Conn) ! {
	mut commands := [][]string{}
	if n.opts.password != '' {
		if n.opts.username != '' {
			commands << ['AUTH', n.opts.username, n.opts.password]
		} else {
			commands << ['AUTH', n.opts.password]
		}
	}
	if n.opts.db != 0 {
		commands << ['SELECT', n.opts.db.str()]
	}
	if n.opts.client_name != '' {
		commands << ['CLIENT', 'SETNAME', n.opts.client_name]
	}
	if commands.len == 0 {
		return
	}
	mut out := []u8{}
	for command in commands {
		out << encode(command)
	}
	conn.write_all(out)!
	d := deadline_for(ctx, n.opts.read_timeout)
	for _ in commands {
		_, failed := conn.read_reply(d)!
		if e := failed {
			return e
		}
	}
}

fn (mut n Node) give(mut conn Conn) {
	n.mu.lock()
	defer {
		n.mu.unlock()
	}
	if conn.broken || n.closed || conn.pos != conn.buf.len {
		conn.close()
		return
	}
	conn.buf.clear()
	conn.pos = 0
	n.idle << conn
}

fn (mut n Node) do(ctx context.Context, block time.Duration, args []string) !Value {
	mut conn := n.take(ctx)!
	conn.write_all(encode(args)) or {
		n.give(mut conn)
		return err
	}
	d := deadline_for(ctx, n.opts.read_timeout + block)
	value, failed := conn.read_reply(d) or {
		n.give(mut conn)
		return err
	}
	n.give(mut conn)
	if e := failed {
		return e
	}
	return value
}

fn (mut n Node) pipe(ctx context.Context, commands [][]string, transaction bool) ![]Reply {
	mut conn := n.take(ctx)!
	mut out := []u8{}
	if transaction {
		out << encode(['MULTI'])
	}
	for command in commands {
		out << encode(command)
	}
	if transaction {
		out << encode(['EXEC'])
	}
	conn.write_all(out) or {
		n.give(mut conn)
		return err
	}
	d := deadline_for(ctx, n.opts.read_timeout)
	mut replies := []Reply{}
	if transaction {
		// +OK for MULTI, +QUEUED for each command, then EXEC's array.
		for _ in 0 .. commands.len + 1 {
			_, failed := conn.read_reply(d) or {
				n.give(mut conn)
				return err
			}
			if e := failed {
				if !(e is ServerError) {
					n.give(mut conn)
					return e
				}
			}
		}
		value, failed := conn.read_reply(d) or {
			n.give(mut conn)
			return err
		}
		n.give(mut conn)
		if e := failed {
			if value !is []Value {
				return e
			}
		}
		results := value.list()!
		for item in results {
			replies << Reply{
				value: item
			}
		}
		return replies
	}
	for _ in commands {
		value, failed := conn.read_reply(d) or {
			n.give(mut conn)
			return err
		}
		replies << Reply{
			value: value
			err:   failed
		}
	}
	n.give(mut conn)
	return replies
}

fn (mut n Node) close() {
	n.mu.lock()
	n.closed = true
	mut idle := n.idle.clone()
	n.idle.clear()
	n.mu.unlock()
	for mut conn in idle {
		conn.close()
	}
}

// Spans.

const span_key = 'laravel.redis.span'

struct CommandSpan {
mut:
	span ?tracing.Span
}

fn (c &Client) start_span(ctx context.Context, operation string) CommandSpan {
	mut tracer := tracing.child(ctx) or { return CommandSpan{} }
	if _ := ctx.value(span_key) {
		return CommandSpan{}
	}
	opts := c.options()
	mut attrs := [
		tracing.Attr{'db.system.name', 'redis'},
		tracing.Attr{'db.operation.name', operation},
		tracing.Attr{'db.namespace', c.db().str()},
	]
	if opts.network == 'unix' {
		attrs << tracing.Attr{'server.address', opts.addr}
	} else if opts.host != '' {
		attrs << tracing.Attr{'server.address', opts.host}
		if opts.port > 0 {
			attrs << tracing.int_attr('server.port', opts.port)
		}
	}
	_, span := tracer.start(ctx, operation, .client, time.now(), attrs)
	return CommandSpan{
		span: span
	}
}

fn (mut s CommandSpan) end(err ?IError) {
	mut span := s.span or { return }
	if e := err {
		if e is NilReply {
			span.end(none)
			return
		}
		if e is ServerError {
			code := e.trace_summary().kind
			if code != '_OTHER' {
				span.set(tracing.Attr{'db.response.status_code', code})
			}
		}
		span.end(e)
		return
	}
	span.end(none)
}
