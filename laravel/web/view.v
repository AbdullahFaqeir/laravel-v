module web

import laravel.foundation
import laravel.head
import laravel.jinja
import laravel.log
import laravel.session
import laravel.validation

// ViewState is what a view response renders: the view, its data, the
// fragments asked for and the errors given to it. Its response's copies
// share it, so a method called after view changes what renders.
@[heap]
struct ViewState {
mut:
	name      string
	data      jinja.Value
	fragments []string
	markup    map[string]string
	errors    ?validation.Errors
	bag       string
}

// RenderedView is the view a request rendered, for tests.
pub struct RenderedView {
pub:
	name      string
	data      jinja.Value
	fragments []string
mut:
	// state is how the view rendered, and session a copy of the session
	// when it did, for a test that renders it again.
	state   &ViewState = unsafe { nil }
	session ?string
}

// nothing is the data of a view that needs none: web.view('about', web.nothing).
pub const nothing = jinja.none_value

// view returns an HTML response that renders the named view
// (resources/views/<name>.html, with dots for directories) with data: a
// struct, whose fields the view reads by name, or a map.
//
//	return web.view('posts.create', CreatePage{tags: tags})
//
// The view renders when the handler returns, before the route's outer
// middleware runs, with the request in hand, so its helpers such as
// csrf_field() and old() read the request. A view that fails to render
// makes the response a 500.
pub fn view[T](name string, data T) Response {
	state := &ViewState{
		name: name
		data: jinja.to_value(data)
	}
	mut res := html('')
	res.view = state
	return res.then(fn [state] (mut r Request, mut res Response) ! {
		mut copy := ?string(none)
		// A test renders the view again after the session has dropped its
		// flash data, so it renders with the session as it is now.
		if !isnil(r.captured) && r.has_session() {
			mut current := r.sess
			copy = current.id() + '\n' + current.encode()
		}
		r.rendered = RenderedView{
			name:      state.name
			data:      state.data
			fragments: state.fragments.clone()
			state:     state
			session:   copy
		}
		res.body = r.render_view(state)!
	})
}

// fragment makes a view response render only the named blocks, such as a
// form swapped in place after a failed submission. It does nothing to a
// response that isn't a view.
pub fn (r Response) fragment(names ...string) Response {
	if mut state := r.view {
		state.fragments << names
	}
	return r
}

// with_html gives a view response markup to display without escaping,
// such as HTML rendered from trusted Markdown. The markup takes the place
// of any data with the same name. Never give it a visitor's input.
pub fn (r Response) with_html(name string, markup string) Response {
	if mut state := r.view {
		state.markup[name] = markup
	}
	return r
}

// with_error gives a field a validation message: on a view response, the
// view's error helpers read it in place of the session's errors; on any
// other response, such as a redirect, it is flashed to the session for
// the next request.
pub fn (r Response) with_error(field string, message string) Response {
	return r.with_errors('', validation.Errors([
		validation.FieldError{
			field:    field
			messages: [message]
		},
	]))
}

// with_errors gives validation errors to a bag (default when empty): a view
// response's error helpers read them in place of the session's, and any
// other response flashes them to the session for the next request. Errors
// given more than once add up.
pub fn (r Response) with_errors(bag string, errors validation.Errors) Response {
	if mut state := r.view {
		if bag != '' && state.bag != '' && state.bag != bag {
			state.errors = none
		}
		if bag != '' {
			state.bag = bag
		}
		mut fields := state.errors or { validation.Errors([]) }
		merge_errors(mut fields, errors)
		state.errors = fields
		return r
	}
	return r.then(fn [bag, errors] (mut r Request, mut _ Response) ! {
		if !r.has_session() {
			log.from(r).in_package('laravel/web').warn(r, 'validation errors flashed with a response were dropped, since the route has no session; flash data needs the StartSession middleware')
			return
		}
		mut s := r.session()
		name := if bag != '' { bag } else { r.error_bag() }
		mut fields := s.errors(name)
		merge_errors(mut fields, errors)
		s.flash_errors(name, fields)
	})
}

