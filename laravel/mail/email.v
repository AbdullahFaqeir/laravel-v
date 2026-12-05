module mail

import laravel.jinja

// Email is a rendered email, ready for a transport: its addresses, with
// international domains in their ASCII form, its subject, and its HTML and
// text bodies.
@[heap]
pub struct Email {
pub mut:
	// id identifies the email, a UUIDv7. Providers that take an
	// idempotency key are given it.
	id string
	// mailable is what the email was rendered from, if it was rendered
	// here.
	mailable ?Mailable
	// mailable_name names the mailable's type, such as OrderShipped.
	mailable_name string
	from          Address
	reply_to      []Address
	to            []Address
	cc            []Address
	bcc           []Address
	subject       string
	html          string
	text          string
	attachments   []Attachment
	headers       map[string]string
	tags          map[string]string
	options       []TransportOption
}

// has_to reports whether the email goes to an address, whose case and
// domain form don't matter.
pub fn (e &Email) has_to(email string) bool {
	return contains(e.to, email)
}

// has_cc reports whether the email copies an address.
pub fn (e &Email) has_cc(email string) bool {
	return contains(e.cc, email)
}

// has_bcc reports whether the email blind-copies an address.
pub fn (e &Email) has_bcc(email string) bool {
	return contains(e.bcc, email)
}

fn contains(addresses []Address, email string) bool {
	wanted := Address{
		email: email
	}.ascii().email.to_lower()
	return addresses.any(it.email.to_lower() == wanted)
}

// option returns the email's transport option of type T, such as
// resend.Template, and false when it has none. An option read back from a
// queued email is read into its type, which fails when it can't be.
pub fn (e &Email) option[T]() !(T, bool) {
	for option in e.options {
		if option is T {
			return option, true
		}
		if option is EncodedOption {
			$if T is OptionReader {
				sample := []T{len: 1}[0]
				if option.name != sample.transport_option() {
					continue
				}
				value := jinja.from_json(option.value) or {
					return error("mail: couldn't read the transport option ${option.name}: ${err.msg()}")
				}
				read := sample.read_option(value) or {
					return error("mail: couldn't read the transport option ${option.name}: ${err.msg()}")
				}
				if read is T {
					return read, true
				}
			}
		}
	}
	return []T{len: 1}[0], false
}
