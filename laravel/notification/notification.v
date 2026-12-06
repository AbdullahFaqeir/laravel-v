// Module notification sends short updates to users, such as a paid
// invoice or a team invite, by email and on channels that packages add,
// such as SMS or a chat service. It ports the Go port's notification
// package.
//
// A notification is a type with a messages method that builds what one
// recipient receives:
//
//	struct InvoicePaid {
//		invoice models.Invoice
//	}
//
//	fn (n InvoicePaid) messages(user &models.User) !notification.Messages {
//		return notification.Messages{
//			mail: mail.Message{
//				subject: 'Invoice #${n.invoice.id} is paid'
//			}
//		}
//	}
//
// send delivers it at once, and queue leaves it to a queue worker:
//
//	notification.send(r, InvoicePaid{invoice}, [customer])!
//	notification.queue(r, InvoicePaid{invoice}, [customer])!
//
// send_all and queue_all take a list of models when the notification takes
// a pointer to one, and Routes sends to addresses without a model.
module notification

import context
import sync
import time
import laravel.db
import laravel.mail

// Notifiable is a recipient of a notification, such as a user, or Routes.
// Any value is one.
pub interface Notifiable {}

// Route is where a recipient receives a channel, such as a mail.Address
// or a phone number. Any value is one.
pub interface Route {}

// Message is what a package channel sends, such as a text message. Any
// value is one; the channel that sends its type delivers it.
pub interface Message {}

// Notification is a notification as a fake records it. Any value is one;
// send and queue take a type with a messages method.
pub interface Notification {}

// Validator is a channel message that checks itself: send and queue call
// validate on every message before anything goes out.
pub interface Validator {
	validate() !
}

// Messages are what one recipient receives. A channel left empty is
// skipped for the recipient.
pub struct Messages {
pub:
	// mail is the email that goes to the recipient's mail.Recipient
	// address. Don't give the mailable recipients of its own.
	mail ?mail.Mailable
	// channels are messages for channels that packages add, such as SMS.
	// Each goes to the channel registered for its type.
	channels []Message
}

// Routes is a recipient without a model, which names where it receives
// each channel, such as an operations mailbox:
//
//	notification.routes({'mail': notification.Route(mail.addr('ops@example.com'))})
//
// Each route must be the type its channel takes, such as a mail.Address
// for mail.
pub type Routes = map[string]Route

// routes makes Routes from a map literal.
pub fn routes(m map[string]Route) Routes {
	return Routes(m)
}

// Notifier delivers notifications on its channels. An application builds
// one, which send and queue use; new builds one directly.
//
// on_connection, on_queue and delay return a changed copy, so a notifier
// can be shared.
pub struct Notifier {
	// app is nil in a notifier that the module's on_connection, on_queue
	// or delay started, until a ctx gives it the application's.
	app       &App = unsafe { nil }
	placement Placement
}

// App is what every notifier of an application shares.
@[heap]
pub struct App {
	mailer   ?mail.Mailer
	channels map[string]Channel
	// order lists the package channels in the order they were given, to
	// find the channel that sends a message.
	order []string
	queue ?QueueFunc
mut:
	mu       &sync.Mutex = sync.new_mutex()
	recorder ?Recorder
}

struct Placement {
	connection string
	queue      string
	delay      time.Duration
}

// Options are what new builds a notifier from.
@[params]
pub struct Options {
pub:
	// mailer renders and sends notification email.
	mailer ?mail.Mailer
	// channels are the channels that packages add.
	channels []Channel
	// queue queues the deliveries of package channels for queue. Without
	// one, queue fails for package channels.
	queue ?QueueFunc
}

// new builds a notifier with the mail channel and the channels given, and
// returns the problems it finds: a channel without a name, or two
// channels with one name or one message type.
pub fn new(opts Options) (&Notifier, []string) {
	mut channels := map[string]Channel{}
	channels[mail_channel] = new_mail_channel()
	mut order := []string{}
	mut problems := []string{}
	mut by_type := map[string]string{}
	for ch in opts.channels {
		if ch.name == '' {
			problems << 'notification: a channel has no name: build channels with notification.channel'
		} else if ch.name in channels {
			problems << 'notification: two channels are named ${go_quote(ch.name)}'
		} else if ch.message_type in by_type {
			problems << 'notification: the channels ${go_quote(by_type[ch.message_type])} and ${go_quote(ch.name)} both send ${ch.message_type}'
		} else {
			channels[ch.name] = ch
			by_type[ch.message_type] = ch.name
			order << ch.name
		}
	}
	app := &App{
		mailer:   opts.mailer
		channels: channels
		order:    order
		queue:    opts.queue
	}
	return &Notifier{
		app: app
	}, problems
}

