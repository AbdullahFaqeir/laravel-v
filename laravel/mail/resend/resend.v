// Module resend sends email through Resend's API, as the resend mailer:
// set MAIL_MAILER=resend and RESEND_API_KEY.
module resend

import context
import encoding.base64
import time
import laravel.httpclient
import laravel.jinja
import laravel.mail
import laravel.tracing

// Template sends the email with one of Resend's templates, which supplies
// its body, so the message sets neither view nor text:
//
//	mail.Message{options: [mail.TransportOption(resend.Template{id: 'welcome', variables: mail.data({'CTA_LINK': link})})]}
pub struct Template {
pub:
	// id is the template's ID or alias.
	id string
	// variables fill the template's variables, such as mail.data(values).
	variables jinja.Value = jinja.none_value
}

pub fn (t Template) transport_option() string {
	return 'resend.template'
}

pub fn (t Template) json_value() jinja.Value {
	mut m := jinja.new_value_map()
	m.insert(jinja.from_str('id'), jinja.from_str(t.id))
	if t.variables.kind() == .map {
		m.insert(jinja.from_str('variables'), t.variables)
	}
	return jinja.from_map(m)
}

pub fn (t Template) read_option(value jinja.Value) !mail.TransportOption {
	return Template{
		id:        (value.get_item(jinja.from_str('id')) or { jinja.none_value }).as_str() or { '' }
		variables: value.get_item(jinja.from_str('variables')) or { jinja.none_value }
	}
}

// Topic sends the email under one of Resend's topics, which recipients
// may unsubscribe from.
pub struct Topic {
pub:
	id string
}

pub fn (t Topic) transport_option() string {
	return 'resend.topic'
}

pub fn (t Topic) json_value() jinja.Value {
	mut m := jinja.new_value_map()
	m.insert(jinja.from_str('id'), jinja.from_str(t.id))
	return jinja.from_map(m)
}

pub fn (t Topic) read_option(value jinja.Value) !mail.TransportOption {
	return Topic{
		id: (value.get_item(jinja.from_str('id')) or { jinja.none_value }).as_str() or { '' }
	}
}

// Transport sends email through Resend's API, with the email's ID as its
// idempotency key.
pub struct Transport {
pub:
	// key is the API key, from RESEND_API_KEY.
	key string
	// endpoint is the API's address, https://api.resend.com by default.
	endpoint string
}

// provider names Resend for the email's span.
pub fn (t Transport) provider() string {
	return 'resend'
}

// send sends the email through Resend, with its id as the Idempotency-Key.
// It sends with the application's HTTP client from ctx, so the request is
// traced and httpclienttest fakes answer it, and panics when ctx carries
// no application. It fails without a key, when the attachments pass
// mail.attachment_limit or the request fails, and a status other than 2xx
// is a mail.RejectedError.
pub fn (mut t Transport) send(ctx context.Context, email &mail.Email) ! {
	if t.key == '' {
		return error('resend: the mailer has no API key: set RESEND_API_KEY')
	}
	payload := body(ctx, email)!
	data := jinja.marshal(payload, jinja.MarshalOptions{})!
	endpoint := (if t.endpoint == '' { 'https://api.resend.com' } else { t.endpoint }).trim_right('/')
	res := httpclient.token(t.key).header('Idempotency-Key', email.id).timeout(30 * time.second).body(data.bytes(),
		'application/json').post(ctx, endpoint + '/emails') or {
		return error("resend: couldn't send the email: ${err.msg()}")
	}
	if !res.successful() {
		mut message := res.text().trim_space()
		if found := field_of(res.body, 'message') {
			if found != '' {
				message = found
			}
		}
		return mail.RejectedError{
			provider: 'Resend'
			status:   res.status
			message:  'resend: Resend rejected the email with HTTP ${res.status}: ${message}'
		}
	}
	if id := field_of(res.body, 'id') {
		tracing.set_provider_message_id(ctx, 'mail.provider.message_id', id)
	}
}

