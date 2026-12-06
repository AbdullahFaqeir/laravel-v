module reverb

import crypto.hmac
import crypto.sha256
import hash.fnv1a
import rand
import sync
import laravel.config

// One application's open connections and channels.
//
// Each channel has its own lock, held only to change its subscribers and
// queue its messages, so connections on different channels never wait for
// each other. Holding a channel's lock while queueing its messages keeps
// each change atomic: a new presence member either appears in a
// subscriber's member list or reaches it as member_added, never both, and
// the subscribers of a channel get its messages in the order the server
// handled them.

// max_channel_name is the longest channel name a connection may subscribe
// to.
const max_channel_name = 164

// shard_count is how many locks the channel map is split across, so
// connections subscribing to different channels rarely wait for each
// other.
const shard_count = 64

// Shard holds some of an application's channels behind one lock.
@[heap]
struct Shard {
mut:
	mu       &sync.Mutex = sync.new_mutex()
	channels map[string]&ChannelState
}

// Counter numbers each socket ID, so no two connections of a server share
// one, and counts an application's connections.
@[heap]
struct Counter {
mut:
	mu &sync.Mutex = sync.new_mutex()
	n  i64
}

fn (mut c Counter) add(delta i64) i64 {
	c.mu.lock()
	defer {
		c.mu.unlock()
	}
	c.n += delta
	return c.n
}

fn (mut c Counter) load() i64 {
	return c.add(0)
}

// AppState holds an application's connections and channels.
@[heap]
struct AppState {
	settings config.ReverbApp
	log      ActivityLog
mut:
	// shards hold the channels with subscribers, by name. A channel's lock
	// is only ever taken after its shard's, or with no shard locked.
	shards   []&Shard
	sequence &Counter = &Counter{}
	// connections counts the open connections.
	connections &Counter = &Counter{}
	// subscribed counts the connections subscribed to at least one channel.
	subscribed &Counter = &Counter{}
}

fn new_app(settings config.ReverbApp, log ActivityLog, sequence &Counter) &AppState {
	mut a := &AppState{
		settings: settings
		log:      log
		sequence: sequence
	}
	for _ in 0 .. shard_count {
		a.shards << &Shard{}
	}
	return a
}

fn (a &AppState) shard(name string) &Shard {
	return a.shards[fnv1a.sum64_string(name) % u64(shard_count)]
}

// new_socket_id returns an ID in the digits.digits form that Pusher
// clients send back in X-Socket-ID: a random number, then a sequence
// number.
fn (mut a AppState) new_socket_id() string {
	return '${rand.u64n(1_000_000_000) or { 0 } + 1}.${a.sequence.add(1)}'
}

// open admits a new connection, whose messages go to out, and queues its
// pusher:connection_established message.
fn (mut a AppState) open(mut out Outbox) !&SocketSession {
	limit := i64(a.settings.max_connections)
	if limit > 0 {
		a.connections.mu.lock()
		if a.connections.n >= limit {
			a.connections.mu.unlock()
			return error_with_code('over quota', int(PusherError.over_connection_quota))
		}
		a.connections.n++
		a.connections.mu.unlock()
	} else {
		a.connections.add(1)
	}
	s := &SocketSession{
		app: a
		id:  a.new_socket_id()
		out: out
	}
	out.send(connection_established(s.id, a.settings.activity_timeout))
	a.log.record(Activity{
		kind:   .opened
		socket: s.id
	})
	return s
}

// enter runs f on the channel named name, which it makes if it doesn't
// exist, and returns the channel.
fn (a &AppState) enter(name string, f fn (mut ch ChannelState)) &ChannelState {
	mut sh := unsafe { a.shard(name) }
	sh.mu.lock()
	existing := sh.channels[name] or {
		fresh := new_channel(name)
		sh.channels[name] = fresh
		fresh
	}
	mut ch := unsafe { existing }
	// Lock the channel before the shard lets go of it, so it can't be
	// forgotten first.
	ch.mu.lock()
	sh.mu.unlock()
	f(mut ch)
	ch.mu.unlock()
	return ch
}

// with runs f on the channel named name, if it has subscribers, and
// reports whether it did.
fn (a &AppState) with(name string, f fn (mut ch ChannelState)) bool {
	mut sh := unsafe { a.shard(name) }
	sh.mu.lock()
	found := sh.channels[name] or {
		sh.mu.unlock()
		return false
	}
	sh.mu.unlock()
	mut ch := unsafe { found }
	ch.mu.lock()
	defer {
		ch.mu.unlock()
	}
	if ch.empty() {
		return false
	}
	f(mut ch)
	return true
}

