module broadcast

import context

const broadcaster_key = 'laravel.broadcast.broadcaster'

// with_broadcaster returns a copy of ctx carrying an application's
// broadcaster. An application's contexts carry it already.
pub fn with_broadcaster(ctx context.Context, b Broadcaster) context.Context {
	boxed := &Broadcaster{
		...b
	}
	return context.with_value(ctx, broadcaster_key, context.Any(boxed))
}

// broadcaster_of returns the broadcaster ctx carries, if any.
pub fn broadcaster_of(ctx context.Context) ?Broadcaster {
	if v := ctx.value(broadcaster_key) {
		if v is &Broadcaster {
			return *v
		}
	}
	return none
}

// from returns the broadcaster of the application ctx carries, for what
// the module's functions don't cover, such as broadcasting an event
// without running its listeners:
//
//	broadcast.from(r.ctx).event(r.ctx, OrderShipped{order_id: 42})!
//
// It panics when ctx carries no application, such as
// context.background().
pub fn from(ctx context.Context) Broadcaster {
	return from_function(ctx, 'broadcast.from')
}

fn from_function(ctx context.Context, function string) Broadcaster {
	return broadcaster_of(ctx) or {
		panic(function +
			" needs the application's context, but ctx doesn't carry it: pass the request's, the ctx that your command or job received, or client.context() in a test, not context.background()")
	}
}

// event broadcasts an event with the broadcaster of the application ctx
// carries, as Broadcaster.event does. event.dispatch calls it for each
// dispatched Event, before the event's listeners.
pub fn event[E](ctx context.Context, e E) ! {
	from_function(ctx, 'broadcast.event').event(ctx, e)!
}

// send queues a message on channel with the application's broadcaster,
// as Broadcaster.send does:
//
//	broadcast.send(ctx, broadcast.private('exports.42'), 'export.progress', {'percent': 75})!
//
// It panics when ctx carries no application.
pub fn send[T](ctx context.Context, channel Channel, name string, payload T) ! {
	from_function(ctx, 'broadcast.send').send(ctx, channel, name, payload)!
}

// send_now publishes a message on channel at once, without the queue,
// and returns the connection's error. It panics when ctx carries no
// application.
pub fn send_now[T](ctx context.Context, channel Channel, name string, payload T) ! {
	from_function(ctx, 'broadcast.send_now').send_now(ctx, channel, name, payload)!
}

// via returns a broadcaster that publishes through the connection called
// name, unless an event names its own with broadcast_via. It finds the
// application in the ctx it publishes with:
//
//	broadcast.via('reverb').send(ctx, broadcast.private('exports.42'), 'export.progress', progress)!
pub fn via(name string) Broadcaster {
	return Broadcaster{
		via: name
	}
}

// on_connection returns a broadcaster that queues broadcasts on the queue
// connection called name, unless an event's broadcast_queue names
// another. It finds the application in the ctx it publishes with.
pub fn on_connection(name string) Broadcaster {
	return Broadcaster{
		queue_connection: name
	}
}

// on_queue returns a broadcaster that queues broadcasts on the queue
// called name, unless an event's broadcast_queue names another. It finds
// the application in the ctx it publishes with:
//
//	broadcast.on_queue('exports').send(ctx, broadcast.private('exports.42'), 'export.progress', progress)!
pub fn on_queue(name string) Broadcaster {
	return Broadcaster{
		queue: name
	}
}
