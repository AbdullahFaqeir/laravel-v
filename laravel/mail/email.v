module mail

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
// resend.Template, if it has one.
pub fn (e &Email) option[T]() ?T {
	for option in e.options {
		if option is T {
			return option
		}
	}
	return none
}
