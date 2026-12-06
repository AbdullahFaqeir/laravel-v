module reverb

// The messages a connection sends to the server, parsed once as they
// arrive.

enum IncomingKind {
	// ignored is an event that isn't a pusher: or client- event, which the
	// server ignores.
	ignored
	// ping is pusher:ping, which the server answers with pusher:pong.
	ping
	// pong is pusher:pong, the answer to the server's ping.
	pong
	// established is pusher:connection_established, which the server
	// answers by repeating the handshake.
	established
	subscribe
	unsubscribe
	// client_event is a client- event for the other subscribers of a
	// channel.
	client_event
}

// Incoming is one message from a connection.
struct Incoming {
	kind    IncomingKind
	// invalid reports a message that isn't JSON, or lacks the fields its
	// event needs.
	invalid bool
	channel string
	// auth is a subscription's signature, as key:signature.
	auth string
	// channel_data is a subscription's channel_data, the JSON its
	// signature covers, and has_channel_data whether it has any.
	channel_data     string
	has_channel_data bool
	// member is who channel_data says subscribes.
	member MemberData
	// event names a client event.
	event string
	// data is a client event's data, decoded when it was sent as a JSON
	// string. It's empty when the event has none, or null.
	data string
}

// MemberData is who a subscription's channel_data says subscribes.
struct MemberData {
	// id is the user_id as the application encoded it, or empty when there's
	// none.
	id string
	// key is id as user_key compares it.
	key string
	// info is the user_info, or empty when there's none.
	info string
}

// parse parses text, decoding a data field that holds JSON as a string.
// It's invalid when it isn't a message the server reads.
fn parse(text string) Incoming {
	return parse_incoming(text) or {
		Incoming{
			invalid: true
		}
	}
}

// parse_incoming parses text, or returns none for a message that isn't
// valid. (The tuple is built in parse: V 0.5's checker refuses a tuple
// returned from an `or` block here.)
fn parse_incoming(text string) ?Incoming {
	envelope := members(text) or { return none }
	event := string_value(envelope['event'] or { '' }) or { return none }
	data := decoded(envelope['data'] or { '' })
	if event.starts_with('pusher:') {
		pusher := parse_pusher(event['pusher:'.len..], data)?
		return pusher
	}
	channel := string_value(envelope['channel'] or { '' }) or { return none }
	if data != '' && data[0] != `{` && data[0] != `[` {
		return none
	}
	if !event.starts_with('client-') {
		return Incoming{
			kind: .ignored
		}
	}
	return Incoming{
		kind:    .client_event
		event:   event
		channel: channel
		data:    data
	}
}

fn parse_pusher(event string, data string) ?Incoming {
	if data != '' && data[0] != `{` {
		return none
	}
	if event == 'ping' {
		return Incoming{
			kind: .ping
		}
	}
	if event == 'pong' {
		return Incoming{
			kind: .pong
		}
	}
	if event == 'connection_established' {
		return Incoming{
			kind: .established
		}
	}
	if event != 'subscribe' && event != 'unsubscribe' {
		return none
	}
	mut fields := map[string]string{}
	if data != '' {
		fields = members(data) or { return none }
	}
	channel := string_value(fields['channel'] or { '' }) or { return none }
	if event == 'unsubscribe' {
		return Incoming{
			kind:    .unsubscribe
			channel: channel
		}
	}
	auth := optional_string(fields['auth'] or { '' })
	channel_data := optional_string(fields['channel_data'] or { '' })
	if !auth.ok || !channel_data.ok {
		return none
	}
	mut member := MemberData{}
	if channel_data.present {
		member = parse_member(channel_data.value) or { return none }
	}
	return Incoming{
		kind:             .subscribe
		channel:          channel
		auth:             auth.value
		channel_data:     channel_data.value
		has_channel_data: channel_data.present
		member:           member
	}
}

// parse_member reads the user_id and user_info of a subscription's
// channel_data, which must be a JSON object.
fn parse_member(channel_data string) ?MemberData {
	fields := members(channel_data)?
	mut id := fields['user_id'] or { '' }
	if id != '' && id[0] == `n` {
		id = ''
	}
	mut info := fields['user_info'] or { '' }
	if info != '' && info[0] == `n` {
		info = ''
	}
	return MemberData{
		id:   id
		key:  if id != '' { user_key(id) } else { '' }
		info: info
	}
}

// user_key compares user IDs by their text, so the number 1 and the string
// "1" name the same user.
fn user_key(id string) string {
	return string_value(id) or { id }
}
