module view

import laravel.assets
import context
import strings
import laravel.config
import laravel.feature
import laravel.foundation
import laravel.head
import laravel.jinja
import laravel.log
import laravel.session
import laravel.urls
import laravel.vite
import laravel.web

// The context keys of what the helpers read, which no template variable
// can name.
const session_key = 'laravel::session'
const context_key = 'laravel::context'
const mail_key = 'laravel::mail'

// ContextObject carries the render's context to the helpers.
struct ContextObject {
	jinja.ObjectBase
	ctx context.Context
}

// TemplateSession is the session the view was rendered with.
struct TemplateSession {
	jinja.ObjectBase
	request &web.Request
}

// build_environment builds the template environment with Laravel's
// helpers: the functions vite, vite_react_refresh, csp_nonce, url, route,
// attributes, csrf_token, csrf_field, session, old and error, the filters
// js, escape (e), date, for_humans and compact_for_humans, and the globals
// app_name, app_url, mail_logo (MAIL_LOGO_URL, or none) and mail_text
// (true while an email's view renders the markup of its text body).
// Strings escape HTML's special characters without escaping slashes, none
// prints nothing, and printing or looping over data a view wasn't given is
// an error. With text, nothing escapes, for emails' text views.
fn (v &Views) build_environment(text bool) &jinja.Environment {
	mut env := jinja.new_environment()
	env.debug = v.debug
	finder := v.finder
	env.set_loader(fn [finder] (name string) !(string, bool) {
		file := finder.find_with(name, ['html']) or {
			return jinja.new_error(.template_not_found, err.msg())
		}
		text := file.contents() or {
			mut e := jinja.new_error(.invalid_operation, 'the view `${name}` can\'t be read from ${file.path}')
			e.source = err
			return e
		}
		return text, true
	})
	env.default_auto_escape = if text {
		fn (_ string) jinja.AutoEscape {
			return jinja.auto_escape_none
		}
	} else {
		fn (_ string) jinja.AutoEscape {
			return jinja.auto_escape_html
		}
	}
	env.formatter = format
	env.undefined_behavior = .semi_strict
	env.add_global('app_name', jinja.from_str(v.app_name))
	env.add_global('app_url', jinja.from_str(v.app_url))
	env.add_global('mail_logo', if v.mail_logo == '' {
		jinja.none_value
	} else {
		jinja.from_str(v.mail_logo)
	})
	env.add_global('mail_text', jinja.from_bool(false))

	env.add_filter('date', date_filter)
	env.add_filter('for_humans', fn (mut state jinja.State, args []jinja.Value) !jinja.Value {
		return for_humans_filter(mut state, args, false)
	})
	env.add_filter('compact_for_humans', fn (mut state jinja.State, args []jinja.Value) !jinja.Value {
		return for_humans_filter(mut state, args, true)
	})
	env.add_filter('escape', escape_filter)
	env.add_filter('e', escape_filter)
	env.add_filter('js', fn (mut state jinja.State, args []jinja.Value) !jinja.Value {
		return jinja.from_safe_string(js_value(one_arg(args)!)!)
	})

	env.add_function('vite', fn (mut state jinja.State, args []jinja.Value) !jinja.Value {
		ctx := context_of(state)!
		return jinja.from_safe_string(vite_tags(ctx, strings_of(args)!) or {
			return helper_error(err)
		})
	})
	env.add_function('vite_react_refresh', fn (mut state jinja.State, args []jinja.Value) !jinja.Value {
		ctx := context_of(state)!
		mut assets := vite.from(ctx)
		return jinja.from_safe_string(assets.react_refresh(ctx))
	})
	env.add_function('head', head_helper)
	env.add_function('csp_nonce', fn (mut state jinja.State, args []jinja.Value) !jinja.Value {
		return jinja.from_str(vite.csp_nonce(context_of(state)!))
	})
	env.add_function('url', fn (mut state jinja.State, args []jinja.Value) !jinja.Value {
		path := jinja.string_arg(state, one_arg(args)!)!
		return jinja.from_str(urls.to(context_of(state)!, path))
	})
	env.add_function('route', route_helper)
	env.add_function('vendor_asset', fn (mut state jinja.State, args []jinja.Value) !jinja.Value {
		if args.len != 2 {
			return error('vendor_asset takes a namespace and a file name: vendor_asset("inspire", "inspire.css")')
		}
		namespace := jinja.string_arg(state, args[0])!
		name := jinja.string_arg(state, args[1])!
		return jinja.from_str(assets.url(context_of(state)!, namespace, name))
	})
	env.add_function('attributes', attributes_helper)
	env.add_function('csrf_token', fn (mut state jinja.State, args []jinja.Value) !jinja.Value {
		mut s := needed_session(state, 'csrf_token')!
		return jinja.from_str(s.token())
	})
	env.add_function('csrf_field', fn (mut state jinja.State, args []jinja.Value) !jinja.Value {
		mut s := needed_session(state, 'csrf_field')!
		return jinja.from_safe_string(token_field(s.token()))
	})
	env.add_function('session', fn (mut state jinja.State, args []jinja.Value) !jinja.Value {
		name := jinja.string_arg(state, one_arg(args)!)!
		mut s := needed_session(state, 'session')!
		value := s.get(name) or { return jinja.none_value }
		return from_any(value)
	})
	env.add_function('error', error_helper)
	env.add_function('old', old_helper)
	env.add_function('feature', feature_helper)

	for configure in v.configure {
		configure(mut env)
	}
	return env
}

