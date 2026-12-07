// Module view renders the application's views: Jinja templates in
// resources/views, with Laravel's helpers, rendered by laravel.jinja (a
// port of MiniJinja, which the Rust port renders its views with).
//
// Handlers return views with web.view; render renders one to a string,
// exists checks for one, and share gives a value to every view a request
// renders:
//
//	return web.view('users.index', UsersPage{users: users})
module view

import context
import json2
import sync
import laravel.config
import laravel.foundation
import laravel.jinja
import laravel.log
import laravel.vite
import laravel.web

// Config configures an application's views: the data every view shares,
// the namespaces of packages' views, and the template environment, where
// filters and functions of your own go. Options.views receives it.
pub struct Config {
pub mut:
	// app holds the application's own views: resources/views on disk, or
	// the files embedded from there.
	app Source = ''
mut:
	shared     jinja.ValueMap = jinja.new_value_map()
	namespaces map[string]Source
	configure  []fn (mut env jinja.Environment)
}

// share gives every view a value under a name. A view's own data takes
// its place where the names match.
pub fn (mut c Config) share[T](name string, value T) {
	c.shared.insert(jinja.from_str(name), jinja.to_value(value))
}

// namespace finds the views named `namespace::name` in a directory or in
// embedded files, such as a package's. An application overrides one with
// its own file in resources/views/vendor/<namespace>.
pub fn (mut c Config) namespace(namespace string, source Source) {
	c.namespaces[namespace] = source
}

// namespaces returns the namespaces of views, by name, as vendor:publish
// copies them.
pub fn (c &Config) namespaces() map[string]Source {
	return c.namespaces.clone()
}

// jinja configures the template environment, such as to add filters and
// functions of your own. Each call adds to the ones before; the
// application's runs after its packages'.
//
//	v.jinja(fn (mut env jinja.Environment) {
//		env.add_filter('money', money)
//	})
pub fn (mut c Config) jinja(configure fn (mut env jinja.Environment)) {
	c.configure << configure
}

// Views are an application's views, as Config made them. They render the
// views for web.view and view.render.
@[heap]
pub struct Views {
pub:
	finder &Finder
	debug  bool
mut:
	shared    jinja.Value
	configure []fn (mut env jinja.Environment)
	app_name  string
	app_url   string
	mail_logo string
	// env is the template environment outside debug mode, built once and
	// kept with the templates it compiled. In debug mode each render
	// builds its own, so an edited template shows on the next request.
	env  &jinja.Environment = unsafe { nil }
	once &sync.Once         = sync.new_once()
	// text_env renders emails' text views, which escape nothing.
	text_env  &jinja.Environment = unsafe { nil }
	text_once &sync.Once         = sync.new_once()
}

// new builds an application's views from its configuration.
pub fn new(c Config, cfg &config.Config) &Views {
	return &Views{
		finder:    &Finder{
			app:        c.app
			namespaces: c.namespaces.clone()
			debug:      cfg.app.debug
		}
		debug:     cfg.app.debug
		shared:    jinja.from_map(c.shared)
		configure: c.configure.clone()
		app_name:  cfg.app.name
		app_url:   cfg.app.url
		mail_logo: cfg.mail.logo_url
	}
}

// has reports whether a view exists, among the application's views or a
// package's.
pub fn (v &Views) has(name string) bool {
	v.finder.find(name) or { return false }
	return true
}

// environment returns the template environment to render with: the one
// that escapes HTML, or for text, the one that escapes nothing.
fn (v &Views) environment(text bool) &jinja.Environment {
	if v.debug {
		return v.build_environment(text)
	}
	mut views := unsafe { v }
	if text {
		views.text_once.do_with_param(fn (mut views Views) {
			views.text_env = views.build_environment(true)
		}, views)
		return v.text_env
	}
	views.once.do_with_param(fn (mut views Views) {
		views.env = views.build_environment(false)
	}, views)
	return v.env
}

