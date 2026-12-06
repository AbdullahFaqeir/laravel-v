module reverb

import time

// The messages the server sends over a connection, in the Pusher
// protocol's format. An event's data is itself JSON, encoded as a string
// inside the message, which is how Pusher clients such as pusher-js read
// it.

const ping_frame = text_frame('{"event":"pusher:ping"}')
const pong_frame = text_frame('{"event":"pusher:pong"}')
const close_frame = closing(0)

// JsonObject writes a JSON object's members.
struct JsonObject {
mut:
	b       string = '{'
	members int
}

// key starts the member name, whose value the caller appends to o.b.
fn (mut o JsonObject) key(name string) {
	if o.members > 0 {
		o.b += ','
	}
	o.members++
	o.b += quote(name) + ':'
}

fn (o &JsonObject) end() string {
	return o.b + '}'
}

// internal_event encodes one of the server's own messages, whose data is
// JSON encoded as a string, on channel, or on no channel when it's empty.
fn internal_event(event string, data string, channel string) []u8 {
	mut b := '{"event":"' + event + '","data":' + quote(data)
	if channel != '' {
		b += ',"channel":' + quote(channel)
	}
	return text_frame(b + '}')
}

fn connection_established(socket string, activity_timeout time.Duration) []u8 {
	data := '{"socket_id":"' + socket + '","activity_timeout":' +
		int(activity_timeout / time.second).str() + '}'
	return internal_event('pusher:connection_established', data, '')
}

// subscription_succeeded answers a subscription, with the channel's data
// already encoded as JSON.
fn subscription_succeeded(channel string, data string) []u8 {
	return internal_event('pusher_internal:subscription_succeeded', data, channel)
}

// subscription_error answers a subscription that the server refuses
// without closing the connection, such as one over the connection's
// channel limit.
fn subscription_error(channel string, kind string, message string) []u8 {
	return internal_event('pusher:subscription_error', '{"type":"' + kind + '","error":"' + message +
		'","status":4300}', channel)
}

// cache_miss answers a subscription to a cache channel that has no event
// to replay yet.
fn cache_miss(channel string) []u8 {
	return text_frame('{"event":"pusher:cache_miss","channel":' + quote(channel) + '}')
}

// member_added tells a presence channel's members about a new member,
// whose channel_data the subscription carried.
fn member_added(channel string, channel_data string) []u8 {
	return internal_event('pusher_internal:member_added', channel_data, channel)
}

fn member_removed(channel string, user_id string) []u8 {
	return internal_event('pusher_internal:member_removed', '{"user_id":' + user_id + '}',
		channel)
}

// encode_event encodes an event the application published, whose name and
// data are JSON strings as the application sent them.
fn encode_event(name string, data string, channel string) []u8 {
	return text_frame('{"event":' + name + ',"data":' + data + ',"channel":' + quote(channel) +
		'}')
}

// client_event encodes a client event, which carries its data as JSON
// rather than as an encoded string, with the sender's presence user ID
// when it has one.
fn client_event(name string, channel string, data string, user_id string) []u8 {
	mut o := JsonObject{}
	o.key('event')
	o.b += quote(name)
	o.key('channel')
	o.b += quote(channel)
	o.key('data')
	o.b += if data == '' { 'null' } else { data }
	if user_id != '' {
		o.key('user_id')
		o.b += user_id
	}
	return text_frame(o.end())
}

// PusherError is an error the server reports to a connection with a
// pusher:error message. Codes from 4000 to 4099 tell Pusher clients not to
// reconnect, and codes from 4200 to 4299 tell them to reconnect at once.
// none_ is no error.
enum PusherError {
	none_
	// unknown_application: the connection named an application key the
	// server doesn't serve.
	unknown_application
	// over_connection_quota: the application already holds its maximum
	// number of connections.
	over_connection_quota
	// unauthorized: the subscription's auth signature doesn't match the
	// channel.
	unauthorized
	// origin_not_allowed: the connection's Origin isn't one of the
	// application's allowed origins.
	origin_not_allowed
	// not_a_member: the connection sent a client event to a channel it
	// isn't subscribed to.
	not_a_member
	// invalid_message: the message isn't JSON, or lacks the fields its
	// event needs.
	invalid_message
	// pong_not_received: the connection didn't answer the server's ping.
	pong_not_received
	// client_events_disabled: the application doesn't take client events.
	client_events_disabled
	// rate_limited: the connection sent more messages than its rate limit
	// allows.
	rate_limited
}

fn (e PusherError) code() int {
	return match e {
		.unknown_application { 4001 }
		.over_connection_quota { 4004 }
		.unauthorized, .origin_not_allowed, .not_a_member { 4009 }
		.invalid_message { 4200 }
		.pong_not_received { 4201 }
		else { 4301 }
	}
}

fn (e PusherError) message() string {
	return match e {
		.unknown_application { 'Application does not exist' }
		.over_connection_quota { 'Application is over connection quota' }
		.unauthorized { 'Connection is unauthorized' }
		.origin_not_allowed { 'Origin not allowed' }
		.not_a_member { 'The client is not a member of the specified channel.' }
		.invalid_message { 'Invalid message format' }
		.pong_not_received { 'Pong reply not received in time' }
		.client_events_disabled { 'The app does not have client messaging enabled.' }
		else { 'Rate limit exceeded' }
	}
}

// frame returns the error's pusher:error message.
fn (e PusherError) frame() []u8 {
	return internal_event('pusher:error', '{"code":${e.code()},"message":"${e.message()}"}',
		'')
}
