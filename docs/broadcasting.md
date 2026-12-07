# Broadcasting

- [Introduction](#introduction)
- [Server Side Installation](#server-side-installation)
    - [Reverb](#reverb)
    - [Configuration](#configuration)
- [Client Side Installation](#client-side-installation)
- [Concept Overview](#concept-overview)
- [Defining Broadcast Events](#defining-broadcast-events)
    - [Broadcast Name](#broadcast-name)
    - [Broadcast Data](#broadcast-data)
    - [Broadcast Conditions](#broadcast-conditions)
    - [Only to Others](#only-to-others)
- [Authorizing Channels](#authorizing-channels)
    - [Presence Channels](#presence-channels)
- [Broadcasting Without an Event](#broadcasting-without-an-event)
- [Live Inertia Props](#live-inertia-props)
- [Testing](#testing)

<a name="introduction"></a>
## Introduction

In many modern web applications, WebSockets implement realtime, live
updating user interfaces. When some data changes on the server, a message
goes over a WebSocket connection to be handled by the client. Laravel for
V broadcasts your [events](events.md) over a WebSocket connection, and
includes Reverb, the WebSocket server, built in.

<a name="server-side-installation"></a>
## Server Side Installation

<a name="reverb"></a>
### Reverb

Reverb is part of your application's binary. Start it with:

```sh
v run . reverb:start
v run . reverb:start --host=0.0.0.0 --port=8080 --debug
```

Browsers connect with Laravel Echo or pusher-js to public, private,
presence and cache channels, with whispers, pings, rate limits, origin
checks and connection limits. Applications publish through its signed
HTTP API, and `/up` answers health checks. `REVERB_SERVER_TLS_CERT` and
`REVERB_SERVER_TLS_KEY` serve `wss://`.

<a name="configuration"></a>
### Configuration

| Variable | What it sets |
| --- | --- |
| `BROADCAST_CONNECTION` | `reverb`, `log` or `discard` (the default) |
| `REVERB_APP_ID`, `REVERB_APP_KEY`, `REVERB_APP_SECRET` | The application's credentials |
| `REVERB_HOST`, `REVERB_PORT`, `REVERB_SCHEME` | Where the application publishes (`localhost`, `8080`, `http`) |
| `REVERB_SERVER_HOST`, `REVERB_SERVER_PORT`, `REVERB_SERVER_PATH` | Where `reverb:start` listens (`0.0.0.0`, `8080`) |
| `REVERB_APP_ALLOWED_ORIGINS` | The origins browsers may connect from |
| `REVERB_APP_MAX_CONNECTIONS`, `REVERB_APP_RATE_LIMITING_ENABLED` | Limits |
| `BROADCAST_QUEUE_CONNECTION`, `BROADCAST_QUEUE` | Where broadcasts are queued |

The `reverb` connection speaks the Pusher HTTP API, so any server that
does, such as Pusher itself, works too.

<a name="client-side-installation"></a>
## Client Side Installation

Install Laravel Echo and pusher-js, and point Echo at Reverb:

```js
import Echo from 'laravel-echo';
import Pusher from 'pusher-js';

window.Pusher = Pusher;
window.Echo = new Echo({
    broadcaster: 'reverb',
    key: import.meta.env.VITE_REVERB_APP_KEY,
    wsHost: import.meta.env.VITE_REVERB_HOST,
    wsPort: import.meta.env.VITE_REVERB_PORT ?? 80,
    wssPort: import.meta.env.VITE_REVERB_PORT ?? 443,
    forceTLS: (import.meta.env.VITE_REVERB_SCHEME ?? 'https') === 'https',
    enabledTransports: ['ws', 'wss'],
});
```

<a name="concept-overview"></a>
## Concept Overview

Events are broadcast over channels. Public channels are open to anyone;
private and presence channels need the visitor to be authorized, which
Echo does by asking your application at `POST /broadcasting/auth`.

<a name="defining-broadcast-events"></a>
## Defining Broadcast Events

An event broadcasts when its type has a `broadcast_on` method.
Dispatching it publishes its JSON to its channels, before its listeners
run (inside a transaction, at the commit):

```v
pub struct OrderShipmentStatusUpdated {
pub:
	order_id i64
	status   string
}

pub fn (e OrderShipmentStatusUpdated) broadcast_on() []broadcast.Channel {
	return [broadcast.private('orders.${e.order_id}')]
}

event.dispatch(r, OrderShipmentStatusUpdated{
	order_id: 42
	status:   'shipped'
})!
```

Broadcasts go through the queue as `laravel.broadcast.deliver` jobs,
tried three times; a failed broadcast doesn't stop the event's
listeners.

<a name="broadcast-name"></a>
### Broadcast Name

The event's name is its type's name. `broadcast_as` names it yourself:

```v
pub fn (e OrderShipmentStatusUpdated) broadcast_as() string {
	return 'server.created'
}
```

<a name="broadcast-data"></a>
### Broadcast Data

The payload is the event's JSON. `broadcast_with` shapes it:

```v
pub fn (e OrderShipmentStatusUpdated) broadcast_with() jinja.Value {
	return jsontext.value({
		'id': e.order_id
	})
}
```

<a name="broadcast-conditions"></a>
### Broadcast Conditions

`broadcast_when` skips a broadcast, `broadcast_now` publishes at once
instead of queueing, and `broadcast_via` and `broadcast_queue` route it.

<a name="only-to-others"></a>
### Only to Others

`broadcast.to_others` leaves out the browser tab that sent the request,
named by its `X-Socket-ID` header, which Echo's requests send:

```v
event.dispatch(broadcast.to_others(r), OrderShipmentStatusUpdated{
	order_id: 42
	status:   'shipped'
})!
```

<a name="authorizing-channels"></a>
## Authorizing Channels

The `channels` route option registers the callbacks that decide who may
subscribe to private and presence channels. Names in braces are
parameters, read with `path_value`:

```v
laravel.Routes{
	web:      routes.web_routes
	channels: fn (mut channel routing.Channels) {
		channel.private[models.User]('orders.{order}', fn (mut r web.Request, user &models.User) !bool {
			order := model.find[models.Order](r, r.path_value('order'))!
			return order.user_id == user.id
		})
	}
}
```

<a name="presence-channels"></a>
### Presence Channels

A presence channel's callback returns what the other subscribers see of
the user, or a `Member` without an id to refuse:

```v
channel.presence[models.User]('teams.{team}', fn (mut r web.Request, user &models.User) !broadcast.Member {
	return broadcast.Member{
		id:   user.id.str()
		info: jsontext.value({
			'name': user.name
		})
	}
})
```

<a name="broadcasting-without-an-event"></a>
## Broadcasting Without an Event

```v
broadcast.send(r, broadcast.private('exports.42'), 'export.progress', {
	'percent': 75
})!
```

<a name="live-inertia-props"></a>
## Live Inertia Props

`inertia.live(value, events...)` tells Inertia's client which broadcasts
reload a prop; `live_on` names the channel and `throttle` limits how
often. See [Inertia](inertia.md).

<a name="testing"></a>
## Testing

```v
fn test_status_updates_are_broadcast() {
	client := tests.new(laraveltest.Setup{})
	broadcasts := broadcasttest.new(client.context())

	client.post('/orders/42/ship', {})

	broadcasts.assert_broadcasted[OrderShipmentStatusUpdated]()
	broadcasts.assert_broadcasted_matching[OrderShipmentStatusUpdated](fn (e OrderShipmentStatusUpdated, b broadcasttest.Broadcast) bool {
		return e.status == 'shipped'
	})
}
```