// leave removes socket from ch, telling its other members when a presence
// member's last connection leaves, and forgets the channel once it's
// empty.
fn (a &AppState) leave(socket string, ch_ &ChannelState) {
	mut ch := unsafe { ch_ }
	ch.mu.lock()
	if left := ch.unsubscribe(socket) {
		ch.broadcast(member_removed(ch.name, left), '')
	}
	empty := ch.empty()
	ch.mu.unlock()
	if !empty {
		return
	}
	// Lock the shard first, as everything else does, then check the
	// channel is still empty and wasn't forgotten and replaced already.
	mut sh := unsafe { a.shard(ch.name) }
	sh.mu.lock()
	defer {
		sh.mu.unlock()
	}
	current := sh.channels[ch.name] or { return }
	if voidptr(current) != voidptr(ch) {
		return
	}
	ch.mu.lock()
	if ch.empty() {
		sh.channels.delete(ch.name)
	}
	ch.mu.unlock()
}

// each calls f on each channel with its lock held, locking one shard at a
// time.
fn (a &AppState) each(f fn (mut ch ChannelState)) {
	for sh_ in a.shards {
		mut sh := unsafe { sh_ }
		sh.mu.lock()
		for _, ch_ in sh.channels {
			mut ch := unsafe { ch_ }
			ch.mu.lock()
			f(mut ch)
			ch.mu.unlock()
		}
		sh.mu.unlock()
	}
}

// authorize checks a private or presence subscription's signature, which
// the application's channel authorization endpoint made with the secret.
fn (a &AppState) authorize(socket string, m &Incoming) PusherError {
	signature := if m.auth.contains(':') { m.auth.all_after(':') } else { m.auth }
	mut signed := socket + ':' + m.channel
	if m.has_channel_data {
		signed += ':' + m.channel_data
	}
	expected := hmac.new(a.settings.secret.bytes(), signed.bytes(), sha256.sum, sha256.block_size).hex()
	if !hmac.equal(expected.bytes(), signature.bytes()) {
		return .unauthorized
	}
	return .none_
}

// publish sends an event the application published to the subscribers of
// each channel, except the connection with the socket ID except. name and
// data are JSON strings, as the application sent them.
fn (a &AppState) publish(event string, name string, data string, channels []string, except string) {
	// Cache channels replay the application's events, not the server's own.
	remembered := !event.starts_with('pusher_internal:')
	for target in channels {
		f := encode_event(name, data, target)
		mut recipients := &Counter{}
		if !a.with(target, fn [remembered, f, except, mut recipients] (mut ch ChannelState) {
			if remembered {
				ch.remember(f)
			}
			recipients.n = ch.broadcast(f, except)
		}) {
			continue
		}
		a.log.record(Activity{
			kind:       .published
			event:      event
			channel:    target
			recipients: int(recipients.n)
		})
	}
}

// info returns the details of each named channel.
fn (a &AppState) info(channels []string, want InfoFields) []string {
	mut details := []string{len: channels.len}
	for i, name in channels {
		mut found := &Details{}
		if !a.with(name, fn [want, mut found] (mut ch ChannelState) {
			found.text = ch.info(want)
		}) {
			details[i] = vacant_info(want)
		} else {
			details[i] = found.text
		}
	}
	return details
}

@[heap]
struct Details {
mut:
	text  string
	items []ChannelInfo
	ids   []string
	error UsersError
}

// ChannelInfo is a channel's name and its details as a JSON object.
struct ChannelInfo {
	name    string
	details string
}

// channels returns the details of each channel with subscribers whose name
// starts with prefix, by name.
fn (a &AppState) channels(prefix string, want InfoFields) []ChannelInfo {
	mut found := &Details{}
	a.each(fn [prefix, want, mut found] (mut ch ChannelState) {
		if ch.name.starts_with(prefix) && !ch.empty() {
			found.items << ChannelInfo{ch.name, ch.info(want)}
		}
	})
	mut items := found.items.clone()
	items.sort(a.name < b.name)
	return items
}

// UsersError is why a channel's users can't be listed.
enum UsersError {
	none_
	not_found
	not_presence
}

// users returns the user IDs subscribed to a presence channel.
fn (a &AppState) users(name string) ([]string, UsersError) {
	mut found := &Details{
		error: .not_found
	}
	a.with(name, fn [mut found] (mut ch ChannelState) {
		if ch.kind != .presence {
			found.error = .not_presence
			return
		}
		found.ids = ch.user_ids()
		found.error = .none_
	})
	return found.ids, found.error
}

