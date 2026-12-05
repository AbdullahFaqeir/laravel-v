// Module listeners holds the application's event listeners.
module listeners

import context
import laravel.event
import events

// all lists the listeners that bootstrap registers.
pub fn all() []event.Listener {
	return [
		event.listen(handle_example),
	]
}

// handle_example runs for each events.ExampleEvent. Dispatched inside a
// database transaction, it waits for the commit.
fn handle_example(_ context.Context, e events.ExampleEvent) ! {
	_ = e.id
}
