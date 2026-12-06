module reverb

import crypto.hmac
import crypto.md5
import crypto.sha256

// The HTTP API that applications publish events through and read channel
// details from. Each request carries a signature made with the
// application's secret.

// signature_tolerance is how far a request's auth_timestamp may be from
// the server's clock, in seconds.
const signature_tolerance = 600

// SignedRequest is a request whose signature matches its application's
// secret.
struct SignedRequest {
	app   &AppState = unsafe { nil }
	req   HttpRequest
	query map[string][]string
	body  []u8
}

// verify reports whether the request's auth_signature signs its method,
// path and query, with the body's MD5 standing in for the body, and its
// auth_timestamp is recent.
fn verify(secret string, method string, path string, query map[string][]string, body []u8, now i64) bool {
	mut keys := []string{}
	for key, _ in query {
		if key !in ['auth_signature', 'body_md5', 'appId', 'appKey', 'channelName'] {
			keys << key
		}
	}
	mut digest := ''
	if body.len > 0 {
		digest = md5.sum(body).hex()
		keys << 'body_md5'
	}
	keys.sort()
	mut pairs := []string{}
	for key in keys {
		value := if key == 'body_md5' { digest } else { query_get(query, key) }
		pairs << key + '=' + value
	}
	expected := hmac.new(secret.bytes(), (method + '\n' + path + '\n' + pairs.join('&')).bytes(),
		sha256.sum, sha256.block_size).hex()
	timestamp_text := query_get(query, 'auth_timestamp')
	timestamp := timestamp_text.parse_int(10, 64) or { return false }
	diff := if now > timestamp { now - timestamp } else { timestamp - now }
	return hmac.equal(expected.bytes(), query_get(query, 'auth_signature').bytes())
		&& diff <= signature_tolerance
}

// object_of reads body, a JSON object; none when it isn't one.
fn object_of(body []u8) ?map[string]string {
	return members(body.bytestr())
}

fn not_an_object() Answer {
	return text_error(400, 'The request body must be a JSON object.')
}

// EventBody is the body of a request to publish an event. Each field is the
// JSON value the application sent, or empty when it sent none.
struct EventBody {
	name      string
	data      string
	channels  string
	channel   string
	socket_id string
	info      string
}

fn event_of(fields map[string]string) EventBody {
	return EventBody{
		name:      fields['name'] or { '' }
		data:      fields['data'] or { '' }
		channels:  fields['channels'] or { '' }
		channel:   fields['channel'] or { '' }
		socket_id: fields['socket_id'] or { '' }
		info:      fields['info'] or { '' }
	}
}

// events answers POST /apps/{app}/events, which publishes an event to one
// or more channels.
fn events(mut r SignedRequest) Answer {
	fields := object_of(r.body) or { return not_an_object() }
	body := event_of(fields)
	mut errs := FieldErrors{}
	errs.require_string(body.name, 'name')
	errs.require_string(body.data, 'data')
	channels := errs.channels(body.channels, body.channel)
	errs.optional_string(body.socket_id, 'socket_id')
	errs.optional_string(body.info, 'info')
	if answer := errs.answer() {
		return answer
	}
	name := string_value(body.name) or { '' }
	socket := string_value(body.socket_id) or { '' }
	r.app.publish(name, body.name, body.data, channels, socket)
	info := string_value(body.info) or { return json_answer(200, '{}') }
	details := r.app.info(channels, parse_info(info))
	mut o := JsonObject{
		b: '{"channels":{'
	}
	for i, channel in channels {
		if channels.index(channel) == i {
			o.key(channel)
			o.b += details[i]
		}
	}
	return json_answer(200, o.end() + '}')
}

// batch_events answers POST /apps/{app}/batch_events, which publishes
// several events, each to one channel.
fn batch_events(mut r SignedRequest) Answer {
	fields := object_of(r.body) or { return not_an_object() }
	batch_value := fields['batch'] or { '' }
	mut errs := FieldErrors{}
	mut batch := []string{}
	if batch_value == '' {
		errs.add('batch', 'The batch field is required.')
	} else {
		batch = elements(batch_value) or {
			errs.add('batch', 'The batch field must be an array.')
			[]string{}
		}
	}
	mut items := []EventBody{}
	for i, value in batch {
		item := if is_object(value) {
			event_of(members(value) or { map[string]string{} })
		} else {
			EventBody{}
		}
		items << item
		prefix := 'batch.${i}'
		errs.require_string(item.name, prefix + '.name')
		errs.require_string(item.data, prefix + '.data')
		if _ := string_value(item.channel) {
		} else if item.channel == '' || item.channel[0] == `n` {
			errs.add(prefix + '.channel', 'The ${prefix}.channel field is required when channels is not present.')
		} else {
			errs.add(prefix + '.channel', 'The ${prefix}.channel field must be a string.')
		}
		errs.optional_string(item.socket_id, prefix + '.socket_id')
		errs.optional_string(item.info, prefix + '.info')
	}
	if answer := errs.answer() {
		return answer
	}
	mut results := []string{len: items.len}
	mut answered := false
	for i, item in items {
		name := string_value(item.name) or { '' }
		channel := string_value(item.channel) or { '' }
		socket := string_value(item.socket_id) or { '' }
		channels := [channel]
		r.app.publish(name, item.name, item.data, channels, socket)
		if info := string_value(item.info) {
			results[i] = r.app.info(channels, parse_info(info))[0]
			answered = true
		}
	}
	if !answered {
		return json_answer(200, '{"batch":{}}')
	}
	return json_answer(200, '{"batch":[' + results.map(if it == '' { '{}' } else { it }).join(',') +
		']}')
}

