module web

pub type Handler = fn (mut r Request) Response

// Next passes the request on. It always returns a finished response: a
// failure or a panic further in is already an error response by then.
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

// PanicError is a panic that was recovered while handling a request.
pub struct PanicError {
	Error
pub:
	message string
}

pub fn (e PanicError) msg() string {
	return 'panic: ${e.message}'
}

struct Outcome {
mut:
	res      Response
	panicked bool
}

// respond runs h and returns a finished response. A failure (from fail, or
// from deferred work such as redirect_route) or a panic becomes an error
// response, so one bad request never stops the server. Headers chained onto
// a failed response, such as a Retry-After, are kept.
pub fn respond(h Handler, mut r Request) Response {
	mut out := Outcome{}
	call(h, mut r, mut out)
	if out.panicked {
		return out.res
	}
	mut res := out.res
	if failure := res.finish(mut r) {
		mut rendered := render_error(r, failure)
		for key in res.header.keys() {
			for v in res.header.custom_values(key) {
				rendered.header.add_custom(key, v) or {}
			}
		}
		return rendered
	}
	return res
}

// call runs h. recover() only works directly in a defer block, and a
// function that recovers returns its zero value, so the outcome is written
// through the mut parameter.
fn call(h Handler, mut r Request, mut out Outcome) {
	defer {
		if msg := recover() {
			out.panicked = true
			out.res = render_error(r, PanicError{
				message: msg
			})
		}
	}
	out.res = h(mut r)
}

// through wraps h in middleware, the first one outermost. Each middleware's
// next returns a finished response.
pub fn through(h Handler, middleware []Middleware) Handler {
	mut handler := h
	for i := middleware.len - 1; i >= 0; i-- {
		m := middleware[i]
		inner := handler
		handler = fn [m, inner] (mut r Request) Response {
			return m.handle(mut r, fn [inner] (mut r Request) Response {
				return respond(inner, mut r)
			})
		}
	}
	return handler
}

// type_name_of names a middleware's concrete type, for listing a route's
// middleware. The name has no module, so two types may share one.
pub fn type_name_of(m Middleware) string {
	return m.type_name()
}

// type_idx_of identifies a middleware's concrete type, so that without can
// exclude every middleware of that type whatever its fields hold.
pub fn type_idx_of(m Middleware) int {
	return m.type_idx()
}

// remove_from deletes every middleware of a list whose type is one of the
// given middleware's; their fields don't matter, so
// middleware.TrimStrings{} removes any TrimStrings.
pub fn remove_from(mut list []Middleware, middleware ...Middleware) {
	types := middleware.map(type_idx_of(it))
	list = list.filter(type_idx_of(it) !in types)
}

// replace_in swaps every middleware of a list with m's type for m, in
// place, and reports whether it replaced any.
pub fn replace_in(mut list []Middleware, m Middleware) bool {
	kind := type_idx_of(m)
	mut replaced := false
	for i in 0 .. list.len {
		if type_idx_of(list[i]) == kind {
			list[i] = m
			replaced = true
		}
	}
	return replaced
}
