// Module foundation holds the application value that every request, job and
// command carries in its context. Nothing here is global: each test builds
// its own App, so tests run in parallel without sharing state.
module foundation

import context
import sync
import laravel.config
import laravel.container
import laravel.crypt
import laravel.event
import laravel.vite

pub const version = '0.1.0'

// RouteLookup returns the URI pattern of a named route, such as
// `/users/{user}` for `users.show`.
pub type RouteLookup = fn (name string) ?string

@[heap]
pub struct App {
pub mut:
	config   config.Config
	env      &config.Env = unsafe { nil }
	services context.Any = NoServices{}
	root     string
	routes   RouteLookup = unsafe { nil }
	// container holds the application's services: the framework's own,
	// such as the database, and the ones providers and the application
	// register.
	container &container.Container = unsafe { nil }
	// cipher is the application's encrypter, made from APP_KEY when it is
	// first used.
	cipher       &crypt.Encrypter = unsafe { nil }
	cipher_error string
	cipher_once  &sync.Once = sync.new_once()
	// events delivers the events the application dispatches to its
	// listeners.
	events &event.Dispatcher = unsafe { nil }
	// users holds the application's auth.Users by user type name, each
	// behind an auth.UsersBox pointer, as Options.users registers them.
	users map[string]voidptr
	// assets finds the Vite build's tags and URLs, for the public
	// directory: vite.from(ctx).
	assets &vite.Vite = unsafe { nil }
}

// encrypter returns the application's encrypter, made from APP_KEY,
// APP_CIPHER and APP_PREVIOUS_KEYS, or the error that the key gives.
pub fn (app &App) encrypter() !&crypt.Encrypter {
	mut a := unsafe { app }
	a.cipher_once.do_with_param(fn (mut a App) {
		a.cipher = crypt.new(a.config.app.key, a.config.app.cipher, ...a.config.app.previous_keys) or {
			a.cipher_error = err.msg()
			unsafe { nil }
		}
	}, a)
	if a.cipher_error != '' {
		return error(a.cipher_error)
	}
	return a.cipher
}

pub struct NoServices {}

const app_key = 'laravel.app'

// with_app returns a context that carries app, its configuration and its
// service container.
pub fn with_app(parent context.Context, app &App) context.Context {
	mut ctx := context.with_value(config.with_config(parent, &app.config), app_key, context.Any(app))
	ctx = crypt.with_source(ctx, crypt.Source(app))
	if app.events != unsafe { nil } {
		ctx = event.with_dispatcher(ctx, app.events)
	}
	if app.container != unsafe { nil } {
		ctx = container.with(ctx, app.container)
	}
	if app.assets != unsafe { nil } {
		ctx = vite.with(ctx, app.assets)
	}
	return ctx
}

// app_from reads the application from a context.
pub fn app_from(ctx context.Context) ?&App {
	v := ctx.value(app_key)?
	if v is &App {
		return v
	}
	return none
}

// services_of returns the application's services as &T, or none when the
// context has no application or its services are another type.
pub fn services_of[T](ctx context.Context) ?&T {
	app := app_from(ctx)?
	s := app.services
	if s is &T {
		return s
	}
	return none
}