// list_channels answers GET /apps/{app}/channels with the channels that
// have subscribers, or those whose names start with filter_by_prefix.
fn list_channels(mut r SignedRequest) Answer {
	want := parse_info(query_get(r.query, 'info'))
	mut o := JsonObject{
		b: '{"channels":{'
	}
	for channel in r.app.channels(query_get(r.query, 'filter_by_prefix'), want) {
		o.key(channel.name)
		o.b += channel.details
	}
	return json_answer(200, o.end() + '}')
}

// channel_details answers GET /apps/{app}/channels/{channel} with one
// channel's details.
fn channel_details(mut r SignedRequest) Answer {
	mut want := parse_info(query_get(r.query, 'info'))
	want.occupied = true
	return json_answer(200, r.app.info([r.req.values['channel'] or { '' }], want)[0])
}

// channel_users answers GET /apps/{app}/channels/{channel}/users with the
// user IDs subscribed to a presence channel.
fn channel_users(mut r SignedRequest) Answer {
	ids, failure := r.app.users(r.req.values['channel'] or { '' })
	match failure {
		.not_found { return json_answer(404, '{}') }
		.not_presence { return json_answer(400, '{}') }
		.none_ {}
	}
	return json_answer(200, '{"users":[' + ids.map('{"id":' + it + '}').join(',') + ']}')
}

// connections answers GET /apps/{app}/connections with how many
// connections are subscribed to a channel.
fn connections(mut r SignedRequest) Answer {
	mut subscribed := r.app.subscribed
	return json_answer(200, '{"connections":${subscribed.load()}}')
}

// terminate_user answers POST /apps/{app}/users/{user}/terminate_connections
// by closing every connection of a presence member.
fn terminate_user(mut r SignedRequest) Answer {
	r.app.terminate_user(r.req.values['user'] or { '' })
	return json_answer(200, '{}')
}

// FieldErrors are validation errors for an event's fields, in the shape
// and wording of a 422 response from Laravel's validator.
struct FieldErrors {
mut:
	fields   []string
	messages map[string][]string
}

fn (mut e FieldErrors) add(field string, message string) {
	if field !in e.messages {
		e.fields << field
	}
	mut list := e.messages[field] or { []string{} }
	list << message
	e.messages[field] = list
}

fn (mut e FieldErrors) require_string(v string, field string) {
	if s := string_value(v) {
		if s != '' {
			return
		}
		e.add(field, 'The ${label(field)} field is required.')
		return
	}
	if v == '' || v[0] == `n` {
		e.add(field, 'The ${label(field)} field is required.')
		return
	}
	e.add(field, 'The ${label(field)} field must be a string.')
}

fn (mut e FieldErrors) optional_string(v string, field string) {
	if v != '' && v[0] != `"` {
		e.add(field, 'The ${label(field)} field must be a string.')
	}
}

// channels returns the event's channels list, or its single channel.
fn (mut e FieldErrors) channels(list string, single string) []string {
	if list != '' {
		values := elements(list) or {
			e.add('channels', 'The channels field must be an array.')
			return []string{}
		}
		mut names := []string{}
		for i, value in values {
			name := string_value(value) or {
				item := 'channels.${i}'
				e.add(item, 'The ${item} field must be a string.')
				continue
			}
			names << name
		}
		return names
	}
	if single != '' {
		name := string_value(single) or {
			e.add('channel', 'The channel field must be a string.')
			return []string{}
		}
		return [name]
	}
	e.add('channels', 'The channels field is required when channel is not present.')
	e.add('channel', 'The channel field is required when channels is not present.')
	return []string{}
}

// answer returns the 422 with the errors, when there are any.
fn (e &FieldErrors) answer() ?Answer {
	if e.fields.len == 0 {
		return none
	}
	mut o := JsonObject{}
	for field in e.fields {
		o.key(field)
		messages := e.messages[field] or { []string{} }
		o.b += '[' + messages.map(quote(it)).join(',') + ']'
	}
	return json_answer(422, o.end())
}

// label returns a field's name as a validation message says it, with
// spaces for underscores.
fn label(field string) string {
	return field.replace('_', ' ')
}