// field_of reads a string field of a JSON object.
fn field_of(body []u8, name string) ?string {
	answer := jinja.from_json(body.bytestr()) or { return none }
	if answer.kind() != .map {
		return none
	}
	found := answer.get_item(jinja.from_str(name)) or { return none }
	return found.as_str() or { return none }
}

// body is the JSON Resend's API takes for an email.
fn body(ctx context.Context, email &mail.Email) !jinja.Value {
	mut p := jinja.new_value_map()
	put(mut p, 'from', jinja.from_str(email.from.str()))
	put(mut p, 'to', strings_value(addresses(email.to)))
	if email.cc.len > 0 {
		put(mut p, 'cc', strings_value(addresses(email.cc)))
	}
	if email.bcc.len > 0 {
		put(mut p, 'bcc', strings_value(addresses(email.bcc)))
	}
	if email.reply_to.len > 0 {
		put(mut p, 'reply_to', strings_value(addresses(email.reply_to)))
	}
	if email.subject != '' {
		put(mut p, 'subject', jinja.from_str(email.subject))
	}
	if email.html != '' {
		put(mut p, 'html', jinja.from_str(email.html))
	}
	if email.text != '' {
		put(mut p, 'text', jinja.from_str(email.text))
	}
	if email.headers.len > 0 {
		put(mut p, 'headers', jinja.to_value(email.headers))
	}
	if email.tags.len > 0 {
		mut names := email.tags.keys()
		names.sort()
		mut tags := []jinja.Value{}
		for name in names {
			mut tag := jinja.new_value_map()
			tag.insert(jinja.from_str('name'), jinja.from_str(name))
			tag.insert(jinja.from_str('value'), jinja.from_str(email.tags[name]))
			tags << jinja.from_map(tag)
		}
		put(mut p, 'tags', jinja.from_seq(tags))
	}
	mut remaining := i64(mail.attachment_limit)
	mut files := []jinja.Value{}
	for file in email.attachments {
		mut entry := jinja.new_value_map()
		entry.insert(jinja.from_str('filename'), jinja.from_str(file.name()))
		entry.insert(jinja.from_str('content_type'), jinja.from_str(file.content_type()))
		if file.url() == '' {
			contents := file.read(ctx)!
			remaining -= contents.len
			if remaining < 0 {
				return error("resend: the attachment ${file.name()} takes the email's attachments over ${mail.attachment_limit >> 20} MiB")
			}
			entry.insert(jinja.from_str('content'), jinja.from_str(base64.encode(contents)))
		} else {
			entry.insert(jinja.from_str('path'), jinja.from_str(file.url()))
		}
		if file.content_id() != '' {
			entry.insert(jinja.from_str('content_id'), jinja.from_str(file.content_id()))
		}
		files << jinja.from_map(entry)
	}
	if files.len > 0 {
		put(mut p, 'attachments', jinja.from_seq(files))
	}
	template, has_template := email.option[Template]()!
	if has_template {
		if email.html != '' || email.text != '' {
			return error("resend: a Resend template supplies the email's body, so the message can't set view or text")
		}
		mut t := jinja.new_value_map()
		t.insert(jinja.from_str('id'), jinja.from_str(template.id))
		if template.variables.kind() == .map && template.variables.len() or { 0 } > 0 {
			t.insert(jinja.from_str('variables'), template.variables)
		}
		put(mut p, 'template', jinja.from_map(t))
	}
	topic, _ := email.option[Topic]()!
	if topic.id != '' {
		put(mut p, 'topic_id', jinja.from_str(topic.id))
	}
	return jinja.from_map(p)
}

fn put(mut p jinja.ValueMap, key string, value jinja.Value) {
	p.insert(jinja.from_str(key), value)
}

fn addresses(list []mail.Address) []string {
	return list.map(it.str())
}

fn strings_value(list []string) jinja.Value {
	return jinja.from_seq(list.map(jinja.from_str(it)))
}