// context_of is the context the view renders in.
// head_helper renders the page's head tags: head(), or head(title) to give
// a page without a title of its own one, as Go's {{head .}}.
fn head_helper(mut state jinja.State, args []jinja.Value) !jinja.Value {
	if found := state.lookup('inertia_head') {
		if !found.is_undefined() {
			return jinja.new_error(.invalid_operation, "`head()` can't be used in an Inertia root view, because `{{ inertia_head }}` already renders the head")
		}
	}
	if args.len > 1 {
		return jinja.new_error(.too_many_arguments, '')
	}
	ctx := context_of(state)!
	if _ := ctx.value('laravel.head') {
	} else {
		return jinja.new_error(.invalid_operation, '`head()` needs a request that Laravel handles')
	}
	mut above := []head.Head{}
	if args.len == 1 && !args[0].is_none() && !args[0].is_undefined() {
		title := jinja.string_arg(state, args[0])!
		above << head.Head{
			title: title
		}
	}
	return jinja.from_safe_string(head.render(ctx, ...above) or { return helper_error(err) })
}

fn context_of(state &jinja.State) !context.Context {
	value := state.lookup(context_key) or {
		return jinja.new_error(.invalid_operation, 'the view has no context to render with')
	}
	o := value.as_object() or { return jinja.new_error(.invalid_operation, 'the view has no context to render with') }
	if o is ContextObject {
		return o.ctx
	}
	return jinja.new_error(.invalid_operation, 'the view has no context to render with')
}

// session_of is the session the view was rendered with: the request's,
// never another one.
fn session_of(state &jinja.State) ?&session.Session {
	value := state.lookup(session_key)?
	o := value.as_object()?
	if o is TemplateSession {
		return o.request.session()
	}
	return none
}

// in_mail reports whether the view renders an email.
fn in_mail(state &jinja.State) bool {
	value := state.lookup(mail_key) or { return false }
	return value.is_true()
}

fn needed_session(state &jinja.State, helper string) !&session.Session {
	return session_of(state) or {
		if in_mail(state) {
			return jinja.new_error(.invalid_operation, '`${helper}()` needs the request, which an email\'s views never see: leave it out of mail views')
		}
		return jinja.new_error(.invalid_operation, '`${helper}()` needs a session: use it in routes of the `web` group, which start one')
	}
}

