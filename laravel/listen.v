module laravel

import context
import time
import laravel.event
import laravel.queue

// Listener is one of the application's event listeners: an event.Listener,
// made with event.listen or event.listen_at_dispatch, or a QueuedListener,
// made with listen_queued, as the Go port's laravel.Listener.
pub type Listener = QueuedListener | event.Listener

// QueuedListener handles an event by queueing a job, as the Go port's
// laravel.QueuedListener: listen_queued makes one.
pub struct QueuedListener {
	job        queue.Definition
	job_type   string
	connection string
	wait       time.Duration
	bind       fn (connection string, wait time.Duration) event.Listener = unsafe { nil }
}

// listen_queued returns a listener that turns each dispatched event of type
// E into a job of type J and queues it, as Laravel's ShouldQueue listeners
// and the Go port's laravel.ListenQueued:
//
//	listeners: [laravel.listen_queued(fn (e OrderPlaced) SendReceipt {
//		return SendReceipt{order_id: e.order_id}
//	})]
//
// Its job is listed with the application's jobs, so a worker runs it. The
// job takes its queue and retries from its job_options, and a job with a
// should_queue method that returns false isn't queued at all. Inside a
// database transaction, the listener waits for the commit, as listen does.
pub fn listen_queued[E, J](job fn (event E) J) QueuedListener {
	return QueuedListener{
		job:      queue.job[J]()
		job_type: typeof[J]().name
		bind:     fn [job] [E, J](connection string, wait time.Duration) event.Listener {
			return event.listen[E](fn [job, connection, wait] [E, J](ctx context.Context, e E) ! {
				j := job(e)
				$if J is queue.ShouldQueue {
					if !j.should_queue() {
						return
					}
				}
				mut q := queue.from(ctx)
				if connection != '' {
					q = q.connection(connection)
				}
				if wait > 0 {
					q = q.delay(wait)
				}
				q.dispatch[J](ctx, j)!
			})
		}
	}
}

// connection returns a copy of the listener that queues its jobs on the
// named connection, rather than the application's default.
pub fn (l QueuedListener) connection(name string) QueuedListener {
	return QueuedListener{
		...l
		connection: name
	}
}

// delay returns a copy of the listener whose jobs wait d before a worker
// runs them.
pub fn (l QueuedListener) delay(d time.Duration) QueuedListener {
	return QueuedListener{
		...l
		wait: d
	}
}

fn bind_listeners(listeners []Listener) []event.Listener {
	mut bound := []event.Listener{cap: listeners.len}
	for l in listeners {
		bound << match l {
			event.Listener { l }
			QueuedListener { l.bind(l.connection, l.wait) }
		}
	}
	return bound
}

// queued_jobs returns the jobs of the queued listeners, for the
// application's workers to run.
fn queued_jobs(listeners []Listener) []queue.Definition {
	mut jobs := []queue.Definition{}
	for l in listeners {
		if l is QueuedListener {
			jobs << l.job
		}
	}
	return jobs
}

// check_listeners reports a queued listener whose connection the
// application doesn't have.
fn check_listeners(listeners []Listener, q queue.Queue) []string {
	mut problems := []string{}
	for l in listeners {
		if l is QueuedListener && l.connection != '' {
			q.check_connection(l.connection) or {
				problems << 'laravel: the queued listener ${l.job_type} can\'t push to the queue connection "${l.connection}": ${err.msg()}'
			}
		}
	}
	return problems
}
