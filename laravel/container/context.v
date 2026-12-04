module container

import context

const context_key = 'laravel.container'

// with returns a context that carries a container. Applications don't
// need it: their contexts carry the container already.
pub fn with(parent context.Context, c &Container) context.Context {
	return context.with_value(parent, context_key, context.Any(c))
}

// from returns the container a context carries.
pub fn from(ctx context.Context) ?&Container {
	v := ctx.value(context_key) or { return none }
	if v is &Container {
		return v
	}
	return none
}

fn expect(ctx context.Context, helper string) !&Container {
	return from(ctx) or {
		return error('${helper} needs a context from the application: pass the request, or the context your code was given')
	}
}

// resolve returns the service registered as T, from anywhere the
// application runs: a handler, a command, a job, a test. The container
// builds a singleton on its first resolution and a bound service on every
// resolution. It fails when no service is registered as T, when its
// factory fails or panics, or when the service depends on itself.
pub fn resolve[T](ctx context.Context) !&T {
	mut c := expect(ctx, 'container.resolve')!
	mut r := c.resolver(ctx)
	return r.resolve[T]()
}

// resolve_as returns the service registered under the interface I.
pub fn resolve_as[I](ctx context.Context) !I {
	mut c := expect(ctx, 'container.resolve_as')!
	mut r := c.resolver(ctx)
	return r.resolve_as[I]()
}

// inject returns the service registered as T to a handler or a
// middleware. If no service is registered as T, or building it fails, the
// request fails with a server error, and the framework reports why.
pub fn inject[T](ctx context.Context) &T {
	return resolve[T](ctx) or { panic('injecting `${typeof[T]().name}` failed: ${err.msg()}') }
}

// inject_as returns the service registered under the interface I to a
// handler or a middleware, and fails the request as inject does.
pub fn inject_as[I](ctx context.Context) I {
	return resolve_as[I](ctx) or { panic('injecting `${typeof[I]().name}` failed: ${err.msg()}') }
}
