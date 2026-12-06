// Module broadcast sends application events to browsers over WebSockets,
// so pages update when an order ships or a teammate joins a room, after
// the Go port's broadcast package.
//
// An event broadcasts when it implements Event, with a broadcast_on
// method that returns its channels. Its JSON is the payload subscribers
// get:
//
//	struct OrderShipped {
//		order_id        i64    @[json: 'order_id']
//		tracking_number string @[json: 'tracking_number']
//		internal_note   string @[skip]
//	}
//
//	fn (e OrderShipped) broadcast_on() []broadcast.Channel {
//		return [broadcast.private('orders.${e.order_id}')]
//	}
//
// Dispatching the event with event.dispatch broadcasts it through the
// application's Broadcaster, which publishes through a Reverb server:
//
//	event.dispatch(r.ctx, OrderShipped{order_id: 42, tracking_number: 'TRACK-123'})!
//
// send broadcasts a message that isn't an event. Broadcasts go through
// the application's queue by default, so a job publishes them and tries
// again when the server is down. An event whose broadcast_now returns
// true, and send_now, publish at once and return the server's error.
// to_others leaves out the browser tab that sent the request. The
// application authorizes subscriptions to private and presence channels
// with Options.channels.
module broadcast

import context
import sync
import x.json2
import laravel.db
import laravel.jinja
import laravel.jsontext

// Event is an event that broadcasts over WebSockets. broadcast_on returns
// its channels; returning none skips the broadcast.
//
// The event's JSON is its payload by default, so `@[json: name]` renames
// a field and `@[skip]` leaves it out. An event may also implement these
// interfaces, by defining their methods:
//
//	broadcast_as() string                    // BroadcastAs: the name subscribers listen for, in place of the type's
//	broadcast_with() jinja.Value             // BroadcastWith: the payload, in place of the event
//	broadcast_when() bool                    // BroadcastWhen: false skips the broadcast
//	broadcast_via() string                   // BroadcastVia: the connection, in place of the default
//	broadcast_now() bool                     // BroadcastNow: true publishes at once, without the queue
//	broadcast_queue() (string, string)       // BroadcastQueue: the queue connection and queue, '' for the defaults
//	broadcast_props() jinja.Value            // BroadcastProps: new values of Inertia's live props, by prop path
//
// The payload must be a JSON object. Every subscriber of the channel gets
// it, so it should hold only what all of them may see. broadcast_props's
// values join the payload as {"__inertia":{"props":{...}}}; a payload
// with an "__inertia" key of its own fails, and empty props add nothing.
// jsontext.value turns a struct or a map into a jinja.Value, with its
// keys sorted.
//
// V's event listeners take one type each, so where the Go port's
// broadcaster listens for every Event, here event.dispatch checks at
// compile time whether the event's type is one.
pub interface Event {
	broadcast_on() []Channel
}

// BroadcastAs is an event with its own name for subscribers.
pub interface BroadcastAs {
	broadcast_as() string
}

// BroadcastWith is an event with its own payload.
pub interface BroadcastWith {
	broadcast_with() jinja.Value
}

// BroadcastWhen is an event that broadcasts only when broadcast_when
// returns true.
pub interface BroadcastWhen {
	broadcast_when() bool
}

// BroadcastVia is an event that names its broadcast connection.
pub interface BroadcastVia {
	broadcast_via() string
}

// BroadcastNow is an event that publishes at once, without the queue,
// when broadcast_now returns true.
pub interface BroadcastNow {
	broadcast_now() bool
}

// BroadcastQueue is an event that names the queue connection and queue
// of its broadcast; an empty name keeps the default.
pub interface BroadcastQueue {
	broadcast_queue() (string, string)
}

// BroadcastProps is an event that carries new values of Inertia's live
// props, by prop path.
pub interface BroadcastProps {
	broadcast_props() jinja.Value
}

// Message is a checked broadcast, ready for a Connection to publish. Its
// JSON, from json, leaves out the event, so a queued job can keep it and
// publish it later.
pub struct Message {
pub:
	// event is the address of a copy of the original event, or nil for a
	// message from send or decode_message; event_type names its type.
	event      voidptr
	event_type string
	// name is the event name subscribers listen for.
	name string
	// channels are the channels it's published on.
	channels []Channel
	// data is the payload, a JSON object.
	data string
	// socket is the socket ID left out of delivery, such as '123.456', or
	// empty to deliver to every subscriber.
	socket string
	// connection names the broadcast connection that publishes it.
	connection string
}

