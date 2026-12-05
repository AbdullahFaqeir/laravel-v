// Module listeners holds the application's event listeners.
module listeners

import context
import laravel
import laravel.event
import events

// all lists the listeners that bootstrap registers: event.listen and
// event.listen_at_dispatch run a function, and laravel.listen_queued
// queues a job for each event.
pub fn all() []laravel.Listener {
	return [
		laravel.Listener(event.listen(handle_example)),
	]
}

// handle_example runs for each events.ExampleEvent. Dispatched inside a
// database transaction, it waits for the commit.
fn handle_example(_ context.Context, e events.ExampleEvent) ! {
	_ = e.id
}
