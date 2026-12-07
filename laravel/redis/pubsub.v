module redis

import context
import sync
import time

// Message is a message a Subscription received.
pub struct Message {
pub:
	// channel is the channel the message was published on.
	channel string
	// pattern is the pattern the channel matched, for a pattern
	// subscription, or ''.
	pattern string
	// payload is the message as it was published.
	payload string
}

// Subscription listens to Redis pub/sub channels on a connection of its
// own, as go-redis's PubSub does: subscribe returns one, channel delivers
// its messages, and close unsubscribes and closes its connection. When
// the connection is lost, it connects again and subscribes again; Redis
// keeps no messages for a subscriber that isn't connected, so the
// messages published meanwhile are lost.
@[heap]
pub struct Subscription {
	opts Options
mut:
	mu       &sync.Mutex = sync.new_mutex()
	conn     ?&Conn
	channels []string
	patterns []string
	messages chan Message
	started  bool
	closed   bool
	ctx      context.Context
	cancel   context.CancelFn = unsafe { nil }
	stopped  chan bool
}

// publish posts message on a channel, and returns how many subscribers
// received it.
pub fn (mut c Client) publish(ctx context.Context, channel string, message string) !i64 {
	return c.do(ctx, 'PUBLISH', channel, message)!.int()
}

// subscribe listens to the channels on a connection of its own:
//
//	mut subscription := redis.from(ctx).subscribe(ctx, 'orders')
//	defer {
//		subscription.close()
//	}
//	messages := subscription.channel()
//	for {
//		select {
//			message := <-messages {
//				// Handle message.payload...
//			}
//			_ := <-done {
//				return
//			}
//		}
//	}
//
// It connects at once; a connection that fails is tried again while the
// subscription waits for messages.
pub fn (mut c Client) subscribe(ctx context.Context, channels ...string) &Subscription {
	mut s := c.new_subscription()
	s.subscribe(ctx, ...channels) or {}
	return s
}

// psubscribe listens to every channel that matches one of the glob
// patterns, such as 'users.*', on a connection of its own.
pub fn (mut c Client) psubscribe(ctx context.Context, patterns ...string) &Subscription {
	mut s := c.new_subscription()
	s.psubscribe(ctx, ...patterns) or {}
	return s
}

// new_subscription returns a subscription to a server of the client's: a
// cluster sends every node's messages to all its nodes, so any seed will do.
fn (mut c Client) new_subscription() &Subscription {
	mut opts := Options{}
	if node := c.node {
		opts = node.opts
	} else if cluster := c.cluster {
		if cluster.seeds.len > 0 {
			opts = cluster.seeds[0]
		}
	}
	mut ctx, cancel := context.with_cancel(mut context.background())
	return &Subscription{
		opts:     opts
		messages: chan Message{cap: 100}
		stopped:  chan bool{cap: 1}
		ctx:      ctx
		cancel:   cancel
	}
}

// subscribe adds channels to the subscription.
pub fn (mut s Subscription) subscribe(ctx context.Context, channels ...string) ! {
	s.change(ctx, 'SUBSCRIBE', channels, true, false)!
}

// psubscribe adds patterns to the subscription.
pub fn (mut s Subscription) psubscribe(ctx context.Context, patterns ...string) ! {
	s.change(ctx, 'PSUBSCRIBE', patterns, true, true)!
}

// unsubscribe stops listening to the channels.
pub fn (mut s Subscription) unsubscribe(ctx context.Context, channels ...string) ! {
	s.change(ctx, 'UNSUBSCRIBE', channels, false, false)!
}

// punsubscribe stops listening to the patterns.
pub fn (mut s Subscription) punsubscribe(ctx context.Context, patterns ...string) ! {
	s.change(ctx, 'PUNSUBSCRIBE', patterns, false, true)!
}

// change records names as listened to or not, and sends the command on the
// connection, connecting first when there is none.
fn (mut s Subscription) change(ctx context.Context, command string, names []string, add bool, patterns bool) ! {
	if names.len == 0 {
		return
	}
	s.mu.lock()
	if s.closed {
		s.mu.unlock()
		return Closed{}
	}
	mut list := if patterns { s.patterns.clone() } else { s.channels.clone() }
	for name in names {
		if add && name !in list {
			list << name
		} else if !add {
			list = list.filter(it != name)
		}
	}
	if patterns {
		s.patterns = list
	} else {
		s.channels = list
	}
	conn := s.conn
	s.mu.unlock()
	if mut c := conn {
		mut args := [command]
		args << names
		c.write_all(encode(args))!
		return
	}
	s.connect(ctx)!
}

