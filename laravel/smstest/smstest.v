// Module smstest replaces an application's SMS senders with a Fake that
// records text messages in place of sending them, after the Go port's
// smstest:
//
//	fn test_signing_in_texts_a_code() {
//		client := laraveltest.new(bootstrap.options())
//		texts := smstest.new(client.context())
//
//		client.post('/login', form)
//
//		texts.assert_sent(fn (message sms.Message) bool {
//			return message.to == '+15555550123'
//		})
//	}
//
// Messages are still checked, so a number that isn't in E.164 form fails
// as it would in production. A failed assertion panics with its message,
// which fails the test.
module smstest

import context
import sync
import laravel.sms

// Fake records the text messages an application sends and queues, for one
// test. new makes and installs one. It may be used from several threads.
@[heap]
pub struct Fake {
mut:
	mu      &sync.Mutex = sync.new_mutex()
	records []sms.Message
	queues  []sms.QueuedMessage
	report  fn (message string) = unsafe { nil }
}

// new installs a fake on the application that ctx carries, such as a test
// client's context, and returns it. It panics when ctx carries no
// application, or the application has a fake already.
pub fn new(ctx context.Context) &Fake {
	texter := sms.texter_of(ctx) or {
		panic('smstest: new needs the context of an application, such as client.context()')
	}
	mut f := &Fake{}
	if !texter.fake(sms.Sender(f)) {
		panic('smstest: the application already has an SMS fake; keep the fake that new returned the first time, and assert on it')
	}
	return f
}

// send records a sent message.
pub fn (mut f Fake) send(_ context.Context, message sms.Message) ! {
	f.mu.lock()
	f.records << message
	f.mu.unlock()
}

// record_queued records a queued message.
pub fn (mut f Fake) record_queued(_ context.Context, message sms.QueuedMessage) ! {
	f.mu.lock()
	f.queues << message
	f.mu.unlock()
}

// report_to makes failed assertions call report with their message, in
// place of panicking.
pub fn (mut f Fake) report_to(report fn (message string)) {
	f.report = report
}

// sent returns the messages sent, in order.
pub fn (f &Fake) sent() []sms.Message {
	mut m := f.mu
	m.lock()
	defer {
		m.unlock()
	}
	return f.records.clone()
}

// queued returns the messages queued, in order.
pub fn (f &Fake) queued() []sms.QueuedMessage {
	mut m := f.mu
	m.lock()
	defer {
		m.unlock()
	}
	return f.queues.clone()
}

// assert_sent fails unless a sent message matches.
pub fn (f &Fake) assert_sent(match_ fn (message sms.Message) bool) {
	for message in f.sent() {
		if match_(message) {
			return
		}
	}
	f.fail('smstest: expected a matching text message to be sent, but none was. Recorded:\n${f.describe()}')
}

// assert_sent_times fails unless count messages were sent.
pub fn (f &Fake) assert_sent_times(count int) {
	sent := f.sent().len
	if sent != count {
		f.fail('smstest: expected ${count} text messages to be sent, but ${sent} were. Recorded:\n${f.describe()}')
	}
}

// assert_queued fails unless a queued message matches.
pub fn (f &Fake) assert_queued(match_ fn (message sms.QueuedMessage) bool) {
	for message in f.queued() {
		if match_(message) {
			return
		}
	}
	f.fail('smstest: expected a matching text message to be queued, but none was. Recorded:\n${f.describe()}')
}

// assert_queued_times fails unless count messages were queued.
pub fn (f &Fake) assert_queued_times(count int) {
	queued := f.queued().len
	if queued != count {
		f.fail('smstest: expected ${count} text messages to be queued, but ${queued} were. Recorded:\n${f.describe()}')
	}
}

// assert_nothing_sent fails if any message was sent or queued.
pub fn (f &Fake) assert_nothing_sent() {
	if f.sent().len + f.queued().len > 0 {
		f.fail('smstest: expected no text message, but some were recorded:\n${f.describe()}')
	}
}

fn (f &Fake) fail(message string) {
	if f.report != unsafe { nil } {
		f.report(message)
		return
	}
	panic(message)
}

fn (f &Fake) describe() string {
	mut lines := []string{}
	for message in f.sent() {
		lines << '  sent to ${message.to}: ${go_quote(message.text)}'
	}
	for message in f.queued() {
		lines << '  queued via ${message.sender} to ${message.to}: ${go_quote(message.text)}'
	}
	if lines.len == 0 {
		return '  (nothing)'
	}
	return lines.join('\n')
}

fn go_quote(s string) string {
	mut out := []u8{cap: s.len + 2}
	out << `"`
	for c in s.bytes() {
		match c {
			`"`, `\\` {
				out << `\\`
				out << c
			}
			`\n` {
				out << `\\`
				out << `n`
			}
			`\t` {
				out << `\\`
				out << `t`
			}
			else {
				out << c
			}
		}
	}
	out << `"`
	return out.bytestr()
}
