// Module notificationtest replaces an application's notifier with a Fake
// that records notifications in place of sending them, after the Go
// port's notificationtest:
//
//	fn test_paying_an_invoice_notifies_the_customer() {
//		client := laraveltest.new(bootstrap.options())
//		sent := notificationtest.new(client.context())
//
//		client.post('/invoices/1/pay', {}).assert_redirect('/invoices/1')
//
//		sent.assert_sent_to[notifications.InvoicePaid, &models.User](user)
//	}
//
// The fake still builds, renders and checks every message, and encodes
// every queued one, so a view, a channel or an encoding that fails fails
// the test as it would in production. A failed assertion panics with its
// message, which fails the test.
module notificationtest

import context
import sync
import laravel.mail
import laravel.notification

// Fake records the notifications an application sends, for one test. new
// makes and installs one. It may be used from several threads.
@[heap]
pub struct Fake {
mut:
	mu     &sync.Mutex = sync.new_mutex()
	records []notification.Sent
	report fn (message string) = unsafe { nil }
}

// new installs a fake on the application that ctx carries, such as a test
// client's context, and returns it. It panics when ctx carries no
// application, or the application has a fake already.
pub fn new(ctx context.Context) &Fake {
	notifier := notification.notifier_of(ctx) or {
		panic('notificationtest: new needs the context of an application, such as client.context()')
	}
	mut f := &Fake{}
	if !notifier.fake(notification.Recorder(f)) {
		panic('notificationtest: the application already has a notification fake; keep the fake that new returned the first time, and assert on it')
	}
	return f
}

// record keeps the notification one recipient was sent.
pub fn (mut f Fake) record(sent notification.Sent) {
	f.mu.lock()
	f.records << sent
	f.mu.unlock()
}

// report_to makes failed assertions call report with their message, in
// place of panicking.
pub fn (mut f Fake) report_to(report fn (message string)) {
	f.report = report
}

// Sent is a notification of type T as one recipient was sent it.
pub struct Sent[T] {
pub:
	// notification is the notification that was sent.
	notification T
	// notifiable is the recipient.
	notifiable notification.Notifiable = notification.Notifiable(0)
	// mail is the rendered email, if the recipient got one.
	mail ?&mail.Email
	// messages are the package channels' messages, in order; message
	// takes one by its type.
	messages []notification.Message
	// queued is true when the notification was queued, and false when it
	// was sent at once.
	queued bool
	sent   notification.Sent
}

// to tells whether a recipient is the one s went to, comparing its
// address and routes on the channels the notification used.
pub fn (s Sent[T]) to[N](notifiable N) bool {
	return s.sent.to(notification.Notifiable(notifiable))
}

// message returns the first package channel message of type M in s, such
// as sent.message[discord.Message]().
pub fn (s Sent[T]) message[M]() ?M {
	for message in s.messages {
		if message is M {
			return message
		}
	}
	return none
}

// mailable returns the mailable of type M the email was rendered from,
// such as sent.mailable[mail.Message]().
pub fn (s Sent[T]) mailable[M]() ?M {
	if email := s.mail {
		if mailable := email.mailable {
			if mailable is M {
				return mailable
			}
		}
	}
	return none
}

fn (f &Fake) all() []notification.Sent {
	mut fake := unsafe { f }
	fake.mu.lock()
	defer {
		fake.mu.unlock()
	}
	return f.records.clone()
}

// sent returns the notifications of type T, one for each recipient, in
// the order they were recorded.
pub fn (f &Fake) sent[T]() []Sent[T] {
	mut out := []Sent[T]{}
	for s in f.all() {
		n := s.notification
		if n is T {
			out << Sent[T]{
				notification: n
				notifiable:   s.notifiable
				mail:         s.mail
				messages:     s.messages
				queued:       s.queued
				sent:         s
			}
		}
	}
	return out
}

// assert_sent fails unless a notification of type T was sent to a
// recipient.
pub fn (f &Fake) assert_sent[T]() {
	if f.sent[T]().len == 0 {
		f.fail('no ${typeof[T]().name} was sent')
	}
}

// assert_sent_matching fails unless a notification of type T that
// matches was sent:
//
//	sent.assert_sent_matching(fn (s notificationtest.Sent[InvoicePaid]) bool { return s.queued })
pub fn (f &Fake) assert_sent_matching[T](matches fn (Sent[T]) bool) {
	for sent in f.sent[T]() {
		if matches(sent) {
			return
		}
	}
	f.fail('no matching ${typeof[T]().name} was sent')
}

// assert_sent_to fails unless a notification of type T was sent to a
// recipient. Recipients are compared by their addresses and routes, so a
// user made in the test matches the copy a handler loaded:
//
//	sent.assert_sent_to[InvoicePaid, &User](customer)
pub fn (f &Fake) assert_sent_to[T, N](notifiable N) {
	for sent in f.sent[T]() {
		if sent.to(notifiable) {
			return
		}
	}
	f.fail('no ${typeof[T]().name} was sent to the ${typeof[N]().name}')
}

// assert_sent_to_matching fails unless a notification of type T that
// matches was sent to a recipient:
//
//	sent.assert_sent_to_matching(customer, fn (s notificationtest.Sent[InvoicePaid]) bool {
//		return s.notification.invoice == 7
//	})
pub fn (f &Fake) assert_sent_to_matching[T, N](notifiable N, matches fn (Sent[T]) bool) {
	for sent in f.sent[T]() {
		if sent.to(notifiable) && matches(sent) {
			return
		}
	}
	f.fail('no matching ${typeof[T]().name} was sent to the ${typeof[N]().name}')
}

// assert_not_sent_to fails when a notification of type T was sent to a
// recipient.
pub fn (f &Fake) assert_not_sent_to[T, N](notifiable N) {
	for sent in f.sent[T]() {
		if sent.to(notifiable) {
			f.fail('a ${typeof[T]().name} was sent to the ${typeof[N]().name}')
			return
		}
	}
}

// assert_sent_times fails unless notifications of type T went to exactly
// count recipients.
pub fn (f &Fake) assert_sent_times[T](count int) {
	sent := f.sent[T]().len
	if sent != count {
		f.fail('want ${typeof[T]().name} sent ${count} times, got ${sent}')
	}
}

// assert_not_sent fails when a notification of type T was sent.
pub fn (f &Fake) assert_not_sent[T]() {
	f.assert_sent_times[T](0)
}

// assert_nothing_sent fails when any notification was sent.
pub fn (f &Fake) assert_nothing_sent() {
	if f.all().len > 0 {
		f.fail('want no notifications sent')
	}
}

// fail reports a failed assertion with what the fake recorded.
fn (f &Fake) fail(message string) {
	recorded := f.all()
	mut lines := recorded.map('\t' + it.str())
	if lines.len == 0 {
		lines = ['\tnone']
	}
	text := '${message}\nrecorded notifications:\n${lines.join('\n')}'
	if f.report != unsafe { nil } {
		f.report(text)
		return
	}
	panic('notificationtest: ' + text)
}