// payload returns the message's payload, decoded; none when it doesn't
// decode.
pub fn (m Message) payload() jinja.Value {
	return jinja.from_json(m.data) or { jinja.none_value }
}

// decode reads the message's payload into a T:
//
//	shipped := message.decode[OrderShipped]()!
pub fn (m Message) decode[T]() !T {
	return json2.decode[T](m.data)!
}

// json returns the message as JSON, without its event: name, channels,
// data, socket when it has one, and connection.
pub fn (m Message) json() string {
	mut out := '{"name":' + quote(m.name) + ',"channels":[' + m.channels.map(quote(it.str())).join(',') +
		'],"data":' + m.data
	if m.socket != '' {
		out += ',"socket":' + quote(m.socket)
	}
	return out + ',"connection":' + quote(m.connection) + '}'
}

// decode_message reads a message that Message.json wrote, keeping its
// payload's bytes.
pub fn decode_message(text string) !Message {
	mut name := ''
	mut channels := []Channel{}
	mut data := ''
	mut socket := ''
	mut connection := ''
	for member in object_members(text)! {
		value := jinja.from_json(member.value)!
		match member.key {
			'name' {
				name = value.as_str() or { return error('broadcast: the message\'s name isn\'t a string') }
			}
			'channels' {
				mut it := value.try_iter() or { return error("broadcast: the message's channels aren't a list") }
				for {
					item := it.next() or { break }
					full := item.as_str() or { return error("broadcast: the message's channels aren't strings") }
					channels << parse_channel(full)!
				}
			}
			'data' {
				data = member.value
			}
			'socket' {
				socket = value.as_str() or { '' }
			}
			'connection' {
				connection = value.as_str() or { '' }
			}
			else {}
		}
	}
	return Message{
		name:       name
		channels:   channels
		data:       data
		socket:     socket
		connection: connection
	}
}

// QueuedMessage is a message with the queue connection and queue that
// deliver it.
pub struct QueuedMessage {
	Message
pub:
	// queue_connection names the queue connection; empty is the default.
	queue_connection string
	// queue names the queue on that connection; empty is its default.
	queue string
}

// QueueFunc queues a job that publishes a message with
// Broadcaster.publish. laravel.new gives one in Options.enqueue.
pub type QueueFunc = fn (ctx context.Context, message QueuedMessage) !

// QueueRecorder is a fake connection that records queued messages in
// place of queueing them, as broadcasttest's fake does. Inside a database
// transaction, the broadcaster records the message once it commits.
pub interface QueueRecorder {
mut:
	record_queued(ctx context.Context, message QueuedMessage) !
}

// Broadcaster publishes events and messages through its connections.
// laravel.new makes the application's from config.broadcasting.
//
// via, on_connection and on_queue return a changed copy, so a broadcaster
// can be shared between threads.
pub struct Broadcaster {
	// app is nil in a broadcaster that the module's via, on_connection or
	// on_queue started, until a ctx gives it the application's.
	app &Shared = unsafe { nil }
	// via, queue_connection and queue are this broadcaster's choices;
	// empty means the application's.
	via              string
	queue_connection string
	queue            string
}

// Shared is what every broadcaster of an application shares, such as the
// fake a test installs.
@[heap]
struct Shared {
	options Options
mut:
	mu   &sync.Mutex = sync.new_mutex()
	fake ?Connection
}

// Options configures the Broadcaster that new returns.
@[params]
pub struct Options {
pub:
	// default names the connection used when neither an event's
	// broadcast_via nor Broadcaster.via chooses one.
	default string
	// connections are the connections by name.
	connections map[string]Connection
	// enqueue queues the broadcasts that don't publish at once; none
	// publishes every broadcast at once.
	enqueue ?QueueFunc
	// queue_connection names the default queue connection of queued
	// broadcasts (BROADCAST_QUEUE_CONNECTION); empty is the queue's.
	queue_connection string
	// queue names the default queue of queued broadcasts
	// (BROADCAST_QUEUE); empty is the connection's.
	queue string
}

