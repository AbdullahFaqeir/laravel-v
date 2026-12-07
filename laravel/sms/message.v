module sms

import json2
import laravel.httpclient
import laravel.jinja
import laravel.tracing

// Message is a text message, as a sender sends it.
pub struct Message {
pub:
	// id identifies the message, a UUIDv7. Every attempt to send a queued
	// message sends the same one, so a provider that takes an idempotency
	// key, such as Telnyx, sends it once.
	id string @[json: 'id']
	// from is the number, short code or sender ID it's sent from; empty
	// leaves it to the provider, such as Telnyx's messaging profile.
	from string @[json: 'from'; omitempty]
	// to is the number in E.164 form.
	to   string @[json: 'to']
	text string @[json: 'text']
}

// json is the message as JSON, in the Go port's field order.
pub fn (m Message) json() string {
	mut v := jinja.new_value_map()
	v.insert(jinja.from_str('id'), jinja.from_str(m.id))
	if m.from != '' {
		v.insert(jinja.from_str('from'), jinja.from_str(m.from))
	}
	v.insert(jinja.from_str('to'), jinja.from_str(m.to))
	v.insert(jinja.from_str('text'), jinja.from_str(m.text))
	return jinja.marshal(jinja.from_map(v), jinja.MarshalOptions{}) or { '{}' }
}

fn decode_message(data string) !Message {
	return json2.decode[Message](data)!
}

// normalize returns a phone number in E.164 form, with the spaces, dashes,
// dots and parentheses people write taken out: +1 (555) 555-0123 is
// +15555550123. It fails for a number without its + and country code, or
// one that isn't 7 to 15 digits.
pub fn normalize(number string) !string {
	mut normalized := []u8{cap: number.len}
	for c in number.bytes() {
		if c !in [` `, `-`, `.`, `(`, `)`] {
			normalized << c
		}
	}
	text := normalized.bytestr()
	digits := text.trim_string_left('+')
	valid := text.starts_with('+') && digits.len >= 7 && digits.len <= 15 && digits[0] != `0`
		&& digits.bytes().all(it.is_digit())
	if !valid {
		return error('sms: the phone number ${go_quote(number)} must be in E.164 form, such as +15555550123')
	}
	return text
}

fn check(message Message) !Message {
	number := normalize(message.to)!
	Text{
		body: message.text
		from: message.from
	}.validate()!
	return Message{
		...message
		to: number
	}
}

// RejectedError is a provider's refusal of a message.
pub struct RejectedError {
	Error
pub:
	// provider names the provider, such as Telnyx.
	provider string
	// status is the HTTP status the provider answered with.
	status int
	// message describes the provider's refusal.
	message string
	// in_progress is a 409 that says a request with the same idempotency
	// key is still being sent, so sending again can succeed.
	in_progress bool
}

pub fn (e RejectedError) msg() string {
	return e.message
}

pub fn (e RejectedError) code() int {
	return e.status
}

// trace_summary describes the refusal by its status, never its body.
pub fn (e RejectedError) trace_summary() tracing.TraceSummary {
	provider := if e.provider != '' { e.provider } else { 'the provider' }
	return tracing.TraceSummary{e.status.str(), '${provider} rejected the message with HTTP ${e.status}'}
}

// permanent tells whether sending again can't succeed: a client error
// other than 408 and 429, or a 409 for a message that isn't still being
// sent.
pub fn (e RejectedError) permanent() bool {
	if e.status == 409 {
		return !e.in_progress
	}
	return httpclient.permanent_status(e.status)
}
