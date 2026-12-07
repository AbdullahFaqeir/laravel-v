module laravel

import context
import time
import laravel.broadcast
import laravel.config
import laravel.log
import laravel.queue

// new_broadcaster returns the broadcaster config.broadcasting describes,
// with the problems that stop the application: the default connection
// must work when it starts. Another connection that can't fails each
// broadcast through it. Queued broadcasts go to the application's queue.
fn new_broadcaster(cfg &config.Config, logger &log.Logger) (broadcast.Broadcaster, []string) {
	settings := cfg.broadcasting
	mut problems := []string{}
	mut connections := map[string]broadcast.Connection{}
	mut names := settings.connections.keys()
	names.sort()
	for name in names {
		connection := settings.connections[name] or { continue }
		match connection.driver {
			'reverb' {
				connections[name] = broadcast.Reverb{
					app_id:  connection.app_id
					key:     connection.key
					secret:  connection.secret
					url:     connection.url
					timeout: connection.timeout
				}
			}
			'log' {
				connections[name] = broadcast.Log{
					logger: logger.in_package('laravel/broadcast')
				}
			}
			'discard' {
				connections[name] = broadcast.Discard{}
			}
			else {
				problems << 'laravel: the broadcast connection ${name} has the driver "${connection.driver}", which isn\'t one: use reverb, log, or discard'
			}
		}
	}
	name := if settings.connection != '' { settings.connection } else { 'discard' }
	if def := connections[name] {
		if def is broadcast.Reverb {
			def.validate() or {
				problems << 'laravel: BROADCAST_CONNECTION is set to ${name}: ${err.msg()}'
			}
		}
	} else if problems.len == 0 {
		problems << 'laravel: BROADCAST_CONNECTION is set to "${name}", which isn\'t a broadcast connection: use reverb, log, or discard, or add it to config.broadcasting.connections'
	}
	return broadcast.new(
		default:          name
		connections:      connections
		enqueue:          queue_broadcast
		queue_connection: settings.queue_connection
		queue:            settings.queue
	), problems
}

// queue_broadcast dispatches a job that publishes the message.
fn queue_broadcast(ctx context.Context, message broadcast.QueuedMessage) ! {
	mut q := queue.from(ctx)
	if message.queue_connection != '' {
		q = q.connection(message.queue_connection)
	}
	q.on_queue(message.queue).dispatch(ctx, DeliverBroadcast{
		message: message.json()
	})!
}

// DeliverBroadcast is the job that publishes a queued broadcast. It holds
// the channels, name, payload and socket that the dispatch checked, as
// the message's JSON, so every try publishes the same message with the
// worker's credentials. A refusal that can't change, such as a 401 for a
// wrong secret, fails it without another try.
//
// The Go port's job holds the message as a JSON object; V's decoder can't
// keep a payload's bytes in one, so here it's a string of JSON.
pub struct DeliverBroadcast {
pub:
	message string
}

pub fn (j DeliverBroadcast) job_name() string {
	return 'laravel.broadcast.deliver'
}

pub fn (j DeliverBroadcast) job_options() queue.Options {
	return broadcast_delivery_options
}

const broadcast_delivery_options = queue.Options{
	tries:   3
	backoff: [time.second, 5 * time.second]
}

pub fn (j DeliverBroadcast) handle(ctx context.Context) ! {
	message := broadcast.decode_message(j.message) or { return queue.fail(err) }
	broadcast.from(ctx).publish(ctx, message) or {
		if err is broadcast.RejectedError {
			if err.permanent() {
				return queue.fail(err)
			}
		}
		return err
	}
}