// new returns a broadcaster with options.
pub fn new(options Options) Broadcaster {
	return Broadcaster{
		app: &Shared{
			options: options
		}
	}
}

// fake makes conn publish every broadcast in place of the connections.
// When conn is a QueueRecorder, it records the queued broadcasts in place
// of queueing them. Subscriptions are still authorized with the
// connection's credentials. It returns false, and changes nothing, when a
// fake is there already.
pub fn (b Broadcaster) fake(conn Connection) bool {
	mut app := b.app
	app.mu.lock()
	defer {
		app.mu.unlock()
	}
	if _ := app.fake {
		return false
	}
	app.fake = conn
	return true
}

fn (b Broadcaster) faked() ?Connection {
	mut app := b.app
	app.mu.lock()
	defer {
		app.mu.unlock()
	}
	return app.fake
}

// via returns a copy of the broadcaster that publishes through the
// connection called name, unless an event names its own with
// broadcast_via.
pub fn (b Broadcaster) via(name string) Broadcaster {
	return Broadcaster{
		...b
		via: name
	}
}

// on_connection returns a copy of the broadcaster that queues broadcasts
// on the queue connection called name, unless an event's broadcast_queue
// names another.
pub fn (b Broadcaster) on_connection(name string) Broadcaster {
	return Broadcaster{
		...b
		queue_connection: name
	}
}

// on_queue returns a copy of the broadcaster that queues broadcasts on
// the queue called name, unless an event's broadcast_queue names another.
pub fn (b Broadcaster) on_queue(name string) Broadcaster {
	return Broadcaster{
		...b
		queue: name
	}
}

// bind returns the broadcaster with the application ctx carries, when it
// has none. function names the function that needed it, for the panic.
fn (b Broadcaster) bind(ctx context.Context, function string) Broadcaster {
	if !isnil(b.app) {
		return b
	}
	app := from_function(ctx, function)
	return Broadcaster{
		...b
		app: app.app
	}
}

// connection_name is the connection the broadcaster publishes through.
fn (b Broadcaster) connection_name() string {
	return if b.via != '' { b.via } else { b.app.options.default }
}

// queued returns message as the broadcaster queues it.
fn (b Broadcaster) queued(message Message) QueuedMessage {
	return QueuedMessage{
		Message:          message
		queue_connection: if b.queue_connection != '' {
			b.queue_connection
		} else {
			b.app.options.queue_connection
		}
		queue:            if b.queue != '' { b.queue } else { b.app.options.queue }
	}
}

// event queues an event's broadcast, or publishes it at once when its
// broadcast_now returns true. It does nothing when broadcast_when returns
// false or broadcast_on returns no channel.
//
// It fails when a channel, the event's name, its payload, the socket left
// out or the connection is invalid, or when queueing or publishing fails.
// A broadcaster from the module's via, on_connection or on_queue panics
// when ctx carries no application.
pub fn (b Broadcaster) event[E](ctx context.Context, e E) ! {
	bound := b.bind(ctx, 'broadcast.Broadcaster.event')
	$if E is BroadcastWhen {
		if !e.broadcast_when() {
			return
		}
	}
	channels := e.broadcast_on()
	if channels.len == 0 {
		return
	}
	name := event_name(e)
	mut connection := bound.connection_name()
	$if E is BroadcastVia {
		connection = e.broadcast_via()
	}
	mut payload := ''
	mut encoded := true
	$if E is BroadcastWith {
		payload = jsontext.encode(e.broadcast_with()) or {
			encoded = false
			err.msg()
		}
	} $else {
		payload = jsontext.encode(e) or {
			encoded = false
			err.msg()
		}
	}
	if !encoded {
		return error("broadcast: the payload of ${name} doesn't encode as JSON: ${payload}")
	}
	mut props := ?string(none)
	$if E is BroadcastProps {
		// None, as a nil any in the Go port, means no props.
		live := e.broadcast_props()
		if live.kind() !in [.undefined, .none_] {
			props = jsontext.encode(live) or {
				return error("broadcast: the Inertia props of ${name} don't encode as JSON: ${err.msg()}")
			}
		}
	}
	held := []E{len: 1, init: e}
	mut message := bound.message(ctx, connection, name, channels, payload, props)!
	message = Message{
		...message
		event:      voidptr(&held[0])
		event_type: typeof[E]().name
	}
	$if E is BroadcastNow {
		if e.broadcast_now() {
			return bound.publish(ctx, message)
		}
	}
	mut queued := bound.queued(message)
	$if E is BroadcastQueue {
		queue_connection, queue := e.broadcast_queue()
		queued = QueuedMessage{
			...queued
			queue_connection: if queue_connection != '' {
				queue_connection
			} else {
				queued.queue_connection
			}
			queue:            if queue != '' { queue } else { queued.queue }
		}
	}
	bound.enqueue(ctx, queued)!
}

