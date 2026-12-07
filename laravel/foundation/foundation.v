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
import laravel.jinja
import laravel.vite

pub const version = '0.1.0'

// RouteLookup returns a named route's patterns, such as `/users/{user}`
// for `users.show`.
pub type RouteLookup = fn (name string) ?NamedRoute

// NamedRoute is a named route's path pattern and its host pattern, such as
// {account}.example.com, or '' when it answers every host.
pub struct NamedRoute {
pub:
	uri    string
	domain string
}

// params lists the route's parameters in order: the domain's, then the
// path's.
pub fn (route NamedRoute) params() []string {
	mut parts := []string{}
	if route.domain != '' {
		parts << route.domain.split('.')
	}
	parts << route.uri.split('/')
	mut names := []string{}
	for part in parts {
		if part.starts_with('{') && part.ends_with('}') {
			names << part[1..part.len - 1].trim_right('?').trim_string_right('...').all_before(':')
		}
	}
	return names
}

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
	// views renders the application's views: web.view and view.render use
	// them. An application without them renders no views.
	views ?Views
}

// Views renders an application's views by name, such as posts.show for
// resources/views/posts/show.html.
pub interface Views {
	// has reports whether a view exists.
	has(name string) bool
	// render renders a view with the context's request, when it has one.
	render(ctx context.Context, view ViewCall) !string
}

// ViewCall is a view to render: its name, its data and how to render it.
pub struct ViewCall {
pub:
	name string
	// data is the view's own data, a map of names to values.
	data jinja.Value = jinja.none_value
	// fragments render only these blocks of the view, one after another.
	fragments []string
	// markup is displayed without escaping, by name, over the data.
	markup map[string]string
	// errors are validation errors given to the view itself, which the
	// view reads in place of the session's, in a bag (default when empty).
	errors     ?[]ViewFieldErrors
	errors_bag string
	// format says what the view renders: a page's HTML by default, or an
	// email's.
	format ViewFormat
}

// ViewFormat is what a view renders. An email's views render without the
// request, so they read the application, never a visitor's session.
pub enum ViewFormat {
	// html is a page's HTML.
	html
	// mail is an email's HTML body.
	mail
	// mail_text is the markup an email's text body is made from: the
	// email's view again, with the global mail_text true, so the mail
	// components give simpler markup.
	mail_text
	// text is an email's own text view, which escapes nothing.
	text
}

// ViewFieldErrors are a field's messages, for ViewCall.errors.
pub struct ViewFieldErrors {
pub:
	field    string
	messages []string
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

const url_root_key = 'laravel.url_root'

// with_url_root returns a context whose URLs start at root, the scheme and
// host a request arrived at, in place of APP_URL.
pub fn with_url_root(parent context.Context, root string) context.Context {
	return context.with_value(parent, url_root_key, context.Any(root))
}

// url_root returns the root a context's URLs start at: the request's, or
// none outside a request, where they start at APP_URL.
pub fn url_root(ctx context.Context) ?string {
	v := ctx.value(url_root_key)?
	if v is string {
		return v
	}
	return none
}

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