// token_field is the hidden input that carries the CSRF token.
pub fn token_field(token string) string {
	return '<input type="hidden" name="_token" value="${escape(token)}" autocomplete="off">'
}

fn one_arg(args []jinja.Value) !jinja.Value {
	if args.len == 0 {
		return jinja.error_of(.missing_argument)
	}
	if args.len > 1 {
		return jinja.error_of(.too_many_arguments)
	}
	return args[0]
}

// strings_of reads a helper's arguments as one list of strings: each
// argument is a string or a list of strings.
fn strings_of(args []jinja.Value) ![]string {
	mut out := []string{}
	for arg in args {
		if s := arg.as_str() {
			out << s
			continue
		}
		mut it := arg.try_iter()!
		for {
			item := it.next() or { break }
			out << item.display()
		}
	}
	return out
}

fn helper_error(err IError) IError {
	return jinja.new_error(.invalid_operation, err.msg())
}

// vite_tags renders the tags that load Vite entry points. Without a build,
// it renders a comment and logs a warning, so pages still render, as in
// tests.
fn vite_tags(ctx context.Context, entries []string) !string {
	mut assets := vite.from(ctx)
	tags := assets.tags(ctx, ...entries) or {
		if vite.is_no_manifest(err) {
			log.from(ctx).in_package('laravel/view').warn(ctx, 'Vite has no build, so pages load no assets: run npm run build, or npm run dev',
				log.attr('error', err.msg()))
			return '<!-- Vite manifest not found -->'
		}
		return err
	}
	// While the development server runs in debug mode, the page reloads
	// once the application restarts with new code.
	_, hot := assets.hot_url()
	if hot {
		if app := foundation.app_from(ctx) {
			if app.config.app.debug {
				return tags + reload_script(vite.csp_nonce(ctx))
			}
		}
	}
	return tags
}

// format prints a value: none prints nothing, attributes print as their
// markup, booleans print as true or false, and strings escape HTML's
// special characters, not slashes.
fn format(mut out jinja.Output, state &jinja.State, value jinja.Value) ! {
	if value.is_none() {
		return
	}
	if o := value.as_object() {
		if o is TemplateAttributes {
			out.write_str(o.markup())
			return
		}
	}
	if value.kind() == .bool {
		out.write_str(if value.is_true() { 'true' } else { 'false' })
		return
	}
	if state.current_auto_escape().kind != .html || value.is_safe() {
		jinja.escape_formatter(mut out, state, value)!
		return
	}
	if text := value.as_str() {
		out.write_str(escape(text))
		return
	}
	jinja.escape_formatter(mut out, state, value)!
}

// escape_filter escapes a value as printing does.
fn escape_filter(mut state jinja.State, args []jinja.Value) !jinja.Value {
	value := one_arg(args)!
	if value.is_safe() {
		return value
	}
	if o := value.as_object() {
		if o is TemplateAttributes {
			return jinja.from_safe_string(o.markup())
		}
	}
	if value.is_undefined() {
		return jinja.error_of(.undefined_error)
	}
	text := if value.is_none() { '' } else { value.display() }
	return jinja.from_safe_string(escape(text))
}

// escape escapes text for HTML content and quoted attributes.
pub fn escape(text string) string {
	mut out := strings.new_builder(text.len + 8)
	for c in text.bytes() {
		match c {
			`&` { out.write_string('&amp;') }
			`<` { out.write_string('&lt;') }
			`>` { out.write_string('&gt;') }
			`"` { out.write_string('&quot;') }
			`'` { out.write_string('&#039;') }
			else { out.write_u8(c) }
		}
	}
	return out.str()
}

// js converts a value into a JavaScript expression that is safe in a
// <script> and in an attribute with either quote style, such as Alpine's
// x-data. In templates, the js filter does the same.
pub fn js[T](value T) !string {
	return js_value(jinja.to_value(value))
}