// send queues a message on channel without an Event type. Subscribers
// listen for name and get payload, which must be a JSON object:
//
//	broadcaster.send(ctx, broadcast.private('exports.42'), 'export.progress', {'percent': 75})!
//
// It fails when the channel, name, payload, socket left out or connection
// is invalid, or queueing fails. A broadcaster from the module's via,
// on_connection or on_queue panics when ctx carries no application.
pub fn (b Broadcaster) send[T](ctx context.Context, channel Channel, name string, payload T) ! {
	bound := b.bind(ctx, 'broadcast.Broadcaster.send')
	data := jsontext.encode(payload) or {
		return error("broadcast: the payload of ${name} doesn't encode as JSON: ${err.msg()}")
	}
	message := bound.message(ctx, bound.connection_name(), name, [channel], data, none)!
	bound.enqueue(ctx, bound.queued(message))!
}

// send_now publishes a message on channel at once, without the queue,
// and returns the connection's error.
pub fn (b Broadcaster) send_now[T](ctx context.Context, channel Channel, name string, payload T) ! {
	bound := b.bind(ctx, 'broadcast.Broadcaster.send_now')
	data := jsontext.encode(payload) or {
		return error("broadcast: the payload of ${name} doesn't encode as JSON: ${err.msg()}")
	}
	message := bound.message(ctx, bound.connection_name(), name, [channel], data, none)!
	bound.publish(ctx, message)!
}

// publish sends a checked message at once, through the connection
// message.connection names. Queued broadcast jobs call it to deliver the
// messages that event and send checked.
//
// It fails when there's no such connection, or it refuses the message.
pub fn (b Broadcaster) publish(ctx context.Context, message Message) ! {
	bound := b.bind(ctx, 'broadcast.Broadcaster.publish')
	mut conn := bound.connection(message.connection)!
	if fake := bound.faked() {
		conn = fake
	}
	conn.publish(ctx, message)!
}

fn (b Broadcaster) enqueue(ctx context.Context, queued QueuedMessage) ! {
	enqueue := b.app.options.enqueue or { return b.publish(ctx, queued.Message) }
	if fake := b.faked() {
		if fake is QueueRecorder {
			mut recorder := fake
			db.after_commit(ctx, fn [mut recorder, queued] (ctx context.Context) ! {
				recorder.record_queued(ctx, queued)!
			})!
			return
		}
	}
	enqueue(ctx, queued)!
}

// message checks a broadcast and returns it as a message that leaves out
// the socket ctx names. Props, when they aren't empty, join the payload
// for Inertia's live props.
fn (b Broadcaster) message(ctx context.Context, connection string, name string, channels []Channel, payload string, props ?string) !Message {
	for channel in channels {
		channel.validate()!
	}
	validate_name(name)!
	if payload.len == 0 || payload[0] != `{` {
		return error('broadcast: the payload of ${name} must be a JSON object, not ${payload}')
	}
	mut data := payload
	if encoded := props {
		data = with_props(name, data, encoded)!
	}
	socket := excepted_socket(ctx)!
	b.connection(connection)!
	return Message{
		name:       name
		channels:   channels
		data:       data
		socket:     socket
		connection: connection
	}
}

fn (b Broadcaster) connection(name string) !Connection {
	return b.app.options.connections[name] or {
		return error('broadcast: there\'s no connection named ${go_quote(name)}: add it to config.broadcasting.connections')
	}
}

