// Module foundation holds the application value that every request, job and
// command carries in its context. Nothing here is global: each test builds
// its own App, so tests run in parallel without sharing state.
module foundation

import context
import laravel.config

pub const version = '0.1.0'

@[heap]
pub struct App {
pub mut:
	config   config.Config
	env      &config.Env = unsafe { nil }
	services context.Any = NoServices{}
	root     string
}

pub struct NoServices {}

const app_key = 'laravel.app'

// with_app returns a context that carries app.
pub fn with_app(parent context.Context, app &App) context.Context {
	return context.with_value(parent, app_key, context.Any(app))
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
