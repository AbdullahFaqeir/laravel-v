// Module mailtest replaces an application's mailers with a Fake that
// records the emails it sends, after the Go port's mailtest:
//
//	fn test_shipping_an_order() {
//		client := laraveltest.new(bootstrap.options())
//		outbox := mailtest.new(client.context())
//
//		client.post('/orders/42/ship', {}).assert_redirect('/orders/42')
//
//		outbox.assert_sent_matching(fn (m mails.OrderShipped, email &mail.Email) bool {
//			return email.has_to('taylor@laravel.com')
//		})
//	}
//
// Emails still render, so a view that fails, an address that isn't one or
// a missing recipient fails the send as it would without the fake. A failed
// assertion panics with its message, which fails the test.
module mailtest

import context
import sync
import laravel.mail

// Fake is a transport that records every email it is given. new makes
// and installs one.
@[heap]
pub struct Fake {
mut:
	mu     &sync.Mutex = sync.new_mutex()
	emails []&mail.Email
}

// new installs a fake on the application that ctx carries, such as a test
// client's context, and returns it. It panics when ctx carries no
// application, or the application has a fake already.
pub fn new(ctx context.Context) &Fake {
	mut mailers := mail.mailers_of(ctx) or {
		panic('mailtest: new needs the context of an application, such as client.context()')
	}
	mut f := &Fake{}
	if !mailers.fake(mail.Transport(f)) {
		panic('mailtest: the application already has a mail fake; keep the fake that new returned the first time, and assert on it')
	}
	return f
}

// send records an email.
pub fn (mut f Fake) send(_ context.Context, email &mail.Email) ! {
	f.mu.lock()
	f.emails << email
	f.mu.unlock()
}

// emails returns every email sent, in order.
pub fn (f &Fake) emails() []&mail.Email {
	mut m := f.mu
	m.lock()
	defer {
		m.unlock()
	}
	return f.emails.clone()
}

// Sent is a sent email with the mailable it was rendered from.
pub struct Sent[M] {
pub:
	mailable M
	email    &mail.Email
}

// sent returns the emails sent from mailables of type M, in order.
pub fn (f &Fake) sent[M]() []Sent[M] {
	mut out := []Sent[M]{}
	for email in f.emails() {
		if mailable := email.mailable {
			if mailable is M {
				out << Sent[M]{
					mailable: mailable
					email:    email
				}
			}
		}
	}
	return out
}

// assert_sent fails unless a mailable of type M was sent.
pub fn (f &Fake) assert_sent[M]() {
	if f.sent[M]().len == 0 {
		panic('mailtest: expected a ${type_name[M]()} to be sent, but none was. Sent:\n${describe(f.emails())}')
	}
}

// assert_sent_matching fails unless a mailable of type M was sent whose
// email matches:
//
//	outbox.assert_sent_matching(fn (m OrderShipped, email &mail.Email) bool { return email.has_to('taylor@laravel.com') })
pub fn (f &Fake) assert_sent_matching[M](matches fn (M, &mail.Email) bool) {
	for sent in f.sent[M]() {
		if matches(sent.mailable, sent.email) {
			return
		}
	}
	panic('mailtest: expected a matching ${type_name[M]()} to be sent, but none was. Sent:\n${describe(f.emails())}')
}

// assert_sent_times fails unless mailables of type M were sent exactly
// count times.
pub fn (f &Fake) assert_sent_times[M](count int) {
	sent := f.sent[M]().len
	if sent != count {
		panic('mailtest: expected ${type_name[M]()} to be sent ${count} times, but it was sent ${sent} times. Sent:\n${describe(f.emails())}')
	}
}

// assert_not_sent fails when a mailable of type M was sent.
pub fn (f &Fake) assert_not_sent[M]() {
	sent := f.sent[M]().len
	if sent > 0 {
		panic('mailtest: expected no ${type_name[M]()} to be sent, but ${sent} were')
	}
}

// assert_nothing_sent fails when any email was sent.
pub fn (f &Fake) assert_nothing_sent() {
	emails := f.emails()
	if emails.len > 0 {
		panic('mailtest: expected no email, but ${emails.len} were sent:\n${describe(emails)}')
	}
}

fn type_name[M]() string {
	return typeof[M]().name
}

fn describe(emails []&mail.Email) string {
	if emails.len == 0 {
		return '  (nothing)'
	}
	mut lines := []string{}
	for email in emails {
		to := email.to.map(it.email).join(', ')
		lines << '  ${email.mailable_name} to ${to}: "${email.subject}"'
	}
	return lines.join('\n')
}