// terminate_user closes every connection subscribed as the user user_id.
fn (a &AppState) terminate_user(user_id string) {
	a.each(fn [user_id] (mut ch ChannelState) {
		ch.close_user(user_id)
	})
}

// SocketSession is an open connection's place in its application: its socket
// ID and its subscriptions. Only the connection's reading thread uses it.
@[heap]
struct SocketSession {
mut:
	app      &AppState = unsafe { nil }
	id       string
	out      &Outbox = unsafe { nil }
	channels map[string]Membership
}

// Membership is a connection's subscription to a channel, which keeps the
// channel open.
struct Membership {
	channel &ChannelState = unsafe { nil }
	// user_id is the user ID the subscription's channel_data names.
	user_id string
}

fn (mut s SocketSession) subscribe(m &Incoming) PusherError {
	name := m.channel
	if name.runes().len > max_channel_name {
		s.out.send(subscription_error(name, 'InvalidChannelName', 'Channel name is too long'))
		return .none_
	}
	kind := kind_of(name)
	if kind != .public {
		failure := s.app.authorize(s.id, m)
		if failure != .none_ {
			return failure
		}
	}
	if name !in s.channels && s.channels.len >= s.app.settings.max_channels_per_connection {
		s.out.send(subscription_error(name, 'LimitReached', 'Connection is over channel quota'))
		return .none_
	}
	// Encode what the other members get before taking the channel's lock.
	joined := if kind == .presence {
		member_added(name, if m.channel_data != '' { m.channel_data } else { '{}' })
	} else {
		[]u8{}
	}
	sub := &Subscriber{
		socket: s.id
		out:    s.out
		member: m.member
	}
	mut out := s.out
	id := s.id
	ch := s.app.enter(name, fn [sub, mut out, name, joined, id] (mut ch ChannelState) {
		joins := ch.subscribe(sub)
		out.send(subscription_succeeded(name, ch.subscription_data()))
		if replay := ch.replay() {
			out.send(replay)
		}
		if joins && joined.len > 0 {
			ch.broadcast(joined, id)
		}
	})
	if s.channels.len == 0 {
		s.app.subscribed.add(1)
	}
	s.channels[name] = Membership{
		channel: ch
		user_id: m.member.id
	}
	s.app.log.record(Activity{
		kind:    .subscribed
		socket:  s.id
		channel: name
	})
	return .none_
}

fn (mut s SocketSession) unsubscribe(name string) {
	membership := s.channels[name] or { return }
	s.channels.delete(name)
	s.app.leave(s.id, membership.channel)
	if s.channels.len == 0 {
		s.app.subscribed.add(-1)
	}
	s.app.log.record(Activity{
		kind:    .unsubscribed
		socket:  s.id
		channel: name
	})
}

// whisper relays a client event, such as a whisper, to the channel's
// other subscribers.
fn (mut s SocketSession) whisper(m &Incoming) PusherError {
	is_member := m.channel in s.channels
	membership := s.channels[m.channel] or { Membership{} }
	match s.app.settings.client_events {
		.from_none {
			return .client_events_disabled
		}
		.from_members {
			if !is_member {
				return .not_a_member
			}
		}
		.from_all {}
	}
	// Rebuild the event, so a member can't claim another member's user ID.
	f := client_event(m.event, m.channel, m.data, membership.user_id)
	mut recipients := &Counter{}
	id := s.id
	relay := fn [f, id, mut recipients] (mut ch ChannelState) {
		ch.remember(f)
		recipients.n = ch.broadcast(f, id)
	}
	if is_member {
		mut ch := membership.channel
		ch.mu.lock()
		relay(mut ch)
		ch.mu.unlock()
	} else if !s.app.with(m.channel, relay) {
		return .none_
	}
	s.app.log.record(Activity{
		kind:       .whispered
		socket:     s.id
		event:      m.event
		channel:    m.channel
		recipients: int(recipients.n)
	})
	return .none_
}

// close unsubscribes the connection from its channels, once it has
// closed.
fn (mut s SocketSession) close() {
	if s.channels.len > 0 {
		s.app.subscribed.add(-1)
	}
	for name, membership in s.channels.clone() {
		s.channels.delete(name)
		s.app.leave(s.id, membership.channel)
	}
	s.app.connections.add(-1)
	s.app.log.record(Activity{
		kind:   .closed
		socket: s.id
	})
}
