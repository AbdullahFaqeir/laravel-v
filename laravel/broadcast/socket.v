module broadcast

import context

// socket_header is the HTTP request header naming the WebSocket
// connection of the browser tab that sent the request. Laravel Echo sends
// it, and Inertia's client does once Echo is set up.
pub const socket_header = 'X-Socket-ID'

const request_socket_key = 'laravel.broadcast.request_socket'
const except_key = 'laravel.broadcast.except'

// with_request_socket returns a copy of ctx carrying the socket ID of a
// request's X-Socket-ID header, so to_others can leave that tab out.
// Laravel calls it for each request with the header.
pub fn with_request_socket(ctx context.Context, socket string) context.Context {
	return context.with_value(ctx, request_socket_key, context.Any(socket))
}

// to_others returns a copy of ctx whose broadcasts leave out the browser
// tab that sent the request, named by its X-Socket-ID header. The user's
// other tabs still get them:
//
//	event.dispatch(broadcast.to_others(r.ctx), OrderShipped{order_id: 42})!
//
// Without the header, nobody is left out. A header that isn't a socket ID
// fails the broadcast with a 400.
pub fn to_others(ctx context.Context) context.Context {
	return except_socket(ctx, string_value(ctx, request_socket_key))
}

// except_socket returns a copy of ctx whose broadcasts leave out socket,
// such as '123.456'. Unlike to_others, it works outside a request. An
// empty socket leaves out nobody; one that isn't a socket ID fails the
// broadcast with a 400.
pub fn except_socket(ctx context.Context, socket string) context.Context {
	return context.with_value(ctx, except_key, context.Any(socket))
}

fn excepted_socket(ctx context.Context) !string {
	socket := string_value(ctx, except_key)
	if socket == '' {
		return ''
	}
	validate_socket(socket)!
	return socket
}

fn string_value(ctx context.Context, key string) string {
	if v := ctx.value(key) {
		if v is string {
			return v
		}
	}
	return ''
}

// validate_socket checks that socket has the form digits.digits, such as
// '123.456', in at most 200 bytes. Otherwise its error has the code 400.
pub fn validate_socket(socket string) ! {
	left, right := socket.split_once('.') or { '', '' }
	if !socket.contains('.') || socket.len > 200 || !is_digits(left) || !is_digits(right) {
		return StatusError{
			status:  400
			message: 'A broadcast socket ID must have the form digits.digits.'
		}
	}
}

fn is_digits(s string) bool {
	if s == '' {
		return false
	}
	for b in s.bytes() {
		if b < `0` || b > `9` {
			return false
		}
	}
	return true
}

// StatusError is an error that responds with its status, its code.
pub struct StatusError {
	Error
pub:
	status  int
	message string
}

pub fn (e StatusError) msg() string {
	return e.message
}

pub fn (e StatusError) code() int {
	return e.status
}
