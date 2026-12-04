module web

pub type Handler = fn (mut r Request) Response

pub type Next = fn (mut r Request) Response

// Middleware sees each request on its way in and its response on its way out.
pub interface Middleware {
	handle(mut r Request, next Next) Response
}

// MiddlewareFunc adapts a plain function into a Middleware.
pub struct MiddlewareFunc {
pub:
	f fn (mut r Request, next Next) Response @[required]
}

pub fn (m MiddlewareFunc) handle(mut r Request, next Next) Response {
	return m.f(mut r, next)
}

pub fn middleware_func(f fn (mut r Request, next Next) Response) Middleware {
	return MiddlewareFunc{
		f: f
	}
}

// pipeline wraps handler in middleware; the first middleware runs outermost.
pub fn pipeline(middleware []Middleware, handler Handler) Handler {
	mut h := handler
	for i := middleware.len - 1; i >= 0; i-- {
		m := middleware[i]
		next := h
		h = fn [m, next] (mut r Request) Response {
			return m.handle(mut r, next)
		}
	}
	return h
}