// render renders a view with the request in the context, when there is
// one, for the helpers that read it.
pub fn (v &Views) render(parent context.Context, call foundation.ViewCall) !string {
	// An email's views never read the request it's sent from.
	ctx := if call.format == .html {
		parent
	} else {
		context.with_value(parent, mail_key, context.Any(mail_key))
	}
	file := v.finder.find(call.name)!
	mut env := v.environment(call.format == .text)
	data := call.data
	if data.kind() !in [.map, .none_, .undefined] {
		return error('a view\'s data must be a struct or a map, not `${data.display()}`')
	}
	request := request_of(ctx)
	layers := v.layers(ctx, request, call)
	template := env.get_template(call.name) or { return v.template_error(err, call, file) }
	mut html := ''
	if call.fragments.len == 0 {
		html = template.render(layers) or { return v.template_error(err, call, file) }
	} else {
		_, st := template.render_captured(layers) or { return v.template_error(err, call, file) }
		mut state := unsafe { st }
		for block in call.fragments {
			html += state.render_block(block) or { return v.template_error(err, call, file) }
		}
	}
	log.from(ctx).in_package('laravel/view').debug(ctx, 'View rendered', log.attr('view', call.name))
	return html
}

// layers are the variables a view sees: the session and the data shared
// with every view, the data its request shared, its own data, its errors
// and its markup. A later layer's variable takes the place of an earlier
// one's.
fn (v &Views) layers(ctx context.Context, request ?&web.Request, call foundation.ViewCall) jinja.Value {
	mut internal := jinja.new_value_map()
	internal.insert(jinja.from_str(context_key), jinja.from_object(&ContextObject{
		ctx: ctx
	}))
	if call.format != .html {
		internal.insert(jinja.from_str(mail_key), jinja.from_bool(true))
	}
	if call.format == .mail_text {
		internal.insert(jinja.from_str('mail_text'), jinja.from_bool(true))
	}
	if r := request {
		if r.has_session() {
			internal.insert(jinja.from_str(session_key), jinja.from_object(&TemplateSession{
				request: r
			}))
		}
	}
	shared_now := shared_of(ctx)
	data := if call.data.kind() == .map { call.data } else { jinja.from_map(jinja.new_value_map()) }
	mut markup := jinja.new_value_map()
	for name, text in call.markup {
		markup.insert(jinja.from_str(name), jinja.from_safe_string(text))
	}
	errors := error_context(request, call, [v.shared, shared_now, data])
	return jinja.merge_maps([jinja.from_map(internal), v.shared, shared_now, data, errors,
		jinja.from_map(markup)])
}

// request_of finds the request a context is, if it is one.
fn request_of(ctx context.Context) ?&web.Request {
	if ctx is web.Request {
		return ctx
	}
	return none
}

// TemplateViewError is a view that failed to render, at its file and line.
pub struct TemplateViewError {
	Error
pub:
	message string
	path    string
	line    int
	cause   ?IError
}

pub fn (e TemplateViewError) msg() string {
	line := if e.line > 0 { ':${e.line}' } else { '' }
	return '${e.message} (${e.path}${line})'
}

// template_error locates a template's error at the file and line where it
// happened.
fn (v &Views) template_error(err IError, call foundation.ViewCall, file ViewFile) IError {
	te := jinja.as_template_error(err)
	hidden := v.hidden_helpers(te, call)
	message := match hidden.len {
		0 {
			if detail := te.detail {
				'${te.kind.description()}: ${detail}'
			} else {
				te.kind.description()
			}
		}
		1 {
			'`${hidden[0]}` is view data here, which hides the `${hidden[0]}()` helper: rename the data'
		}
		else {
			'${hidden.map('`${it}`').join(', ')} are view data here, which hide the helpers with those names: rename the data'
		}
	}
	mut path := file.path
	if name := te.name {
		if name != call.name {
			if other := v.finder.find(name) {
				path = other.path
			}
		}
	}
	return TemplateViewError{
		message: message
		path:    path
		line:    te.lineno
		cause:   if te.source != none { ?IError(te) } else { none }
	}
}

