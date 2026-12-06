module notification

import laravel.mail

// Recorder takes notifications in place of the channels in tests, as
// notificationtest's Fake does. With one, the notifier still builds,
// renders and checks every message, and encodes every queued one, so a
// view, a check or an encoding that fails fails the test. A notification
// queued inside a database transaction reaches the recorder once the
// transaction commits.
pub interface Recorder {
mut:
	// record keeps what one recipient was sent. It may be called from
	// several threads at once.
	record(sent Sent)
}

// Sent is a notification built for one recipient, with the message for
// each channel.
pub struct Sent {
pub:
	// notification is the notification that was sent.
	notification Notification = Notification(0)
	// notification_name names its type, such as main.InvoicePaid.
	notification_name string
	// notifiable is the recipient.
	notifiable Notifiable = Notifiable(0)
	// mail is the rendered email, if the recipient got one.
	mail ?&mail.Email
	// messages are the package channels' messages, in order.
	messages []Message
	// queued is true when queue sent the notification, and false for
	// send.
	queued bool
mut:
	deliveries []Delivery
}

// to tells whether a recipient is the one s went to, comparing its route
// on every channel the notification used.
pub fn (s Sent) to(notifiable Notifiable) bool {
	for d in s.deliveries {
		found := d.channel.route(notifiable)
		if !found.receives || !found.has || !d.channel.same(found.route, d.route) {
			return false
		}
	}
	return s.deliveries.len > 0
}

// str describes the notification and where it went, for a fake's
// failures.
pub fn (s Sent) str() string {
	mut channels := []string{}
	for d in s.deliveries {
		channels << d.channel.describe(d.route, d.message)
	}
	queued := if s.queued { ' (queued)' } else { '' }
	return '${s.notification_name}${queued} by ${channels.join(' and ')}'
}
