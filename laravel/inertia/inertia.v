// Module inertia is the server side of the Inertia v3 protocol. A handler
// returns a page component's name and its props with render, and
// Inertia's client renders the component in React, Vue or Svelte without
// an API of its own:
//
//	pub fn show(mut r web.Request) web.Response {
//		user := model.from_route[models.User](mut r, 'user') or { return web.fail(err) }
//		return inertia.render('Users/Show', {'user': inertia.value(user)})
//	}
//
// Add Middleware to the routes that render Inertia pages, for shared
// props, asset versioning, validation errors and the protocol's headers.
module inertia

import context
import laravel.foundation
import laravel.head
import laravel.session
import laravel.vite
import laravel.web

// Middleware turns on Inertia for the routes it wraps. Append it to the
// web middleware group:
//
//	m.web << inertia.Middleware{share: share, error_page: 'Error'}
//
// Every field is optional. After an Inertia PUT, PATCH, DELETE or QUERY
// visit, it turns a 302 redirect into a 303 See Other, so the client
// follows it with a GET.
pub struct Middleware {
pub:
	// root_view is the view a full visit renders, "app"
	// (resources/views/app.html) when empty. It receives the page as page,
	// its body as inertia and its head tags as inertia_head.
	root_view string
	// share returns the props of every Inertia page, such as the signed-in
	// user. It runs before the handler, and its error fails the request. A
	// page's own prop replaces a shared prop with the same name, and a
	// dotted key such as auth.can merges into a shared auth, even a Func.
	share fn (mut r web.Request) !Props = unsafe { nil }
	// version returns the assets' version. An Inertia GET visit with
	// another version gets a 409 Conflict with X-Inertia-Location, without
	// running the handler, and the session keeps its flash data for the
	// full visit that follows. Vite's manifest hash when nil.
	version fn (r &web.Request) string = unsafe { nil }
	// error_page is the component that renders error responses, such as
	// "Error". It receives an error prop with status and message, besides
	// the shared props. A request that expects JSON, and a server error in
	// debug mode, keep their usual response, and so does an error whose
	// page fails to render, which is reported. When empty, errors render
	// as on other routes.
	error_page string
	// encrypt_history encrypts every page's state in the browser's history.
	encrypt_history bool
	// root_id is the id of the element the app mounts in, as the id option
	// of the client's createInertiaApp: "app" when empty.
	root_id string
	// all_errors sends every validation message of a field, as a list,
	// instead of its first.
	all_errors bool
	// preserve_big_integers writes each integer of the props and flash data
	// beyond JavaScript's safe range (2^53-1) as {"$bigint": "digits"},
	// which the client reads as a BigInt instead of rounding it.
	preserve_big_integers bool
}

const state_key = 'laravel.inertia'

// State is what the middleware shares with the pages of one request.
@[heap]
struct State {
mut:
	view      string
	root_id   string
	shared    Props
	version   string
	encrypt   bool
	big_ints  bool
	no_ssr    bool
	view_data map[string]Value
}

// from returns the state of the request's pages, and fails, naming the
// caller, on a route without the middleware.
fn from(r &web.Request, caller string) !&State {
	if found := r.value(state_key) {
		if found is &State {
			return found
		}
	}
	return error('inertia.${caller}: ${r.method} ${r.path} has no Inertia: add inertia.Middleware to its route\'s middleware')
}

// must_from returns the state of the request's pages, for a function that
// changes them, and panics on a route without the middleware.
fn must_from(r &web.Request, caller string) &State {
	return from(r, caller) or { panic(err) }
}

// handle gives the request its Inertia state and shared props, runs next,
// and fits the response to the Inertia protocol.
pub fn (m Middleware) handle(mut r web.Request, next web.Next) web.Response {
	visit := r.header_value(header_inertia) != ''
	version := m.version_of(r)
	if visit && r.method == 'GET' && r.header_value(header_version) != version {
		return version_changed(mut r, version)
	}

	shared := m.shared(mut r) or { return web.fail(err) }
	r.with_value(state_key, context.Any(&State{
		view:     m.root_view
		root_id:  if m.root_id != '' { m.root_id } else { 'app' }
		shared:   shared
		version:  version
		encrypt:  m.encrypt_history
		big_ints: m.preserve_big_integers
	}))
	mut res := m.error_page_of(mut r, next(mut r))
	vary(mut res)
	if is_redirect(res.status) && r.has_session() {
		mut s := r.session()
		if s.has(flash_key) {
			// Flash data the visitor hasn't seen yet survives another
			// redirect.
			s.keep(flash_key)
		}
	}
	if !visit {
		return res
	}
	return visit_redirect(r, res)
}

// shared returns the props of every page: the validation errors, the
// application's shared props, and the head.
fn (m Middleware) shared(mut r web.Request) !Props {
	mut shared := props({
		'errors': Value(always(validation_errors(m.all_errors)))
	})
	if !isnil(m.share) {
		own := m.share(mut r)!
		guard_head('shared', own)!
		for key, v in own {
			shared[key] = v
		}
	}
	// The head resolves when the page renders, after the handler merged its
	// own. A partial reload leaves it out, and the client keeps the last.
	shared[head_prop] = Value(Func(fn (ctx context.Context) !Value {
		return Value(head.tags(ctx)!)
	}))
	return shared
}

