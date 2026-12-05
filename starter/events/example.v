// Module events holds the application's events: plain structs that code
// dispatches with event.dispatch(ctx, events.ExampleEvent{id: 1}).
module events

// ExampleEvent is an example event.
pub struct ExampleEvent {
pub:
	id u64
}