fn js_value(value jinja.Value) !string {
	json := jinja.to_json(value, -1)!
	mut out := strings.new_builder(json.len + 16)
	out.write_string('JSON.parse(`')
	for r in json.runes() {
		match r {
			`\\` { out.write_string('\\\\') }
			`"` { out.write_string('\\u0022') }
			`'` { out.write_string('\\u0027') }
			`\`` { out.write_string('\\u0060') }
			`$` { out.write_string('\\u0024') }
			`<` { out.write_string('\\u003C') }
			`>` { out.write_string('\\u003E') }
			`&` { out.write_string('\\u0026') }
			` ` { out.write_string('\\u2028') }
			` ` { out.write_string('\\u2029') }
			else { out.write_string(r.str()) }
		}
	}
	out.write_string('`)')
	return out.str()
}

// error_helper is `error("email")`: the field's first message, or none.
// Fields are named with dots. `error("email", form="login")` reads the
// login form's errors.
fn error_helper(mut state jinja.State, args []jinja.Value) !jinja.Value {
	positional, kwargs := jinja.split_kwargs(args)
	if positional.len == 0 {
		return jinja.error_of(.missing_argument)
	}
	if positional.len > 1 {
		return jinja.error_of(.too_many_arguments)
	}
	field := jinja.string_arg(state, positional[0])!
	mut kw := unsafe { kwargs }
	form := kw.get('form') or { jinja.none_value }
	kw.assert_all_used()!
	mut errors := ?jinja.Value(none)
	if form.is_none() {
		errors = state.lookup('errors')
	} else {
		if forms := state.lookup('form_errors') {
			errors = forms.get_item(form) or { jinja.undefined }
		}
	}
	bag := errors or { return jinja.none_value }
	messages := bag.get_item(jinja.from_str(field)) or { return jinja.none_value }
	if messages.kind() != .seq {
		return jinja.none_value
	}
	first := messages.get_item(jinja.from_i64(0)) or { return jinja.none_value }
	if first.is_undefined() {
		return jinja.none_value
	}
	return first
}

// old_helper is `old("email", user.email)`: what the visitor typed in the
// field before a failed submission, or the second argument, or none.
fn old_helper(mut state jinja.State, args []jinja.Value) !jinja.Value {
	if args.len == 0 {
		return jinja.error_of(.missing_argument)
	}
	if args.len > 2 {
		return jinja.error_of(.too_many_arguments)
	}
	name := jinja.string_arg(state, args[0])!
	fallback := if args.len > 1 { args[1] } else { jinja.none_value }
	mut s := session_of(state) or { return fallback }
	value := s.old_input(name) or { return fallback }
	return from_any(value)
}

// ErrorBag is a form's validation errors by field. A field without errors
// is an empty list, so templates loop over errors.email without a guard,
// while `{% if errors %}` and |items see only the fields that failed.
struct ErrorBag {
	jinja.ObjectBase
	fields jinja.ValueMap
}

fn (b &ErrorBag) repr() jinja.ObjectRepr {
	return .map
}

fn (b &ErrorBag) truth() ?bool {
	return b.fields.len() > 0
}

fn (b &ErrorBag) len_hint() ?int {
	return b.fields.len()
}

fn (b &ErrorBag) enumerate() jinja.Enumerator {
	return jinja.enumerate_values(b.fields.keys)
}

fn (b &ErrorBag) get_value(key jinja.Value) ?jinja.Value {
	key.as_str()?
	return b.fields.get(key) or { jinja.from_seq([]) }
}

// FormErrors are validation errors by form. A form without errors is an
// empty bag, so templates read form_errors.login.email on any page.
struct FormErrors {
	jinja.ObjectBase
	forms jinja.ValueMap
}

fn (f &FormErrors) repr() jinja.ObjectRepr {
	return .map
}

fn (f &FormErrors) truth() ?bool {
	return f.forms.len() > 0
}

fn (f &FormErrors) len_hint() ?int {
	return f.forms.len()
}

fn (f &FormErrors) enumerate() jinja.Enumerator {
	return jinja.enumerate_values(f.forms.keys)
}

