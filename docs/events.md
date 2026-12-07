# Events

- [Introduction](#introduction)
- [Defining Events](#defining-events)
- [Defining Listeners](#defining-listeners)
- [Registering Listeners](#registering-listeners)
- [Queued Event Listeners](#queued-event-listeners)
- [Dispatching Events](#dispatching-events)
    - [Dispatching Events After Database Transactions](#dispatching-events-after-database-transactions)
    - [Muting Events](#muting-events)
- [Model Events](#model-events)
- [Broadcasting Events](#broadcasting-events)
- [Testing](#testing)

<a name="introduction"></a>
## Introduction

Events provide a simple observer pattern implementation, allowing you to
subscribe and listen for things that happen in your application. They
decouple parts of it: a single event can have several listeners that
don't depend on each other. For example, you may wish to send a Slack
notification each time an order ships; rather than coupling your order
code to Slack, dispatch an `OrderShipped` event, which a listener turns
into the notification.

<a name="defining-events"></a>
## Defining Events

An event is a plain struct. The starter keeps them in `events/`:

```v
module events

pub struct OrderShipped {
pub:
	order_id i64
}
```

<a name="defining-listeners"></a>
## Defining Listeners

A listener is a function of one event type:

```v
module listeners

import context
import events

fn send_shipment_notification(ctx context.Context, e events.OrderShipped) ! {
	// Access the order using e.order_id...
}
```

A listener's error stops the listeners after it and fails the dispatch.
`continue_on_error()` lets the others run, and the dispatch returns every
error.

<a name="registering-listeners"></a>
## Registering Listeners

Listeners are listed in the `listeners` option; the starter's are in
`listeners.all()`:

```v
pub fn all() []laravel.Listener {
	return [
		laravel.Listener(event.listen(send_shipment_notification)),
		event.listen_at_dispatch(reserve_stock),
	]
}
```

Listeners run in the order they are listed, after any a package
registered.

<a name="queued-event-listeners"></a>
## Queued Event Listeners

A listener that does slow work, such as sending an email, should queue
it. `laravel.listen_queued` turns each event into a [job](queues.md) and
queues it:

```v
laravel.listen_queued(fn (e events.OrderShipped) SendShipmentNotification {
	return SendShipmentNotification{
		order_id: e.order_id
	}
}).delay(time.minute)
```

The job is listed with the application's jobs for you, takes its queue
and retries from its `job_options`, and isn't queued when its
`should_queue` method returns false. `connection(name)` and `delay(d)`
choose where and when.

<a name="dispatching-events"></a>
## Dispatching Events

```v
pub fn ship(mut r web.Request) web.Response {
	order := model.from_route[models.Order](r, 'order') or { return web.fail(err) }
	// Order shipment logic...
	event.dispatch(r, events.OrderShipped{
		order_id: order.id
	}) or { return web.fail(err) }
	return web.redirect('/orders')
}
```

<a name="dispatching-events-after-database-transactions"></a>
### Dispatching Events After Database Transactions

An event dispatched inside a database transaction waits for the commit,
and is dropped if the transaction rolls back, so listeners never see
work that didn't happen. A listener made with `listen_at_dispatch` runs
at once instead.

<a name="muting-events"></a>
### Muting Events

`event.muted(ctx)` returns a context whose events reach no listener, for
bulk work that shouldn't send email, such as a seeder:

```v
quiet := event.muted(ctx)
factories.user().create_many(quiet, 100)!
```

<a name="model-events"></a>
## Model Events

Model writes dispatch `model.Created[T]`, `model.Updated[T]` (with the
columns that changed, before and after) and `model.Deleted[T]`, which you
listen to like any event:

```v
event.listen(fn (ctx context.Context, e model.Created[models.User]) ! {
	welcome(ctx, e.model)!
})
```

<a name="broadcasting-events"></a>
## Broadcasting Events

An event with a `broadcast_on` method is also published to browsers over
WebSockets when it's dispatched. See [Broadcasting](broadcasting.md).

<a name="testing"></a>
## Testing

`eventtest.new` records events in place of running their listeners:

```v
fn test_orders_can_be_shipped() {
	client := tests.new(laraveltest.Setup{})
	fake := eventtest.new(client.context(), eventtest.Options{})

	client.post('/orders/1/ship', {}).assert_redirect('/orders')

	fake.assert_dispatched[events.OrderShipped]()
	fake.assert_dispatched_matching[events.OrderShipped](fn (e events.OrderShipped) bool {
		return e.order_id == 1
	})
	fake.assert_not_dispatched[events.OrderFailedToShip]()
}
```

`Options.only` records just the events you name (with
`eventtest.name_of[E]()`), and `except` lets the ones you name run.