// visit_redirect fits a redirect to Inertia's client: one after a PUT,
// PATCH, DELETE or QUERY visit follows with a GET, and one to a URL with a
// fragment goes back to the client, which visits it and keeps the
// fragment.
fn visit_redirect(r &web.Request, res web.Response) web.Response {
	mut out := res
	if out.status == 302 && r.method in ['PUT', 'PATCH', 'DELETE', 'QUERY'] {
		out.status = 303
	}
	location := out.header.get_custom('Location') or { '' }
	if !is_redirect(out.status) || !location.contains('#') || r.is_prefetch() {
		return out
	}
	mut redirect := web.no_content().with_status(409).with_header(header_redirect, location)
	redirect.cookies = out.cookies.clone()
	return redirect
}

fn (m Middleware) version_of(r &web.Request) string {
	if !isnil(m.version) {
		return m.version(r)
	}
	mut assets := vite.from(r)
	return assets.manifest_hash() or { '' }
}

// version_changed sends the client to load the page in full, which picks
// up the new assets, without running the handler. The session keeps its
// flash data for that visit.
fn version_changed(mut r web.Request, version string) web.Response {
	if r.has_session() {
		mut s := r.session()
		s.reflash()
	}
	return web.no_content().with_status(409).with_header(header_location, r.full_url()).with_header(header_version,
		version)
}

// error_page_of renders an error response as the error page component.
fn (m Middleware) error_page_of(mut r web.Request, res web.Response) web.Response {
	cause := res.cause() or { return res }
	if m.error_page == '' || res.status < 400 || r.expects_json() {
		return res
	}
	if res.status >= 500 && debug_of(r) {
		return res
	}
	mut page := web.html('').with_status(res.status)
	// One nested prop leaves shared props named status or message, such
	// as a flashed status, as they are.
	error_props := props({
		'error': Value(props({
			'status':  Value(res.status)
			'message': web.page_message(res.status, web.public_message(r, cause))
		}))
	})
	head.error_page(r, res.status)
	render_into(mut r, mut page, m.error_page, error_props) or {
		web.report(r, err)
		return res
	}
	for key in res.header.keys() {
		if key.to_lower() in ['content-type', 'content-length'] {
			continue
		}
		page.header.delete_custom(key)
		for v in res.header.custom_values(key) {
			page.header.add_custom(key, v) or {}
		}
	}
	page.cookies << res.cookies
	return page
}

fn debug_of(r &web.Request) bool {
	app := foundation.app_from(r) or { return false }
	return app.config.app.debug
}

// head_prop is the prop that carries the page's head tags, which
// Inertia's client reads with its serverHead option.
const head_prop = 'head'

// is_head_prop reports whether key would replace or merge into the head
// prop.
fn is_head_prop(key string) bool {
	return key == head_prop || key.starts_with(head_prop + '.')
}

// guard_head fails for props that would replace the head prop, since
// Inertia's client adds that prop's strings to the document as markup.
fn guard_head(kind string, props Props) ! {
	mut keys := props.keys()
	keys.sort()
	for key in keys {
		if is_head_prop(key) {
			return error('inertia: the ${kind} prop "${key}" would replace the page\'s head, which Laravel sends as the prop "${head_prop}": rename it')
		}
	}
}

fn vary(mut res web.Response) {
	for v in res.header.custom_values('Vary') {
		for name in v.split(',') {
			if name.trim_space().to_lower() == header_inertia.to_lower() {
				return
			}
		}
	}
	res.header.add_custom('Vary', header_inertia) or {}
}

fn is_redirect(status int) bool {
	return status >= 300 && status < 400
}

// request_of returns the request a Func runs for.
fn request_of(ctx context.Context) ?&web.Request {
	if ctx is web.Request {
		return ctx
	}
	return none
}

// validation_errors returns the errors the previous request flashed, as
// Inertia's form helpers read them: each field's first message, or all
// its messages when all is set.
fn validation_errors(all bool) Func {
	return fn [all] (ctx context.Context) !Value {
		mut errors := Props{}
		r := request_of(ctx) or { return Value(errors) }
		if !r.has_session() {
			return Value(errors)
		}
		mut s := r.session()
		mut bags := map[string]Props{}
		for name, fields in s.error_bags() {
			mut bag := Props{}
			for field in fields {
				if field.messages.len == 0 {
					continue
				}
				bag[field.field] = if all { Value(field.messages) } else { Value(field.messages[0]) }
			}
			bags[name] = bag
		}
		requested := r.header_value(header_error_bag)
		if def := bags[session.default_bag] {
			if requested != '' {
				errors[requested] = Value(def)
			} else {
				for key, v in def {
					errors[key] = v
				}
			}
		} else {
			for name, bag in bags {
				errors[name] = Value(bag)
			}
		}
		return Value(errors)
	}
}