fn merge_errors(mut dst validation.Errors, src validation.Errors) {
	for field in src {
		mut found := false
		for i, existing in dst {
			if existing.field == field.field {
				mut messages := existing.messages.clone()
				messages << field.messages
				dst[i] = validation.FieldError{
					...existing
					messages: messages
				}
				found = true
				break
			}
		}
		if !found {
			dst << field
		}
	}
}

// rendered_view returns the view the request rendered, for tests.
pub fn (r &Request) rendered_view() ?RenderedView {
	return r.rendered
}

// render_view renders a view for the request.
fn (mut r Request) render_view(state &ViewState) !string {
	app := foundation.app_from(r) or { return error('web: the request has no application to render the view ${state.name} with') }
	views := app.views or {
		return error('web: there\'s no view named ${state.name}, because the application has no views')
	}
	mut errors := ?[]foundation.ViewFieldErrors(none)
	if given := state.errors {
		errors = given.map(foundation.ViewFieldErrors{
			field:    it.field
			messages: it.messages
		})
	}
	bag := if state.bag != '' { state.bag } else { r.error_bag() }
	return views.render(r, foundation.ViewCall{
		name:       state.name
		data:       state.data
		fragments:  state.fragments
		markup:     state.markup
		errors:     errors
		errors_bag: bag
	})
}

// no_view is the error of rerender for a request that rendered no view.
pub const no_view = error('web: the request rendered no view')

// rerender renders the named view with data as the request rendered its
// view: with its fragments, its markup and errors, and its session as it
// was, for a test's assert_renders, as the Go port's Request.Rerender.
pub fn (mut r Request) rerender[T](name string, data T) !string {
	rendered := r.rendered or { return no_view }
	if isnil(rendered.state) {
		return no_view
	}
	mut state := &ViewState{
		...*rendered.state
		name: name
		data: jinja.to_value(data)
	}
	saved := r.sess
	if copy := rendered.session {
		r.sess = session.new(copy.all_before('\n'), copy.all_after('\n'))
	}
	defer {
		r.sess = saved
	}
	return r.render_view(state)
}

// render_view_named renders a view for the request with data, as a
// handler's view would, and returns its HTML.
pub fn (mut r Request) render_view_named[T](name string, data T) !string {
	return r.render_view(&ViewState{
		name: name
		data: jinja.to_value(data)
	})
}

// render_view_with renders a view for the request with data and markup
// that renders without escaping, as with_html gives a view response, and
// returns its HTML. Inertia renders its root view with it.
pub fn (mut r Request) render_view_with(name string, data jinja.Value, markup map[string]string) !string {
	return r.render_view(&ViewState{
		name:   name
		data:   data
		markup: markup
	})
}

// ErrorPage is the data of an application's error views: errors.404, or
// errors.4xx and errors.5xx for the statuses without a view of their own.
pub struct ErrorPage {
pub:
	status  int
	title   string // the status's reason phrase, such as Not Found
	message string // what the page shows: the reason, or a 403's message
}

// error_view renders the application's view for an error status, or none
// when it has none for the status or the view fails.
fn error_view(r &Request, status int, message string) ?Response {
	app := foundation.app_from(r) or { return none }
	views := app.views or { return none }
	mut name := 'errors.${status}'
	if !views.has(name) {
		name = 'errors.${status / 100}xx'
		if !views.has(name) {
			return none
		}
	}
	mut rr := unsafe { r }
	if _ := r.ctx.value('laravel.head') {
		head.error_page(r, status)
	}
	mut res := view(name, ErrorPage{
		status:  status
		title:   reason(status)
		message: message
	})
	if failure := res.finish(mut rr) {
		log.from(r).in_package('laravel/web').error(r, 'the error view failed, so the built-in page was shown', log.attr('status',
			status), log.attr('error', failure.msg()))
		return none
	}
	return res.with_status(status)
}
