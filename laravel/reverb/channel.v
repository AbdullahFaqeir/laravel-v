module reverb

import sync

// ChannelKind decides who may subscribe to a channel, by its name's prefix.
enum ChannelKind {
	// public channels take anyone.
	public
	// private channels, whose names start with private, take connections
	// the application authorized.
	private
	// presence channels, whose names start with presence, take
	// connections the application authorized as a member, and tell
	// subscribers who else is subscribed.
	presence
}

fn kind_of(name string) ChannelKind {
	if name.starts_with('private') {
		return .private
	}
	if name.starts_with('presence') {
		return .presence
	}
	return .public
}

// Subscriber is a connection's subscription to a channel.
@[heap]
struct Subscriber {
	socket string
	out    &Outbox = unsafe { nil }
	member MemberData
}

// PresenceMember is a user subscribed to a presence channel, with their
// connections in the order they subscribed. The first stands for them.
@[heap]
struct PresenceMember {
mut:
	sockets []&Subscriber
	// joined orders the members by when they joined.
	joined u64
}

// ChannelState is a channel and its subscribers. Its lock is held only to
// change its subscribers and queue its messages, so connections on
// different channels never wait for each other.
@[heap]
struct ChannelState {
	name string
mut:
	mu   &sync.Mutex = sync.new_mutex()
	kind ChannelKind
	// caches reports whether the channel replays its latest event to new
	// subscribers, and cached is that event, empty until there's one.
	caches bool
	cached []u8

	subscribers []&Subscriber
	// index locates each socket's subscriber in subscribers.
	index map[string]int

	// members are a presence channel's members by user key.
	members map[string]&PresenceMember
	joins   u64
	// anonymous counts a presence channel's subscribers without a user ID.
	anonymous int
}

fn new_channel(name string) &ChannelState {
	mut c := &ChannelState{
		name: name
	}
	if name.starts_with('private-cache-') {
		c.kind, c.caches = .private, true
	} else if name.starts_with('presence-cache-') {
		c.kind, c.caches = .presence, true
	} else if name.starts_with('cache') {
		c.kind, c.caches = .public, true
	} else {
		c.kind = kind_of(name)
	}
	return c
}

fn (c &ChannelState) empty() bool {
	return c.subscribers.len == 0
}

// subscribe adds s, in place of a subscription its socket has already. It
// reports whether s joins a presence channel as a new member, which the
// other members are told.
fn (mut c ChannelState) subscribe(s &Subscriber) bool {
	c.unsubscribe(s.socket)
	c.index[s.socket] = c.subscribers.len
	c.subscribers << s
	if c.kind != .presence {
		return false
	}
	if s.member.id == '' {
		c.anonymous++
		return true
	}
	mut m := c.members[s.member.key] or {
		c.joins++
		fresh := &PresenceMember{
			joined: c.joins
		}
		c.members[s.member.key] = fresh
		fresh
	}
	m.sockets << s
	return m.sockets.len == 1
}

// unsubscribe removes socket's subscription. When it was a presence
// member's last connection, so the member left, it returns the member's
// user ID.
fn (mut c ChannelState) unsubscribe(socket string) ?string {
	i := c.index[socket] or { return none }
	s := c.subscribers[i]
	last := c.subscribers.len - 1
	c.subscribers[i] = c.subscribers[last]
	c.index[c.subscribers[i].socket] = i
	c.subscribers.delete(last)
	c.index.delete(socket)
	if c.kind != .presence {
		return none
	}
	if s.member.id == '' {
		c.anonymous--
		return none
	}
	mut m := c.members[s.member.key] or { return none }
	for j, other in m.sockets {
		if voidptr(other) == voidptr(s) {
			m.sockets.delete(j)
			break
		}
	}
	if m.sockets.len > 0 {
		return none
	}
	c.members.delete(s.member.key)
	return s.member.id
}

// broadcast queues f for each subscriber other than the socket except,
// and returns how many it reached.
fn (c &ChannelState) broadcast(f []u8, except string) int {
	mut skip := -1
	if except != '' {
		if i := c.index[except] {
			skip = i
		}
	}
	for i, s in c.subscribers {
		if i != skip {
			mut out := s.out
			out.send(f)
		}
	}
	if skip >= 0 {
		return c.subscribers.len - 1
	}
	return c.subscribers.len
}

// close_user asks each connection subscribed as the user key to close.
fn (c &ChannelState) close_user(key string) {
	for s in c.subscribers {
		if s.member.id != '' && s.member.key == key {
			mut out := s.out
			out.close()
		}
	}
}

// roster returns the presence members in the order they joined.
fn (c &ChannelState) roster() []&PresenceMember {
	mut list := []&PresenceMember{cap: c.members.len}
	for _, m in c.members {
		list << m
	}
	list.sort(a.joined < b.joined)
	return list
}

fn (c &ChannelState) user_ids() []string {
	return c.roster().map(it.sockets[0].member.id)
}

// subscription_data returns the data of
// pusher_internal:subscription_succeeded as JSON: a presence channel's
// members, or an empty object for other channels. A subscriber without a
// user ID makes the member list unknowable, so it's empty.
fn (c &ChannelState) subscription_data() string {
	if c.kind != .presence {
		return '{}'
	}
	roster := if c.anonymous == 0 { c.roster() } else { []&PresenceMember{} }
	mut ids := []string{}
	mut hash := []string{}
	for m in roster {
		first := m.sockets[0].member
		ids << first.id
		hash << quote(first.key) + ':' + if first.info == '' { '{}' } else { first.info }
	}
	return '{"presence":{"count":${roster.len},"ids":[' + ids.join(',') + '],"hash":{' +
		hash.join(',') + '}}}'
}

// remember keeps f for later subscribers, if this is a cache channel.
fn (mut c ChannelState) remember(f []u8) {
	if c.caches {
		c.cached = f
	}
}

// replay returns what a cache channel sends a new subscriber: its latest
// event, or a pusher:cache_miss. It's none for other channels.
fn (c &ChannelState) replay() ?[]u8 {
	if !c.caches {
		return none
	}
	if c.cached.len == 0 {
		return cache_miss(c.name)
	}
	return c.cached
}

// InfoFields are the attributes of channels that an API request asks for
// with its comma-separated info parameter.
struct InfoFields {
mut:
	occupied           bool
	user_count         bool
	subscription_count bool
	cache              bool
}

fn parse_info(info string) InfoFields {
	mut fields := InfoFields{}
	for attribute in info.split(',') {
		match attribute.trim_space() {
			'occupied' { fields.occupied = true }
			'user_count' { fields.user_count = true }
			'subscription_count' { fields.subscription_count = true }
			'cache' { fields.cache = true }
			else {}
		}
	}
	return fields
}

// info returns the channel's details that want asks for, as a JSON object.
fn (c &ChannelState) info(want InfoFields) string {
	mut o := JsonObject{}
	if want.occupied {
		o.key('occupied')
		o.b += (!c.empty()).str()
	}
	if want.user_count && c.kind == .presence {
		o.key('user_count')
		o.b += c.members.len.str()
	}
	if want.subscription_count && c.kind != .presence {
		o.key('subscription_count')
		o.b += c.subscribers.len.str()
	}
	if want.cache && c.cached.len > 0 {
		o.key('cache')
		o.b += frame_payload(c.cached).bytestr()
	}
	return o.end()
}

// vacant_info returns the details of a channel without subscribers, which
// doesn't exist.
fn vacant_info(want InfoFields) string {
	if want.occupied {
		return '{"occupied":false}'
	}
	return '{}'
}
