// Spike 1: the app rides in a context.Context, and a generic helper reads
// typed values (the app's Services struct) back out of it.
module main

import context

struct App {
	name string
mut:
	services ?voidptr
}

struct AppKey {}

const app_key = 'laravel.app'

fn with_app(parent context.Context, app &App) context.Context {
	return context.with_value(parent, app_key, voidptr(app))
}

fn app_from(ctx context.Context) ?&App {
	v := ctx.value(app_key)?
	if v is voidptr {
		return unsafe { &App(v) }
	}
	return none
}

// services_of[T] mirrors Go's laravel.ServicesOf[T](ctx).
fn services_of[T](ctx context.Context) ?&T {
	app := app_from(ctx)?
	p := app.services?
	return unsafe { &T(p) }
}

// --- the "user application" side ---

struct Billing {
	key string
}

struct Services {
mut:
	billing Billing
	counter int
}

type ServicesBuilder = fn (env map[string]string) voidptr

fn build_services[T](f fn (map[string]string) T) ServicesBuilder {
	return fn [f] [T](env map[string]string) voidptr {
		s := &T{
			...f(env)
		}
		return voidptr(s)
	}
}

fn new_services(env map[string]string) Services {
	return Services{
		billing: Billing{
			key: env['STRIPE_KEY'] or { '' }
		}
	}
}

struct Options {
	services ServicesBuilder = unsafe { nil }
}

fn boot(opts Options, env map[string]string) &App {
	mut app := &App{
		name: 'demo'
	}
	if opts.services != unsafe { nil } {
		app.services = opts.services(env)
	}
	return app
}

fn test_app_and_services_roundtrip_through_context() {
	opts := Options{
		services: build_services(new_services)
	}
	app := boot(opts, {
		'STRIPE_KEY': 'sk_test'
	})
	mut bg := context.background()
	ctx := with_app(bg, app)

	got := app_from(ctx) or { panic('no app') }
	assert got.name == 'demo'

	mut s := services_of[Services](ctx) or { panic('no services') }
	assert s.billing.key == 'sk_test'
	// mutations are visible to later readers: one shared instance
	s.counter++
	s2 := services_of[Services](ctx) or { panic('no services') }
	assert s2.counter == 1
}

fn test_two_apps_are_isolated() {
	a := boot(Options{ services: build_services(new_services) }, {
		'STRIPE_KEY': 'a'
	})
	b := boot(Options{ services: build_services(new_services) }, {
		'STRIPE_KEY': 'b'
	})
	mut bg := context.background()
	ca := with_app(bg, a)
	cb := with_app(bg, b)
	assert services_of[Services](ca)?.billing.key == 'a'
	assert services_of[Services](cb)?.billing.key == 'b'
}

fn test_missing_app_is_none() {
	mut bg := context.background()
	if _ := app_from(bg) {
		assert false
	}
}
