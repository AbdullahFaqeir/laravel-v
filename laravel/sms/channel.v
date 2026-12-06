module sms

import context
import laravel.jinja
import laravel.notification
import laravel.queue

// Notifiable is what receives texts from notifications: its number in
// E.164 form, or an empty one to send it none.
pub interface Notifiable {
	sms_number() string
}

// Text is a notification's text message.
pub struct Text {
pub:
	// body is the message's text.
	body string @[json: 'body']
	// from is the number, short code or sender ID it's sent from, in place
	// of the sender's.
	from string @[json: 'from'; omitempty]
	// sender names the sender; empty is SMS_SENDER's.
	sender string @[json: 'sender'; omitempty]
	// id identifies the message. A queued text is given one, so every
	// attempt sends it with the same idempotency key.
	id string @[json: 'id'; omitempty]
}

// validate checks the text before anything is sent: it has a body, and
// its sender has no control characters.
pub fn (t Text) validate() ! {
	if t.body == '' {
		return error('sms: the message has no text')
	}
	for r in t.from.runes() {
		if is_control(r) {
			return error('sms: the sender ${go_quote(t.from)} must be a number or a sender ID')
		}
	}
}

// is_control is Go's unicode.IsControl: C0 and C1 control characters.
fn is_control(r rune) bool {
	return r < 0x20 || (r >= 0x7f && r < 0xa0)
}

// json_value is the text as JSON, given an ID when it has none, so a
// queued text keeps one ID through every attempt.
pub fn (t Text) json_value() jinja.Value {
	mut v := jinja.new_value_map()
	v.insert(jinja.from_str('body'), jinja.from_str(t.body))
	if t.from != '' {
		v.insert(jinja.from_str('from'), jinja.from_str(t.from))
	}
	if t.sender != '' {
		v.insert(jinja.from_str('sender'), jinja.from_str(t.sender))
	}
	v.insert(jinja.from_str('id'), jinja.from_str(if t.id != '' { t.id } else { queue.new_id() }))
	return jinja.from_map(v)
}

// channel is the sms notification channel: it sends a Text to each
// notifiable's sms_number.
pub fn channel() notification.Channel {
	return notification.channel[Notifiable, string, Text]('sms', fn (n Notifiable) string {
		return n.sms_number()
	}, fn (ctx context.Context, number string, text Text) ! {
		to(number).use(text.sender).from(text.from).bind(ctx, 'sms.channel').send_with_id(ctx,
			text.id, text.body)!
	})
}
