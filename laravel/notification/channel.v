module notification

import context
import json2
import laravel.jinja
import laravel.jsontext

// Channel is a delivery channel that a package adds, such as SMS or
// Discord. Build one with channel, and register it through
// laravel.Options.notification_channels or a package's Registrar.
pub struct Channel {
pub:
	name string
	// message_type names the type of message the channel sends.
	message_type string
	// notifiable_type names what a recipient implements to receive the
	// channel.
	notifiable_type string
	// connection and queue are where the channel's queued deliveries go
	// when the notification names no others.
	connection string
	queue      string
mut:
	// route finds a recipient's route; see Found.
	route fn (notifiable Notifiable) Found = unsafe { nil }
	// same tells whether two routes are one.
	same fn (a Route, b Route) bool = unsafe { nil }
	// accepts tells whether the channel sends a message.
	accepts fn (message Message) bool = unsafe { nil }
	// check runs a message's validate method, if it has one.
	check fn (message Message) ! = unsafe { nil }
	send  fn (ctx context.Context, route Route, message Message) ! = unsafe { nil }
	// encode stores a route and a message for a queued delivery, and
	// deliver sends what encode stored.
	encode   fn (route Route, message Message) !string = unsafe { nil }
	deliver  fn (ctx context.Context, data string) ! = unsafe { nil }
	describe fn (route Route, message Message) string = unsafe { nil }
}

// Found is a recipient's route on a channel: has is false when the
// recipient has none, and receives is false when its type can't receive
// the channel at all.
struct Found {
	route    Route = Route(0)
	has      bool
	receives bool
}

// Stored is a queued delivery's route and message.
struct Stored[R, M] {
	route   R
	message M
}

// channel builds a Channel called name that sends messages of type M to
// routes of type R:
//
//	pub fn new_channel(client &http.Client) notification.Channel {
//		return notification.channel[Notifiable, string, Message]('discord', fn (n Notifiable) string {
//			return n.discord_webhook_url()
//		}, fn (ctx context.Context, webhook_url string, message Message) ! {
//			// Post the message to the webhook...
//		})
//	}
//
// N is what a recipient implements to receive the channel, usually an
// interface, such as discord.Notifiable. route returns the recipient's
// destination, or R's zero value to skip the channel for it. A recipient
// without a model gives its route in Routes.
//
// send delivers one message and returns once the provider accepts it. A
// message type with a validate method is checked before anything is sent
// or queued.
//
// A queued delivery writes R and M as JSON, so both must read back from
// it. Keep name as it is while deliveries are queued: a worker finds the
// channel by its name.
pub fn channel[N, R, M](name string, route fn (N) R, send fn (context.Context, R, M) !) Channel {
	return Channel{
		name:            name
		message_type:    typeof[M]().name
		notifiable_type: typeof[N]().name
		route:           fn [name, route] [N, R](notifiable Notifiable) Found {
			mut r := zero[R]()
			nothing := r
			if notifiable is Routes {
				value := notifiable[name] or { return Found{
					receives: true
				} }
				if value is R {
					r = value
				} else {
					panic('notification: the ${name} route in notification.Routes is a ${value.type_name()}, but the channel takes a ${typeof[R]().name}')
				}
			} else if notifiable is N {
				r = route(notifiable)
			} else {
				return Found{}
			}
			if r == nothing {
				return Found{
					receives: true
				}
			}
			return Found{
				route:    Route(r)
				has:      true
				receives: true
			}
		}
		same:            fn [R](a Route, b Route) bool {
			if a is R {
				if b is R {
					return a == b
				}
			}
			return false
		}
		accepts:         fn [M](message Message) bool {
			return message is M
		}
		check:           fn [M](message Message) ! {
			if message is Validator {
				message.validate()!
			}
		}
		send:            fn [send] [R, M](ctx context.Context, route Route, message Message) ! {
			send(ctx, route as R, message as M)!
		}
		encode:          fn [R, M](route Route, message Message) !string {
			return jsontext.encode(Stored[R, M]{
				route:   route as R
				message: message as M
			})
		}
		deliver:         fn [name, send] [R, M](ctx context.Context, data string) ! {
			stored := decode_stored[R, M](data) or {
				return error("notification: the queued ${name} message doesn't decode: ${err.msg()}")
			}
			send(ctx, stored.route, stored.message)!
		}
		describe:        fn [name] [R, M](route Route, message Message) string {
			r := route as R
			m := message as M
			return '${name} to ${r}: ${one_line(m.str())}'
		}
	}
}

// JsonDecoder is a message that reads itself back from the JSON its
// json_value wrote, for a message json2 can't decode, such as one that
// holds a sum type: a zero value's from_json_text returns the message.
pub interface JsonDecoder[T] {
	from_json_text(text string) !T
}

// decode_stored reads a queued route and message back.
fn decode_stored[R, M](data string) !Stored[R, M] {
	$if M is JsonDecoder[M] {
		v := jinja.from_json(data)!
		route := v.get_item(jinja.from_str('route')) or { jinja.none_value }
		message := v.get_item(jinja.from_str('message')) or { jinja.none_value }
		return Stored[R, M]{
			route:   json2.decode[R](jinja.marshal(route, jinja.MarshalOptions{})!)!
			message: zero[M]().from_json_text(jinja.marshal(message, jinja.MarshalOptions{})!)!
		}
	}
	return json2.decode[Stored[R, M]](data)!
}

fn zero[T]() T {
	return []T{len: 1}[0]
}

// one_line joins the lines of a value's text, for a fake's failure.
fn one_line(text string) string {
	return text.split('\n').map(it.trim_space()).filter(it != '').join(' ')
}

// on_connection returns the channel with its queued deliveries going to
// the queue connection called name, unless a notification names another
// with Notifier.on_connection:
//
//	channel := discord.new_channel(client).on_connection(env.str('DISCORD_QUEUE_CONNECTION', ''))
//
// An empty name is the default connection.
pub fn (c Channel) on_connection(name string) Channel {
	return Channel{
		...c
		connection: name
	}
}

// on_queue returns the channel with its queued deliveries going to the
// queue called name, unless a notification names another with
// Notifier.on_queue. An empty name is the connection's default queue.
pub fn (c Channel) on_queue(name string) Channel {
	return Channel{
		...c
		queue: name
	}
}

// route_of returns a recipient's route on the channel, and false when it
// has none. It fails when the recipient's type can't receive the channel,
// since the notification built a message it can never deliver.
fn (c Channel) route_of(notifiable Notifiable) !(Route, bool) {
	found := c.route(notifiable)
	if !found.receives {
		return error("notification: ${notifiable.type_name()} can't receive the ${c.name} channel: implement ${c.notifiable_type}")
	}
	return found.route, found.has
}