fn (f &FormErrors) get_value(key jinja.Value) ?jinja.Value {
	key.as_str()?
	bag := f.forms.get(key) or { return jinja.from_object(&ErrorBag{
		fields: jinja.new_value_map()
	}) }
	return bag
}

// error_context is the view's errors and form_errors: the validation errors
// the view was given, else the ones the session flashed, unless the view's
// data has its own.
fn error_context(request ?&web.Request, call foundation.ViewCall, layers []jinja.Value) jinja.Value {
	mut bags := map[string][]foundation.ViewFieldErrors{}
	mut order := []string{}
	if r := request {
		if r.has_session() {
			mut s := r.session()
			for name, fields in s.error_bags() {
				order << name
				bags[name] = fields.map(foundation.ViewFieldErrors{
					field:    it.field
					messages: it.messages
				})
			}
		}
	}
	if given := call.errors {
		bag := if call.errors_bag != '' { call.errors_bag } else { session.default_bag }
		if bag !in bags {
			order << bag
		}
		bags[bag] = given
	}
	mut forms := jinja.new_value_map()
	mut default_bag := jinja.from_object(&ErrorBag{
		fields: jinja.new_value_map()
	})
	for name in order {
		mut fields := jinja.new_value_map()
		for field in bags[name] {
			fields.insert(jinja.from_str(field.field), jinja.from_seq(field.messages.map(jinja.from_str(it))))
		}
		bag := jinja.from_object(&ErrorBag{
			fields: fields
		})
		forms.insert(jinja.from_str(name), bag)
		if name == session.default_bag {
			default_bag = bag
		}
	}
	mut entries := jinja.new_value_map()
	if own := find_in(layers, 'errors') {
		if own.kind() == .map {
			entries.insert(jinja.from_str('errors'), own)
		}
	} else {
		entries.insert(jinja.from_str('errors'), default_bag)
	}
	if own := find_in(layers, 'form_errors') {
		if own.kind() == .map {
			entries.insert(jinja.from_str('form_errors'), own)
		}
	} else {
		entries.insert(jinja.from_str('form_errors'), jinja.from_object(&FormErrors{
			forms: forms
		}))
	}
	return jinja.from_map(entries)
}

// find_in finds a variable in the latest layer that has it.
fn find_in(layers []jinja.Value, name string) ?jinja.Value {
	key := jinja.from_str(name)
	for i := layers.len - 1; i >= 0; i-- {
		if layers[i].kind() != .map {
			continue
		}
		if value := layers[i].get_item(key) {
			if !value.is_undefined() {
				return value
			}
		}
	}
	return none
}

fn config_of(ctx context.Context) ?&config.Config {
	app := foundation.app_from(ctx)?
	return &app.config
}

// feature_helper returns a feature's value: the application's own
// feature's, or else the logged-in user's, or a guest's. An inactive
// feature is false. A view can't pass a scope of its own, since a value
// reaches a view as JSON, without its type.
fn feature_helper(mut state jinja.State, args []jinja.Value) !jinja.Value {
	if args.len != 1 {
		return jinja.new_error(.invalid_operation, 'feature() takes the feature\'s name alone, and checks the application\'s own feature or the logged-in user\'s, got ${args.len} arguments')
	}
	name := jinja.string_arg(state, args[0])!
	ctx := context_of(state)!
	feature.features_of(ctx) or {
		return jinja.new_error(.invalid_operation, 'view: there is no feature named ${name}')
	}
	flag := feature.find(ctx, name) or {
		return jinja.new_error(.invalid_operation, 'view: there is no feature named ${name}')
	}
	return feature.value_for_request(ctx, flag) or {
		if err.msg().contains('needs a scope') {
			return jinja.new_error(.invalid_operation, 'view: feature "${name}" needs a request with authentication middleware, as it checks the logged-in user')
		}
		return jinja.new_error(.invalid_operation, err.msg())
	}
}