// event_name returns the name subscribers listen for when e broadcasts:
// its broadcast_as, or else its type's name without its module, such as
// OrderShipped.
pub fn event_name[E](e E) string {
	$if E is BroadcastAs {
		return e.broadcast_as()
	}
	return type_name(typeof[E]().name)
}

// name_of returns the name subscribers listen for when an Event value
// broadcasts, as event_name does for a typed one: its broadcast_as, or
// else its type's name without its module.
pub fn name_of(e Event) string {
	if e is BroadcastAs {
		return e.broadcast_as()
	}
	return type_name(e.type_name())
}

// type_name is a type's name without its module or a pointer's &.
fn type_name(full string) string {
	mut name := full.trim_left('&')
	base := name.all_before('[')
	if base.contains('.') {
		name = base.all_after_last('.') + name[base.len..]
	}
	return name
}

// inertia_key is the payload key that holds the values of Inertia's live
// props, as {"props": {...}}, which Inertia's client reads.
const inertia_key = '__inertia'

// with_props returns the payload with props, which must be a JSON object,
// under the key Inertia's client reads. Empty props leave the payload as
// it is.
fn with_props(name string, data string, encoded string) !string {
	fields := object_members(encoded) or {
		return error('broadcast: the Inertia props of ${name} must be a JSON object, not ${encoded}')
	}
	if fields.len == 0 {
		return data
	}
	payload := object_members(data) or {
		return error('broadcast: the payload of ${name}: ${err.msg()}')
	}
	if payload.any(it.key == inertia_key) {
		return error("broadcast: the payload of ${name} has a ${inertia_key} field, which Inertia's live props use: rename it")
	}
	// The encoding is compact, so the payload ends with its brace.
	mut combined := data[..data.len - 1]
	if payload.len > 0 {
		combined += ','
	}
	return combined + '"${inertia_key}":{"props":' + encoded + '}}'
}

fn validate_name(name string) ! {
	mut valid := name != '' && name.len <= 200 && !name.starts_with('pusher:')
	for r in name.runes() {
		if r < 0x20 || r == 0x7f {
			valid = false
		}
	}
	if !valid {
		return error('broadcast: the event name ${go_quote(name)} needs 1 to 200 bytes, no control characters, and no pusher: prefix')
	}
}

// Member is a subscriber of a presence channel. Fill both fields from the
// signed-in user, not from what the request says.
pub struct Member {
pub:
	// id names the subscriber on the channel.
	id string
	// info is what the channel's other subscribers see of it.
	info jinja.Value = jinja.none_value
}

// Grant lets one WebSocket connection subscribe to a private or presence
// channel. Its JSON, from json, is the body of the answer to a channel
// authorization request.
pub struct Grant {
pub:
	// auth is the signed token for the socket and channel.
	auth string
	// channel_data is a presence channel's member, as JSON.
	channel_data string
}

// json returns the grant as JSON: auth, and channel_data when it has one.
pub fn (g Grant) json() string {
	if g.channel_data == '' {
		return '{"auth":' + quote(g.auth) + '}'
	}
	return '{"auth":' + quote(g.auth) + ',"channel_data":' + quote(g.channel_data) + '}'
}

// authorize signs a Grant that lets socket subscribe to a private or
// presence channel. A presence channel needs a member with an id.
//
// It fails when socket is invalid, the connection is missing, the
// member's info doesn't encode as JSON, or the connection isn't a Reverb
// one (an error with the code 403).
pub fn (b Broadcaster) authorize(socket string, channel Channel, member ?Member) !Grant {
	validate_socket(socket)!
	conn := b.connection(b.connection_name())!
	if conn !is Reverb {
		return StatusError{
			status:  403
			message: 'broadcast: the connection ${go_quote(b.connection_name())} can\'t authorize subscriptions: only a Reverb connection can'
		}
	}
	server := conn as Reverb
	mut channel_data := ''
	if channel.kind == .presence {
		m := member or { Member{} }
		if m.id == '' {
			return error("broadcast: a presence channel's member needs an ID")
		}
		info := jinja.marshal(jsontext.sorted(m.info)) or {
			return error("broadcast: the member's information doesn't encode as JSON: ${err.msg()}")
		}
		channel_data = '{"user_id":' + quote(m.id) + ',"user_info":' + info + '}'
	}
	return server.grant(socket, channel.str(), channel_data)
}
