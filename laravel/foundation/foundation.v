// Module foundation holds the application value that every request, job and
// command carries in its context. Nothing here is global: each test builds
// its own App, so tests run in parallel without sharing state.
module foundation

import context
import laravel.config
import laravel.container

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
}

pub struct NoServices {}

const app_key = 'laravel.app'

// with_app returns a context that carries app, its configuration and its
// service container.
pub fn with_app(parent context.Context, app &App) context.Context {
	mut ctx := context.with_value(config.with_config(parent, &app.config), app_key, context.Any(app))
	if app.container != unsafe { nil } {
		ctx = container.with(ctx, app.container)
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
