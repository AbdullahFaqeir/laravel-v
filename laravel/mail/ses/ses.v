// Module ses is a mail transport that sends through Amazon SES's v2 API,
// signing each request with AWS Signature Version 4:
//
//	transport := ses.new(cfg.mail.ses)
//	transport.send(ctx, email)!
module ses

import context
import encoding.base64
import time
import laravel.aws
import laravel.config
import laravel.httpclient
import laravel.jinja
import laravel.jsontext
import laravel.mail
import laravel.tracing

// Transport sends email with SES's SendEmail API, as raw MIME messages.
@[heap]
pub struct Transport {
	configuration_set string
	endpoint          string
	region            fn () string = unsafe { nil }
mut:
	credentials aws.Provider
}

// new returns a transport for cfg. It signs with the keys cfg gives, or
// with the credentials the AWS SDKs find, such as an IAM role's.
pub fn new(cfg config.SES) &Transport {
	return &Transport{
		configuration_set: cfg.configuration_set
		endpoint:          cfg.endpoint.trim_right('/')
		region:            aws.region(cfg.region, cfg.endpoint)
		credentials:       aws.credentials_for(cfg.credentials)
	}
}

// provider names SES for the email's span.
pub fn (t &Transport) provider() string {
	return 'ses'
}

// Tag is one of an email's tags, as SES takes it.
struct Tag {
	name  string @[json: 'Name']
	value string @[json: 'Value']
}

// send encodes the email as a raw MIME message and sends it through SES.
// It fails when the email has neither an HTML nor a text body, when the
// message can't be encoded or the request signed, or when the request
// fails, and a status other than 2xx is a mail.RejectedError. It sends with
// the application's HTTP client from ctx, so the request is traced and
// httpclienttest fakes answer it, and panics when ctx carries no
// application.
pub fn (mut t Transport) send(ctx context.Context, email &mail.Email) ! {
	if email.html == '' && email.text == '' {
		return error('ses: SES needs an HTML or text body')
	}
	raw := email.mime(ctx)!
	data := request_body(t.configuration_set, email, raw)

	region := t.region()
	endpoint := if t.endpoint != '' { t.endpoint } else { 'https://email.${region}.amazonaws.com' }
	// Each attempt is signed as it's sent, over its final headers, such as
	// its traceparent, and a fresh timestamp.
	signer := aws.Signer{
		credentials: t.credentials
		region:      region
		service:     'ses'
	}
	credentials := t.credentials.retrieve(ctx) or {
		return error("ses: couldn't send the email: couldn't sign the request: ${err.msg()}")
	}
	hash := aws.payload_hash(data)
	res := httpclient.timeout(30 * time.second).body(data, 'application/json').before_sending(fn [signer, credentials, hash] (mut req httpclient.Request) ! {
		signer.sign_with(credentials, mut req, hash)
	}).post(ctx, endpoint + '/v2/email/outbound-emails') or {
		return error("ses: couldn't send the email: ${err.msg()}")
	}
	if !res.successful() {
		mut message := res.text().trim_space()
		if found := field_of(res.body, 'message') {
			if found != '' {
				message = found
			}
		}
		return mail.RejectedError{
			provider: 'SES'
			status:   res.status
			message:  'ses: SES rejected the email with HTTP ${res.status}: ${message}'
		}
	}
	if id := field_of(res.body, 'MessageId') {
		tracing.set_provider_message_id(ctx, 'mail.provider.message_id', id)
	}
}

// request_body is SendEmail's JSON for the email, in the Go port's field
// order: the raw message as base64, the tags sorted by name.
fn request_body(configuration_set string, email &mail.Email, raw []u8) []u8 {
	mut destination := jinja.new_value_map()
	for key, list in {
		'ToAddresses':  email.to
		'CcAddresses':  email.cc
		'BccAddresses': email.bcc
	} {
		if list.len > 0 {
			destination.insert(jinja.from_str(key), jinja.from_seq(list.map(jinja.from_str(it.email))))
		}
	}
	mut raw_part := jinja.new_value_map()
	raw_part.insert(jinja.from_str('Data'), jinja.from_str(base64.encode(raw)))
	mut content := jinja.new_value_map()
	content.insert(jinja.from_str('Raw'), jinja.from_map(raw_part))
	mut body := jinja.new_value_map()
	body.insert(jinja.from_str('FromEmailAddress'), jinja.from_str(email.from.email))
	body.insert(jinja.from_str('Destination'), jinja.from_map(destination))
	body.insert(jinja.from_str('Content'), jinja.from_map(content))
	if email.tags.len > 0 {
		mut names := email.tags.keys()
		names.sort()
		mut tags := []jinja.Value{}
		for name in names {
			tags << jsontext.value(Tag{
				name:  name
				value: email.tags[name]
			})
		}
		body.insert(jinja.from_str('EmailTags'), jinja.from_seq(tags))
	}
	if configuration_set != '' {
		body.insert(jinja.from_str('ConfigurationSetName'), jinja.from_str(configuration_set))
	}
	return (jinja.marshal(jinja.from_map(body), jinja.MarshalOptions{}) or { '{}' }).bytes()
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
