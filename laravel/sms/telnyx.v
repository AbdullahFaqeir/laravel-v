module sms

import context
import time
import laravel.config
import laravel.httpclient
import laravel.jinja
import laravel.log
import laravel.tracing

// LogSender logs messages in place of sending them: who they're to at
// info, and the text only at debug, since it may hold a code.
pub struct LogSender {
pub:
	logger &log.Logger = unsafe { nil }
}

pub fn (s LogSender) send(given context.Context, message Message) ! {
	// The lines show the message, so they reach the logs but no span.
	ctx := log.local_only(given)
	logger := if isnil(s.logger) { log.default_logger() } else { s.logger }
	logger.info(ctx, 'SMS logged', log.attr('id', message.id), log.attr('from', message.from),
		log.attr('to', message.to))
	logger.debug(ctx, 'SMS logged text', log.attr('id', message.id), log.attr('text', message.text))
}

// Telnyx sends messages with Telnyx's messaging API.
pub struct Telnyx {
pub:
	settings config.Telnyx
}

// send sends the message, with its ID as the Idempotency-Key. It sends
// with the application's HTTP client from ctx, so the request is traced
// and httpclienttest fakes answer it. A status other than 2xx is a
// RejectedError.
pub fn (t Telnyx) send(ctx context.Context, message Message) ! {
	if t.settings.key == '' {
		return error('sms: the Telnyx sender has no API key: set TELNYX_KEY or TELNYX_API_KEY')
	}
	mut body := {
		'to':   message.to
		'text': message.text
	}
	if message.from != '' {
		body['from'] = message.from
	}
	if t.settings.messaging_profile_id != '' {
		body['messaging_profile_id'] = t.settings.messaging_profile_id
	} else if message.from == '' {
		return error('sms: the Telnyx sender needs a number to send from or a messaging profile: set SMS_FROM or TELNYX_MESSAGING_PROFILE_ID')
	}
	endpoint := (if t.settings.endpoint != '' {
		t.settings.endpoint
	} else {
		'https://api.telnyx.com'
	}).trim_right('/')
	timeout := if t.settings.timeout > 0 { t.settings.timeout } else { 10 * time.second }
	res := httpclient.token(t.settings.key).header('Idempotency-Key', message.id).timeout(timeout).json(body).post(ctx,
		endpoint + '/v2/messages') or {
		return error("sms: couldn't send the message to Telnyx: ${err.msg()}")
	}
	if !res.successful() {
		return rejection(res)
	}
	if answer := jinja.from_json(res.body.bytestr()) {
		data := item(answer, 'data')
		id := item(data, 'id')
		if text := id.as_str() {
			tracing.set_provider_message_id(ctx, 'sms.provider.message_id', text)
		}
	}
}

fn rejection(res &httpclient.Response) IError {
	mut reason := res.text().trim_space()
	mut in_progress := false
	if answer := jinja.from_json(res.body.bytestr()) {
		errors := item(answer, 'errors')
		items := items_of(errors)
		{
			if items.len > 0 {
				first := items[0]
				for key in ['detail', 'title'] {
					found := item(first, key)
					text := found.as_str() or { '' }
					if text != '' {
						reason = text
						break
					}
				}
			}
			for e in items {
				code := item(e, 'code')
				if (code.as_str() or { '' }) == '10036' {
					in_progress = true
				}
			}
		}
	}
	return RejectedError{
		provider:    'Telnyx'
		status:      res.status
		message:     'sms: Telnyx rejected the message with HTTP ${res.status}: ${reason}'
		in_progress: res.status == 409 && in_progress
	}
}

// item is a JSON object's field, or none.
fn item(v jinja.Value, key string) jinja.Value {
	if v.kind() != .map {
		return jinja.none_value
	}
	return v.get_item(jinja.from_str(key)) or { jinja.none_value }
}

// items_of is a JSON list's items.
fn items_of(v jinja.Value) []jinja.Value {
	if v.kind() != .seq {
		return []
	}
	mut out := []jinja.Value{}
	n := v.len() or { 0 }
	for i in 0 .. n {
		out << v.get_item(jinja.from_i64(i)) or { continue }
	}
	return out
}
