module mail

import laravel.jinja
import laravel.mime

// Mailable is an email an application sends, such as an order's shipping
// notice. build returns its message; Laravel calls it once, when the email
// is sent, in the context of the code that sends it.
pub interface Mailable {
	build() Message
}

// Message is an email's content and addresses. A Message is a Mailable
// itself, for an email that needs no type of its own:
//
//	mail.to(user).send(ctx, mail.Message{subject: 'Welcome', view: 'mails.welcome', data: mail.data(user)})!
pub struct Message {
pub:
	// from is the sender; MAIL_FROM_ADDRESS and MAIL_FROM_NAME when it's
	// empty.
	from Address
	// reply_to is where replies go.
	reply_to []Address
	// to, cc and bcc are the message's own recipients, before those that
	// Mailer.to, cc and bcc add.
	to  []Address
	cc  []Address
	bcc []Address
	// subject is the subject line.
	subject string
	// view names the view that renders the HTML body, such as
	// mails.order-shipped. The same view renders again, with the global
	// mail_text true, for the markup that becomes the text body. Extend
	// laravel::mail.message for Laravel's layout, and import
	// laravel::mail.components for its button, panel, table and subcopy.
	view string
	// data is the view's data, such as mail.data(order).
	data jinja.Value = jinja.none_value
	// html is the HTML body, when there is no view.
	html string
	// text_view names a view of plain text that renders the text body in
	// place of the one made from the HTML. It escapes nothing.
	text_view string
	// text is the text body, in place of the one made from the HTML.
	text string
	// attachments are the files the email carries.
	attachments []Attachment
	// inline are images the HTML shows by their content IDs, as
	// <img src="cid:logo"> shows inline['logo'].
	inline map[string]Attachment
	// headers are more headers, such as X-Campaign. The headers that the
	// message's own fields write, such as Subject, can't be set here.
	headers map[string]string
	// tags label the email for the provider, such as category=orders, as
	// Resend's and SES's tags do.
	tags map[string]string
	// options are options of one transport, such as resend.Template; the
	// other transports ignore them.
	options []TransportOption
}

// build returns the message itself, so a Message is a Mailable.
pub fn (m Message) build() Message {
	return m
}

// data converts a struct or a map into a view's data for Message.data.
pub fn data[T](value T) jinja.Value {
	return jinja.to_value(value)
}

// TransportOption is an option of one transport, such as resend.Template.
// transport_option names it, such as resend.template.
pub interface TransportOption {
	transport_option() string
}

const reserved_headers = ['bcc', 'cc', 'content-transfer-encoding', 'content-type', 'date', 'from',
	'message-id', 'mime-version', 'reply-to', 'sender', 'subject', 'to']

// check fails for an email that can't be sent as it is: an address that
// isn't one, a header or subject with a line break, a reserved header, a
// tag that providers refuse, or attachments over the limit.
fn (e &Email) check() ! {
	e.from.check('sender')!
	for address in e.reply_to {
		address.check('reply-to')!
	}
	for list in [e.to, e.cc, e.bcc] {
		for address in list {
			address.check('recipient')!
		}
	}
	check_line(e.subject, 'the subject')!
	mut header_names := e.headers.keys()
	header_names.sort()
	for name in header_names {
		if name == '' || name.bytes().any(it <= ` ` || it > `~` || it == `:`) {
			return error('mail: the header name ${go_quote(name)} must be printable ASCII without spaces or colons')
		}
		if name.to_lower() in reserved_headers {
			return error("mail: the ${name} header comes from the message's own fields, so it can't be set as a header")
		}
		check_line(e.headers[name], 'the ${name} header')!
	}
	mut tags := e.tags.keys()
	tags.sort()
	for name in tags {
		check_token(name, 'a tag name')!
		check_token(e.tags[name], "the ${name} tag's value")!
	}
	mut held := i64(0)
	for attachment in e.attachments {
		attachment.check()!
		held += attachment.data.len
		if held > attachment_limit {
			return too_large(attachment.name())
		}
	}
}

fn check_line(value string, what string) ! {
	for r in value.runes() {
		if is_control(r) && r != `\t` {
			return error("mail: ${what} ${go_quote(value)} can't contain line breaks or control characters")
		}
	}
}

// is_control reports whether r is a control character, as Go's
// unicode.IsControl does.
fn is_control(r rune) bool {
	return r < 0x20 || (r >= 0x7f && r <= 0x9f)
}

fn check_token(value string, what string) ! {
	valid := value != '' && value.len <= 256
		&& value.bytes().all((it >= `a` && it <= `z`) || (it >= `A` && it <= `Z`)
		|| (it >= `0` && it <= `9`) || it == `_` || it == `-`)
	if !valid {
		return error('mail: ${what} ${go_quote(value)} must be 1 to 256 ASCII letters, digits, _, or -')
	}
}

fn check_media_type(content_type string) ! {
	mime.parse_media_type(content_type)!
}