// fake makes recorder take every notification in place of the channels,
// as notificationtest.new does. Messages are still built, rendered and
// checked. It returns false, and changes nothing, when a fake is there
// already.
pub fn (n Notifier) fake(recorder Recorder) bool {
	mut app := n.app
	app.mu.lock()
	defer {
		app.mu.unlock()
	}
	if _ := app.recorder {
		return false
	}
	app.recorder = recorder
	return true
}

fn (n Notifier) recorder() ?Recorder {
	mut app := n.app
	app.mu.lock()
	defer {
		app.mu.unlock()
	}
	return app.recorder
}

// send builds a notification for each recipient and delivers it at once:
//
//	notifier.send(ctx, InvoicePaid{invoice}, [customer])!
//
// Every message for every recipient is built, rendered and checked before
// any is delivered, so a message that fails sends nothing. Messages then go
// out in order, each recipient's email first. A channel that fails stops
// the send with its error; what went out before stays sent.
pub fn (n Notifier) send[T, N](ctx context.Context, notice T, notifiables []N) ! {
	send_list(n.bind(ctx, 'notification.Notifier.send'), ctx, notice, notifiables)!
}

// queue builds a notification for each recipient, as send does, and
// queues a job for each recipient and channel:
//
//	notifier.on_queue('notifications').queue(ctx, InvoicePaid{invoice}, [customer])!
//
// Email is queued as mail.Mailer.queue_email queues it, on
// MAIL_QUEUE_CONNECTION and MAIL_QUEUE unless on_connection or on_queue
// name others. A package channel's message is written as JSON, encrypted
// with APP_KEY, and goes to the channel's connection and queue, or the
// queue's defaults. A job tries three times, and stops at once at an
// error whose permanent method returns true. When queueing a job fails,
// queue returns the error; jobs queued before it stay queued.
pub fn (n Notifier) queue[T, N](ctx context.Context, notice T, notifiables []N) ! {
	queue_list(n.bind(ctx, 'notification.Notifier.queue'), ctx, notice, notifiables)!
}

// send_all delivers a notification at once to each item of a list when
// the notification takes a pointer, such as a list of models a query
// returned.
pub fn (n Notifier) send_all[T, N](ctx context.Context, notice T, notifiables []N) ! {
	send_list(n.bind(ctx, 'notification.Notifier.send_all'), ctx, notice, pointers(notifiables))!
}

// queue_all queues a notification for each item of a list when the
// notification takes a pointer, such as a list of models a query
// returned.
pub fn (n Notifier) queue_all[T, N](ctx context.Context, notice T, notifiables []N) ! {
	queue_list(n.bind(ctx, 'notification.Notifier.queue_all'), ctx, notice, pointers(notifiables))!
}

fn pointers[N](items []N) []&N {
	mut out := []&N{cap: items.len}
	for i in 0 .. items.len {
		out << &items[i]
	}
	return out
}

fn send_list[T, N](n Notifier, ctx context.Context, notice T, notifiables []N) ! {
	outgoing := prepare_all(n.app, ctx, notice, notifiables)!
	if mut recorder := n.recorder() {
		for sent in outgoing {
			recorder.record(sent)
		}
		return
	}
	for sent in outgoing {
		for d in sent.deliveries {
			n.app.deliver_now(ctx, d) or {
				return failed_on[T](d.channel.name, err)
			}
		}
	}
}

fn queue_list[T, N](n Notifier, ctx context.Context, notice T, notifiables []N) ! {
	mut outgoing := prepare_all(n.app, ctx, notice, notifiables)!
	// Every message is encoded before any is queued or recorded, so a
	// message that can't be queued fails with a fake as it does without.
	for mut sent in outgoing {
		for mut d in sent.deliveries {
			d.encode() or { return failed_on[T](d.channel.name, err) }
		}
	}
	if mut recorder := n.recorder() {
		db.after_commit(ctx, fn [mut recorder, outgoing] (_ context.Context) ! {
			for sent in outgoing {
				recorder.record(Sent{
					...sent
					queued: true
				})
			}
		})!
		return
	}
	for sent in outgoing {
		for d in sent.deliveries {
			n.queue_delivery(ctx, d) or {
				return failed_on[T](d.channel.name, err)
			}
		}
	}
}