// connect opens the subscription's connection and subscribes to what it
// listens to.
fn (mut s Subscription) connect(ctx context.Context) ! {
	mut conn := dial(ctx, s.opts)!
	node := Node{
		opts: s.opts
	}
	node.handshake(ctx, mut conn) or {
		conn.close()
		return err
	}
	s.mu.lock()
	if s.closed {
		s.mu.unlock()
		conn.close()
		return Closed{}
	}
	mut out := []u8{}
	if s.channels.len > 0 {
		mut args := ['SUBSCRIBE']
		args << s.channels
		out << encode(args)
	}
	if s.patterns.len > 0 {
		mut args := ['PSUBSCRIBE']
		args << s.patterns
		out << encode(args)
	}
	s.conn = conn
	s.mu.unlock()
	if out.len > 0 {
		conn.write_all(out) or {
			s.drop(conn)
			return err
		}
	}
}

// drop closes a connection that failed, so the next read connects again.
fn (mut s Subscription) drop(conn &Conn) {
	s.mu.lock()
	if current := s.conn {
		if voidptr(current) == voidptr(conn) {
			s.conn = none
		}
	}
	s.mu.unlock()
	mut c := unsafe { conn }
	c.close()
}

// channel returns the channel the subscription's messages arrive on. It
// holds up to 100 messages that haven't been received, and closes when
// the subscription does.
pub fn (mut s Subscription) channel() chan Message {
	s.mu.lock()
	if !s.started && !s.closed {
		s.started = true
		spawn s.listen()
	}
	s.mu.unlock()
	return s.messages
}

// listen reads the subscription's messages until it closes.
fn (mut s Subscription) listen() {
	defer {
		s.stopped <- true
	}
	mut failures := 0
	for {
		s.mu.lock()
		closed := s.closed
		conn := s.conn
		s.mu.unlock()
		if closed {
			return
		}
		mut c := conn or {
			if failures > 0 {
				// Waits a little longer after each failure, up to a second.
				wait := time.Duration(i64(if failures < 20 { failures } else { 20 }) * 50 * time.millisecond)
				time.sleep(wait)
			}
			s.connect(s.ctx) or {
				failures++
				continue
			}
			failures = 0
			continue
		}
		d := Deadline{
			ctx: s.ctx
			at:  time.now().add(time.hour)
		}
		value, _ := c.read_reply(d) or {
			s.drop(c)
			failures++
			continue
		}
		failures = 0
		if message := message_of(value) {
			if !s.deliver(message) {
				return
			}
		}
	}
}

// message_of reads a message out of a pub/sub reply; other replies, such
// as a subscription's confirmation, are none.
fn message_of(value Value) ?Message {
	parts := value.strings() or { return none }
	if parts.len == 3 && parts[0] == 'message' {
		return Message{
			channel: parts[1]
			payload: parts[2]
		}
	}
	if parts.len == 4 && parts[0] == 'pmessage' {
		return Message{
			pattern: parts[1]
			channel: parts[2]
			payload: parts[3]
		}
	}
	return none
}

// deliver sends a message on the subscription's channel, and false when
// the subscription closed first.
fn (mut s Subscription) deliver(message Message) bool {
	for {
		select {
			s.messages <- message {
				return true
			}
			50 * time.millisecond {
				s.mu.lock()
				closed := s.closed
				s.mu.unlock()
				if closed {
					return false
				}
			}
		}
	}
	return false
}

// close unsubscribes, closes the subscription's connection and then its
// channel.
pub fn (mut s Subscription) close() {
	s.mu.lock()
	if s.closed {
		s.mu.unlock()
		return
	}
	s.closed = true
	started := s.started
	conn := s.conn
	s.conn = none
	s.mu.unlock()
	cancel := s.cancel
	cancel()
	if started {
		_ := <-s.stopped
	}
	if mut c := conn {
		c.close()
	}
	s.messages.close()
}
