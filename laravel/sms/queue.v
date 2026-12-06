module sms

import context
import time
import laravel.crypt
import laravel.queue as queues

// queue_delivery is the application's QueueFunc: it encrypts a message
// with APP_KEY and dispatches a DeliverSMS job for it.
pub fn queue_delivery(ctx context.Context, message QueuedMessage, encoded string) ! {
	sealed := crypt.encrypt_string(ctx, encoded)!
	mut q := queues.from(ctx)
	if message.connection != '' {
		q = q.connection(message.connection)
	}
	q.on_queue(message.queue).delay(message.delay).dispatch(ctx, DeliverSMS{
		sender:  message.sender
		message: sealed
	})!
}

// DeliverSMS is the job that sends a queued text message. It names the
// sender in the clear and keeps the message encrypted.
pub struct DeliverSMS {
pub:
	sender  string
	message string
}

pub fn (j DeliverSMS) job_name() string {
	return 'laravel.sms.deliver'
}

pub fn (j DeliverSMS) job_options() queues.Options {
	return delivery_options
}

const delivery_options = queues.Options{
	tries:   3
	backoff: [10 * time.second, time.minute]
}

pub fn (j DeliverSMS) handle(ctx context.Context) ! {
	data := crypt.decrypt_string(ctx, j.message) or {
		if err.msg() in [crypt.error_invalid_payload, crypt.error_invalid_mac, crypt.error_decrypt] {
			return queues.fail(err)
		}
		return err
	}
	texter := texter_of(ctx) or { panic("laravel.sms.deliver needs the application's context") }
	texter.deliver(ctx, j.sender, data) or {
		if err is RejectedError {
			if err.permanent() {
				return queues.fail(err)
			}
		}
		return err
	}
}

// delivery_job defines DeliverSMS for the application's jobs.
pub fn delivery_job() queues.Definition {
	return queues.job[DeliverSMS]()
}
