module notification

import context
import time
import laravel.crypt
import laravel.queue as queues

// QueuedMessage is a package channel's message on its way to the queue,
// written as JSON, and where and when it goes.
pub struct QueuedMessage {
pub:
	// channel names the channel that delivers the message.
	channel string
	// data is the route and the message as JSON, which deliver takes.
	data string
	// connection names the queue connection; empty is the default one.
	connection string
	// queue names the queue on that connection; empty is its default.
	queue string
	// delay is how long the message waits before a worker may send it.
	delay time.Duration
}

// QueueFunc queues a package channel's delivery. Give one in
// Options.queue; queue_delivery is the application's.
pub type QueueFunc = fn (ctx context.Context, message QueuedMessage) !

// on_connection returns the notifier, queueing jobs on the queue
// connection called name.
pub fn (n Notifier) on_connection(name string) Notifier {
	return Notifier{
		...n
		placement: Placement{
			...n.placement
			connection: name
		}
	}
}

// on_queue returns the notifier, queueing jobs on the queue called name.
pub fn (n Notifier) on_queue(name string) Notifier {
	return Notifier{
		...n
		placement: Placement{
			...n.placement
			queue: name
		}
	}
}

// delay returns the notifier, holding queued notifications for d before a
// worker sends them. It changes nothing for send.
pub fn (n Notifier) delay(d time.Duration) Notifier {
	return Notifier{
		...n
		placement: Placement{
			...n.placement
			delay: d
		}
	}
}

// deliver sends a package channel's queued message through the channel
// called channel. Queue workers call it for the jobs queue made. It fails
// when there's no such channel, when data doesn't decode, or when the
// channel fails.
pub fn (n Notifier) deliver(ctx context.Context, channel string, data string) ! {
	c := n.app.channels[channel] or {
		return error("notification: there's no channel named ${go_quote(channel)} to send a queued message")
	}
	if c.deliver == unsafe { nil } {
		return error("notification: the ${channel} channel doesn't send queued messages")
	}
	c.deliver(ctx, data)!
}

// queue_delivery queues one recipient's message on one channel.
fn (n Notifier) queue_delivery(ctx context.Context, d Delivery) ! {
	p := n.placement
	if email := d.email {
		mailer := n.app.mailer or { panic('notification: the notifier has no mailer: set Options.mailer') }
		mailer.on_connection(p.connection).on_queue(p.queue).delay(p.delay).queue_email(ctx,
			email)!
		return
	}
	push := n.app.queue or {
		return error('notification: queue needs Options.queue, which laravel.new sets')
	}
	push(ctx, QueuedMessage{
		channel:    d.channel.name
		data:       d.queued
		connection: first_of(p.connection, d.channel.connection)
		queue:      first_of(p.queue, d.channel.queue)
		delay:      p.delay
	})!
}

fn first_of(values ...string) string {
	for v in values {
		if v != '' {
			return v
		}
	}
	return ''
}

// queue_delivery is the application's QueueFunc: it encrypts a message
// with APP_KEY and dispatches a DeliverNotification job for it.
pub fn queue_delivery(ctx context.Context, message QueuedMessage) ! {
	sealed := crypt.encrypt_string(ctx, message.data)!
	mut q := queues.from(ctx)
	if message.connection != '' {
		q = q.connection(message.connection)
	}
	q.on_queue(message.queue).delay(message.delay).dispatch(ctx, DeliverNotification{
		channel: message.channel
		message: sealed
	})!
}

// DeliverNotification is the job that sends one recipient's message on a
// package channel. It names the channel in the clear, so a failed job
// shows where it was going, and keeps the route and the message
// encrypted.
pub struct DeliverNotification {
pub:
	channel string
	message string
}

pub fn (j DeliverNotification) job_name() string {
	return 'laravel.notification.deliver'
}

pub fn (j DeliverNotification) job_options() queues.Options {
	return delivery_options
}

const delivery_options = queues.Options{
	tries:   3
	backoff: [10 * time.second, time.minute]
}

pub fn (j DeliverNotification) handle(ctx context.Context) ! {
	data := crypt.decrypt_string(ctx, j.message) or {
		if err.msg() in [crypt.error_invalid_payload, crypt.error_invalid_mac, crypt.error_decrypt] {
			return queues.fail(err)
		}
		return err
	}
	notifier := notifier_of(ctx) or {
		panic("laravel.notification.deliver needs the application's context")
	}
	notifier.deliver(ctx, j.channel, data) or { return settle(err) }
}

// delivery_job defines DeliverNotification for the application's jobs.
pub fn delivery_job() queues.Definition {
	return queues.job[DeliverNotification]()
}

// Permanent is a provider's error that tells whether sending again can
// succeed.
pub interface Permanent {
	IError
	permanent() bool
}

// settle fails a delivery for good when the channel's error is
// permanent, and retries it otherwise.
fn settle(err IError) IError {
	if err is Permanent {
		if err.permanent() {
			return queues.fail(err)
		}
	}
	return err
}