fn prepare_all[T, N](app &App, ctx context.Context, notice T, notifiables []N) ![]Sent {
	mut outgoing := []Sent{}
	for notifiable in notifiables {
		messages := notice.messages(notifiable) or {
			return error('notification: ${typeof[T]().name} for ${typeof[N]().name}: ${err.msg()}')
		}
		sent := app.prepare(ctx, Notifiable(notifiable), messages, typeof[T]().name) or {
			return error('notification: ${typeof[T]().name} for ${typeof[N]().name}: ${err.msg()}')
		}
		if sent.deliveries.len > 0 {
			outgoing << Sent{
				...sent
				notification: Notification(notice)
			}
		}
	}
	return outgoing
}

// prepare builds and checks what one recipient receives, and pairs each
// message with the recipient's route on its channel. Channels the
// recipient has no route for are left out.
fn (app &App) prepare(ctx context.Context, notifiable Notifiable, messages Messages, name string) !Sent {
	mut email := ?&mail.Email(none)
	mut sent_messages := []Message{}
	mut deliveries := []Delivery{}
	if mailable := messages.mail {
		ch := app.channels[mail_channel] or { panic('notification: the mail channel is missing') }
		route, has := ch.route_of(notifiable)!
		if has {
			rendered := app.render(ctx, mailable, route as mail.Address)!
			email = rendered
			deliveries << Delivery{
				channel: ch
				route:   route
				message: Message(rendered)
				email:   rendered
			}
		}
	}
	for message in messages.channels {
		ch := app.channel_for(message)!
		route, has := ch.route_of(notifiable)!
		if !has {
			continue
		}
		ch.check(message) or { return error('the ${ch.name} message: ${err.msg()}') }
		sent_messages << message
		deliveries << Delivery{
			channel: ch
			route:   route
			message: message
		}
	}
	return Sent{
		notification_name: name
		notifiable:        notifiable
		mail:              email
		messages:          sent_messages
		deliveries:        deliveries
	}
}

// deliver_now sends one delivery: an email through the notifier's
// mailer, and other messages through their channel.
fn (app &App) deliver_now(ctx context.Context, d Delivery) ! {
	if email := d.email {
		app.send_mail(ctx, email)!
		return
	}
	d.channel.send(ctx, d.route, d.message)!
}

fn (app &App) channel_for(message Message) !Channel {
	for name in app.order {
		ch := app.channels[name] or { continue }
		if ch.accepts(message) {
			return ch
		}
	}
	return error('notification: no channel sends ${message_type_name(message)}: register the channel\'s package, or add the channel to Options.notification_channels')
}

fn message_type_name(message Message) string {
	return message.type_name()
}

// Delivery is one built message on its way to one recipient's route on
// one channel.
struct Delivery {
	channel Channel
	route   Route
	message Message
	// email is the message when the channel is mail.
	email ?&mail.Email
mut:
	// queued is the encoded route and message of a package channel's
	// queued delivery.
	queued string
}

// encode sets queued for a package channel's message, and checks that an
// email can be queued, as mail.Mailer.queue_email encodes it again to
// queue it.
fn (mut d Delivery) encode() ! {
	if email := d.email {
		mail.check_queueable(email)!
		return
	}
	d.queued = d.channel.encode(d.route, d.message) or {
		return error("the ${d.channel.name} message can't be queued: ${err.msg()}")
	}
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

// ChannelError is a channel's failure to send or queue a notification:
// cause is the channel's own error, such as a provider's refusal.
pub struct ChannelError {
	Error
pub:
	notification string
	channel      string
	cause        IError
}

pub fn (e ChannelError) msg() string {
	return 'notification: ${e.notification} on ${e.channel}: ${e.cause.msg()}'
}

// unwrap is the error's cause.
pub fn (e ChannelError) unwrap() IError {
	return e.cause
}

pub fn (e ChannelError) code() int {
	return e.cause.code()
}

fn failed_on[T](channel string, err IError) IError {
	return ChannelError{
		notification: typeof[T]().name
		channel:      channel
		cause:        err
	}
}