// hidden_helpers names the helpers that view data of the same name hides,
// when calling one failed because the data isn't callable.
fn (v &Views) hidden_helpers(te jinja.TemplateError, call foundation.ViewCall) []string {
	detail := te.detail or { '' }
	if te.kind != .invalid_operation || !detail.ends_with('is not callable') {
		return []
	}
	mut env := v.environment(call.format == .text)
	mut hidden := []string{}
	for name in env.global_names() {
		helper := env.globals[name] or { continue }
		if helper.kind() != .plain {
			continue
		}
		key := jinja.from_str(name)
		mut in_data := name in call.markup
		for layer in [v.shared, call.data] {
			if layer.kind() == .map {
				if item := layer.get_item(key) {
					if !item.is_undefined() {
						in_data = true
					}
				}
			}
		}
		if in_data {
			hidden << name
		}
	}
	hidden.sort()
	return hidden
}

// render renders a view with data and returns its HTML, such as to save a
// report. With the request as ctx, the helpers that read the request work;
// in a job or a command, those fail the render.
pub fn render[T](ctx context.Context, name string, data T) !string {
	views := views_of(ctx)!
	return views.render(ctx, foundation.ViewCall{
		name: name
		data: jinja.to_value(data)
	})
}

// exists reports whether a view exists, among the application's views or
// a package's.
pub fn exists(ctx context.Context, name string) bool {
	views := views_of(ctx) or { return false }
	return views.has(name)
}

fn views_of(ctx context.Context) !foundation.Views {
	app := foundation.app_from(ctx) or {
		return error('view: the context does not carry an application; pass the request or a context from the application')
	}
	return app.views or { error('view: the application has no views') }
}

const shared_key = 'laravel.view.shared'

// SharedData is the data a request shares with its views.
@[heap]
struct SharedData {
	values jinja.ValueMap
}

// share gives every view the request renders a value under a name, such as
// the team the visitor works in, from a middleware. A view's own data
// takes its place where the names match.
pub fn share[T](mut r web.Request, name string, value T) {
	mut values := jinja.new_value_map()
	if existing := r.ctx.value(shared_key) {
		if existing is &SharedData {
			values = existing.values.clone()
		}
	}
	values.insert(jinja.from_str(name), jinja.to_value(value))
	r.with_value(shared_key, context.Any(&SharedData{
		values: values
	}))
}

fn shared_of(ctx context.Context) jinja.Value {
	if existing := ctx.value(shared_key) {
		if existing is &SharedData {
			return jinja.from_map(existing.values)
		}
	}
	return jinja.from_map(jinja.new_value_map())
}

// from_any converts a JSON value, as the session holds it, into a template
// value.
pub fn from_any(v json2.Any) jinja.Value {
	return match v {
		string {
			jinja.from_str(v)
		}
		bool {
			jinja.from_bool(v)
		}
		i64, i32, i16, i8, int {
			jinja.from_i64(i64(v))
		}
		u64, u32, u16, u8 {
			jinja.from_u64(u64(v))
		}
		f64, f32 {
			jinja.from_f64(f64(v))
		}
		[]json2.Any {
			jinja.from_seq(v.map(from_any(it)))
		}
		map[string]json2.Any {
			mut m := jinja.new_value_map()
			for key, item in v {
				m.insert(jinja.from_str(key), from_any(item))
			}
			jinja.from_map(m)
		}
		else {
			jinja.none_value
		}
	}
}

// use_csp_nonce sets the request's Content Security Policy nonce: every tag
// vite() and vite_react_refresh() make for it carries nonce="...", and
// templates read it with csp_nonce() for inline scripts. An empty nonce
// clears it.
pub fn use_csp_nonce(mut r web.Request, nonce string) {
	r.ctx = vite.with_csp_nonce(r.ctx, nonce)
}

// csp_nonce is the nonce use_csp_nonce set for the request, or ''.
pub fn csp_nonce(ctx context.Context) string {
	return vite.csp_nonce(ctx)
}
