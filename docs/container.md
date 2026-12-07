# Service Container

- [Introduction](#introduction)
- [The Services Struct](#the-services-struct)
- [Binding](#binding)
    - [Singletons](#singletons)
    - [Instances](#instances)
    - [Bindings Built per Request](#bindings-built-per-request)
    - [Binding Interfaces to Implementations](#binding-interfaces-to-implementations)
    - [Building Structs From Their Fields](#building-structs-from-their-fields)
- [Resolving](#resolving)
    - [In Handlers](#in-handlers)
    - [Anywhere Else](#anywhere-else)
- [Checking Services at Startup](#checking-services-at-startup)
- [Swapping Services in Tests](#swapping-services-in-tests)

<a name="introduction"></a>
## Introduction

The service container manages the services your application shares: API
clients, a payment gateway, a geocoder. It builds each one the first
time something asks for it, gives it the services it depends on, and
lets a test swap any of them for a fake.

There are two ways to share services, and you may use both:

- the **`Services` struct**, a typed struct your application builds once
  at startup, which is the simplest;
- the **container**, which registers services by type in a service
  provider's or the application's `register` function, in the shape of
  Laravel's and the Rust port's container.

<a name="the-services-struct"></a>
## The Services Struct

The starter has a `services` module with a `Services` struct, built once
when the application starts:

```v
module services

import context
import laravel
import laravel.config
import laravel.foundation

pub struct Services {
pub mut:
	geocoder Geocoder
}

pub fn new(env &config.Env, _ &foundation.App) Services {
	return Services{
		geocoder: Geocoder{
			key: env.string('MAPBOX_KEY', '')
		}
	}
}

pub fn from(ctx context.Context) &Services {
	return laravel.services_of[Services](ctx) or { panic('services: the context has no application') }
}
```

`bootstrap/app.v` lists its builder in the options with
`services: laravel.build_services(services.new)`, and any handler, job or
command reads it:

```v
fn locate(mut r web.Request) web.Response {
	place := services.from(r).geocoder.locate(r.query_value('address'))
	return web.text(place)
}
```

<a name="binding"></a>
## Binding

Services are registered in a `register` function that receives a
`laravel.Registrar`: the application's own, in its options, or a service
provider's (see [Service Providers](providers.md)).

```v
pub fn options() laravel.Options {
	return laravel.Options{
		register: register
	}
}

fn register(mut app laravel.Registrar) {
	// ...
}
```

`register` runs while the application starts, when nothing is built
yet. A setting it reads with `app.env()` that is missing or invalid stops
the application, with the other startup problems.

<a name="singletons"></a>
### Singletons

`singleton` registers a factory that runs the first time something asks
for the service; the container shares what it built from then on. A
factory receives a `container.Resolver`, and a service that needs another
resolves it there:

```v
fn register(mut app laravel.Registrar) {
	mut env := app.env()
	key := env.require('STRIPE_KEY')

	app.singleton[billing.Stripe](fn [key] (mut app container.Resolver) !&billing.Stripe {
		return billing.new_stripe(key)
	})
	app.singleton[billing.Checkout](fn (mut app container.Resolver) !&billing.Checkout {
		return &billing.Checkout{
			stripe: app.resolve[billing.Stripe]()!
		}
	})
}
```

A factory that fails fails whatever asked for the service, with a
`container.BuildError` that names it, and runs again next time.

<a name="instances"></a>
### Instances

A service that needs nothing from the configuration or other services
may be registered as it is:

```v
app.instance(&Pricing{
	rate: 0.07
})
```

<a name="bindings-built-per-request"></a>
### Bindings Built per Request

`bind` registers a factory that runs every time something asks for the
service, inside the request (or job, or command) that asks. Its resolver's
`context()` is that request, so the service may depend on it:

```v
app.bind[Receipt](fn (mut app container.Resolver) !&Receipt {
	return &Receipt{
		issued_at: date.now(app.context()) // the application's clock, which tests can stop
	}
})
```

<a name="binding-interfaces-to-implementations"></a>
### Binding Interfaces to Implementations

Code can ask for a contract without naming who implements it.
`singleton_as`, `bind_as` and `instance_as` register under an interface:

```v
pub interface Geocoder {
	locate(address string) string
}

app.singleton_as[billing.Geocoder](fn (mut app container.Resolver) !billing.Geocoder {
	return billing.Mapbox{}
})
```

<a name="building-structs-from-their-fields"></a>
### Building Structs From Their Fields

`singleton_struct` and `bind_struct` build a struct from its fields:
each field marked `@[laravel.container.Inject]` is resolved from the
container, and every other field keeps its default.

```v
@[heap]
pub struct Checkout {
pub mut:
	stripe &Stripe = unsafe { nil } @[laravel.container.Inject]
	tries  int     = 3
}

app.singleton_struct[Checkout]()
```

<a name="resolving"></a>
## Resolving

<a name="in-handlers"></a>
### In Handlers

`container.inject` returns a service to a handler or a middleware. When
the service can't be built, the request fails with a server error, so the
handler needs no error handling:

```v
route.post('/checkout', fn (mut r web.Request) web.Response {
	mut checkout := container.inject[billing.Checkout](r)
	checkout.pay(2_000) or { return web.fail(err) }
	return web.redirect('/orders')
})

route.get('/locate/{address}', fn (mut r web.Request) web.Response {
	geocoder := container.inject_as[billing.Geocoder](r)
	return web.text(geocoder.locate(r.path_value('address')))
})
```

<a name="anywhere-else"></a>
### Anywhere Else

In a command, a job, a listener or a test, `container.resolve` and
`container.resolve_as` return the service or the error that kept it from
being built:

```v
fn (q QuoteCommand) run(ctx context.Context, mut c console.Console) ! {
	quotes := container.resolve[Quotes](ctx)!
	c.line(quotes.all()[0])
}
```

<a name="checking-services-at-startup"></a>
## Checking Services at Startup

The `booted` option runs once the application has started, after every
provider's `boot`. Resolve a service there to make one that can't be
built stop the application before it serves:

```v
laravel.Options{
	booted: fn (mut app container.Resolver) ! {
		app.resolve[billing.Stripe]()!
	}
}
```

<a name="swapping-services-in-tests"></a>
## Swapping Services in Tests

The test client's `swap` registers a fake in place of the application's
service and returns it, so the test can make assertions on it; `swap_as`
does the same for an interface:

```v
fn test_checkout_charges_the_card() {
	client := tests.new(laraveltest.Setup{})
	stripe := client.swap(billing.fake_stripe())
	client.swap_as[billing.Geocoder](FakeGeocoder{})

	client.request('POST', '/checkout').assert_redirect('/orders')
	assert stripe.charged == [2_000]
}
```

Services already built with the original keep it, so swap a service
before you send the requests that use it.
