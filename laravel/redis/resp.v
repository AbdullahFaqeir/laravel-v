module redis

import laravel.tracing

// Value is a Redis reply: a string (simple or bulk), an integer, an array,
// or Null for a missing value.
pub type Value = Null | []Value | i64 | string

// Null is a nil reply, such as GET's for a missing key.
pub struct Null {}

// NilReply is the error of a command whose reply is nil, as go-redis's
// redis.Nil: GET of a missing key, or BLPOP that waited for nothing.
pub struct NilReply {
	Error
}

pub fn (e NilReply) msg() string {
	return 'redis: nil'
}

// Error is an error reply from the server, such as WRONGTYPE or NOSCRIPT.
pub struct ServerError {
	Error
pub:
	message string
}

pub fn (e ServerError) msg() string {
	return e.message
}

// prefix is the error's first word, such as NOSCRIPT or MOVED.
pub fn (e ServerError) prefix() string {
	return e.message.all_before(' ')
}

// trace_summary names only the reply's code, such as WRONGTYPE, or _OTHER
// for a reply without one: a reply can repeat the command's arguments, as
// the Go port's redisPrefix.
pub fn (e ServerError) trace_summary() tracing.TraceSummary {
	prefix := e.prefix()
	code := if prefix != '' && prefix.bytes().all(it >= `A` && it <= `Z`) { prefix } else { '_OTHER' }
	return tracing.TraceSummary{code, 'redis error ' + code}
}

// Closed is the error of a client that was closed.
pub struct Closed {
	Error
}

pub fn (e Closed) msg() string {
	return 'redis: client is closed'
}

// is_nil reports whether err is a nil reply.
pub fn is_nil(err IError) bool {
	return err is NilReply
}

// encode writes a command as RESP: an array of bulk strings.
fn encode(args []string) []u8 {
	mut out := []u8{cap: 16 + args.len * 16}
	out << '*${args.len}\r\n'.bytes()
	for arg in args {
		out << '$${arg.len}\r\n'.bytes()
		out << arg.bytes()
		out << '\r\n'.bytes()
	}
	return out
}

// text returns a reply as a string: a string, or an integer's digits.
pub fn (v Value) text() !string {
	return match v {
		string { v }
		i64 { v.str() }
		Null { NilReply{} }
		[]Value { error('redis: the reply is an array, not a string') }
	}
}

// int returns a reply as an integer: an integer, or a string of one.
pub fn (v Value) int() !i64 {
	match v {
		i64 {
			return v
		}
		string {
			digits := if v.starts_with('-') { v[1..] } else { v }
			if digits == '' || !digits.bytes().all(it.is_digit()) {
				return error('redis: the reply ${go_quote(v)} is not an integer')
			}
			return v.i64()
		}
		Null {
			return NilReply{}
		}
		[]Value {
			return error('redis: the reply is an array, not an integer')
		}
	}
}

// list returns a reply's array.
pub fn (v Value) list() ![]Value {
	return match v {
		[]Value { v }
		Null { NilReply{} }
		else { error('redis: the reply is not an array') }
	}
}

// strings returns an array reply's strings.
pub fn (v Value) strings() ![]string {
	mut out := []string{}
	for item in v.list()! {
		out << item.text() or { '' }
	}
	return out
}
