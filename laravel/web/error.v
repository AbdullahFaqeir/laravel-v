module web

import context
import net.http
import laravel.foundation
import laravel.log
import laravel.validation
import laravel.tracing

// HttpError is an error with an HTTP status, like Laravel's abort(404).
// With no message, it shows the status's reason phrase.
pub struct HttpError {
	Error
pub:
	status  int
	message string
	cause   ?IError           // the underlying error, shown only in debug mode
	headers map[string]string // sent with the error's response, such as Retry-After
}

// msg is the error's message, or its status's reason phrase, followed by
// its cause when it has one and no message, as the Go port's web.Error.
pub fn (e HttpError) msg() string {
	if e.message == '' {
		if cause := e.cause {
			return reason(e.status) + ': ' + cause.msg()
		}
	}
	return if e.message != '' { e.message } else { reason(e.status) }
}

// unwrap returns the error's cause, or none.
pub fn (e HttpError) unwrap() IError {
	return e.cause or { none }
}

pub fn (e HttpError) code() int {
	return e.status
}

// abort stops the request with a status: web.abort(404).
pub fn abort(code int) Response {
	return fail(HttpError{
		status: code
	})
}

// abort_with stops the request with a status and a message for the visitor.
pub fn abort_with(code int, message string) Response {
	return fail(HttpError{
		status:  code
		message: message
	})
}

// fail turns an error into a response. An error whose code() is an HTTP
// error status (such as a 404 from a missing model) keeps it; any other
// error is a 500, whose cause the visitor never sees outside debug mode.
pub fn fail(err IError) Response {
	return Response{
		status: status_of(err)
		err:    err
	}
}

// status_of returns the HTTP status an error stands for.
pub fn status_of(err IError) int {
	c := err.code()
	return if c >= 400 && c < 600 { c } else { 500 }
}

// reason returns a status's phrase, such as "Not Found".
pub fn reason(status int) string {
	return match status {
		413 { 'Content Too Large' }
		414 { 'URI Too Long' }
		416 { 'Range Not Satisfiable' }
		419 { 'Page Expired' }
		422 { 'Unprocessable Content' }
		500 { 'Server Error' }
		else { if http.status_from_int(status).str() != '' { http.status_from_int(status).str() } else { 'Error' } }
	}
}

fn debug_of(r &Request) bool {
	app := foundation.app_from(r.ctx) or { return false }
	return app.config.app.debug
}

// public_message is what a visitor may read about an error. A server
// error says only "Server Error" unless the application is in debug mode
// or the handler chose the status itself with abort.
pub fn public_message(r &Request, err IError) string {
	status := status_of(err)
	if err is HttpError {
		chosen := err.cause == none
		if status >= 500 && !debug_of(r) && !chosen {
			return 'Server Error'
		}
		return err.msg()
	}
	if status >= 500 && !debug_of(r) {
		return 'Server Error'
	}
	return err.msg()
}

// is_fault reports whether err is the application's fault, and so is
// reported: a server error, other than an HttpError without a cause.
pub fn is_fault(err IError) bool {
	if status_of(err) < 500 {
		return false
	}
	if err is HttpError {
		return err.cause != none
	}
	return true
}

// ShutdownError is the cause of the cancellation of a request's or
// background work's context when the server's or a command's shutdown
// timeout ends while it is still running, as the Go port's
// web.ErrShutdown.
pub struct ShutdownError {
	Error
}

pub fn (e ShutdownError) msg() string {
	return 'web: the server shut down while the request was in progress'
}

// report logs an error that is the application's fault at the error level,
// as the Go port's Kernel.Report, with the context's request ID and
// values: web.report(ctx, err).
pub fn report(ctx context.Context, err IError, attrs ...log.Attr) {
	if is_fault(err) {
		write_report(ctx, err, []log.Attr{}, attrs)
	}
}

// report_request reports a request's failure with its method and path.
fn report_request(r &Request, err IError) {
	write_report(r, err, [log.attr('method', r.method), log.attr('path', r.path)], []log.Attr{})
}

// write_report logs err, and passes it to the application's report hook,
// unless the application ignores it.
fn write_report(ctx context.Context, err IError, request_attrs []log.Attr, attrs []log.Attr) {
	// A test's request records what it reports, unless the application
	// ignores it, as the Go port's Kernel.report.
	if ctx is &Request {
		if !isnil(ctx.captured) && log.reports(ctx, err) {
			mut captured := ctx.captured
			captured.record(err)
		}
	}
	mut all := request_attrs.clone()
	all << attrs
	all << log.attr('type', err.type_name())
	log.report(ctx, log.from(ctx).in_package('laravel/web'), err, ...all)
}

// Errors customizes how the application reports and renders errors, as
// the Go port's web.Errors: `laravel.Options.errors`, and a provider's
// `app.errors`.
pub struct Errors {
pub:
	// ignore returns true for server errors that are neither logged nor
	// reported. Client errors (4xx) and errors from abort, which have no
	// cause, never are.
	ignore fn (err IError) bool = unsafe { nil }
	// report runs after a server error is logged, to send it elsewhere,
	// such as to an error tracker. During a request, ctx is the request.
	report fn (ctx context.Context, err IError) = unsafe { nil }
	// render returns a response of its own for err, or none for the
	// default one. A response that fails falls back to the default.
	render fn (r &Request, err IError) ?Response = unsafe { nil }
	// respond sees every error response, the default ones included, and
	// returns the one to send, or none to send res. A response that fails
	// isn't sent: res is.
	respond fn (r &Request, res Response, err IError) ?Response = unsafe { nil }
	// dont_flash lists the input fields, by dot path (`ssn`,
	// `card.number`, `cards.*.number`), that are never flashed as old
	// input, beside the password fields (password, password_confirmation
	// and current_password), which never are, at any depth.
	dont_flash []string
}

const errors_key = 'laravel.web.errors'

// with_errors returns a copy of ctx whose requests render their errors
// with hooks.
pub fn with_errors(ctx context.Context, hooks &Errors) context.Context {
	return context.with_value(ctx, errors_key, context.Any(hooks))
}

// errors_from returns the error hooks of the application ctx carries.
fn errors_from(ctx context.Context) ?&Errors {
	v := ctx.value(errors_key)?
	if v is &Errors {
		return v
	}
	return none
}

// render_error answers an error: JSON for a client that expects it, and a
// page otherwise. Server errors that the handler didn't choose are logged.
pub fn render_error(r &Request, err IError) Response {
	if is_fault(err) {
		report_request(r, err)
	}
	mut res := render_error_response(r, err)
	// An error with headers of its own, such as a rate limit's, adds them
	// to whichever response renders it.
	if err is HeaderError {
		for k, v in err.response_headers() {
			res.header.set_custom(k, v) or {}
		}
	}
	if hooks := errors_from(r) {
		if hooks.respond != unsafe { nil } {
			if mut adjusted := hooks.respond(r, res, err) {
				mut rr := unsafe { r }
				if _ := adjusted.finish(mut rr) {
				} else {
					res = adjusted
				}
			}
		}
	}
	return res
}

// HeaderError is an error that adds headers to the response that renders
// it, such as a rate limit's Retry-After.
pub interface HeaderError {
	response_headers() map[string]string
}

fn render_error_response(r &Request, err IError) Response {
	mut rr := unsafe { r }
	// The application's render hook comes first; a response that fails
	// falls through.
	if hooks := errors_from(r) {
		if hooks.render != unsafe { nil } {
			if mut own := hooks.render(r, err) {
				if _ := own.finish(mut rr) {
				} else {
					return own
				}
			}
		}
	}
	// An error that renders its own response, such as an unauthenticated
	// visitor sent to the login page, does; one that fails falls through.
	if err is Responder {
		if mut own := err.respond(r) {
			if _ := own.finish(mut rr) {
			} else {
				return own
			}
		}
	}
	// A form's invalid input goes back to the form with its errors and
	// input, for a browser on a route with a session.
	if err is InputError && status_of(err) == 422 && r.has_session() && !r.expects_json() {
		return redirect_invalid(mut rr, err)
	}
	return render_error_page(r, err)
}

// Responder is an error that renders its own response; none, or one that
// fails, falls back to the error page.
pub interface Responder {
	respond(r &Request) ?Response
}

fn redirect_invalid(mut r Request, invalid InputError) Response {
	mut s := r.session()
	bag := if invalid.bag != '' { invalid.bag } else { r.error_bag() }
	s.flash_errors(bag, invalid.fields)
	s.flash_input(flashed_input(r))
	mut res := back()
	res.finish(mut r)
	return res
}

fn render_error_page(r &Request, err IError) Response {
	status := status_of(err)
	message := public_message(r, err)
	debug := debug_of(r)
	mut res := if r.expects_json() {
		// Go writes the keys of the body in order.
		mut parts := []string{}
		if debug && status >= 500 {
			parts << '"error":${json_string(err.type_name())}'
		}
		if invalid := input_error_of(err) {
			parts << '"errors":${invalid.fields.to_json()}'
		}
		parts << '"message":${json_string(message)}'
		Response{
			body: '{' + parts.join(',') + '}'
		}.with_header('Content-Type', 'application/json')
	} else if status >= 500 && debug {
		html(error_page(status, message))
	} else {
		page := page_message(status, message)
		error_view(r, status, page) or { html(error_page(status, page)) }
	}
	res.status = status
	res.failure = err
	if err is HttpError {
		for k, v in err.headers {
			res.header.set_custom(k, v) or {}
		}
	}
	return res
}

// InputError reports invalid input, field by field, with a 422.
pub struct InputError {
	Error
pub:
	// fields lists the invalid fields and their messages in the order of
	// the form's fields.
	fields validation.Errors
	// bag names the error bag, for pages with several forms.
	bag string
}

// msg returns the first message and how many more there are, such as "The
// title field is required. (and 2 more errors)".
pub fn (e InputError) msg() string {
	mut messages := []string{}
	for field in e.fields {
		messages << field.messages
	}
	return match messages.len {
		0 { 'The given data was invalid.' }
		1 { messages[0] }
		2 { messages[0] + ' (and 1 more error)' }
		else { '${messages[0]} (and ${messages.len - 1} more errors)' }
	}
}

pub fn (e InputError) code() int {
	return 422
}

// input_error_of finds an InputError in err or in what it wraps.
fn input_error_of(err IError) ?InputError {
	if err is InputError {
		return err
	}
	if err is HttpError {
		if cause := err.cause {
			return input_error_of(cause)
		}
	}
	return none
}

fn json_string(s string) string {
	mut out := []u8{cap: s.len + 2}
	out << `"`
	for ch in s.bytes() {
		match ch {
			`"` {
				out << '\\"'.bytes()
			}
			`\\` {
				out << '\\\\'.bytes()
			}
			`\n` {
				out << '\\n'.bytes()
			}
			`\r` {
				out << '\\r'.bytes()
			}
			`\t` {
				out << '\\t'.bytes()
			}
			else {
				if ch < 0x20 {
					out << '\\u00${ch.hex()}'.bytes()
				} else {
					out << ch
				}
			}
		}
	}
	out << `"`
	return out.bytestr()
}

pub fn escape_html(s string) string {
	return s.replace_each(['&', '&amp;', '<', '&lt;', '>', '&gt;', '"', '&quot;', "'", '&#39;'])
}

// page_message is what an error page shows: the status's reason phrase,
// or for a 403 the error's message, such as a policy's denial.
pub fn page_message(status int, message string) string {
	if status == 403 {
		return message
	}
	return reason(status)
}

fn error_page(status int, message string) string {
	title := escape_html(reason(status))
	msg := escape_html(message)
	return '<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>${status} ${title}</title><style>body{margin:0;font-family:ui-sans-serif,system-ui,sans-serif}.center{display:flex;align-items:center;justify-content:center;min-height:100vh;gap:1rem;color:#4b5563}strong{font-size:1.125rem;padding-right:1rem;border-right:1px solid #d1d5db}</style></head><body><div class="laravel-error"><div class="center"><strong>${status}</strong><span>${msg}</span></div></div></body></html>'
}

// trace_summary describes an error without a cause by its status. One with
// a cause is described by its cause.
pub fn (e HttpError) trace_summary() tracing.TraceSummary {
	if cause := e.cause {
		kind, description := tracing.summary(cause)
		return tracing.TraceSummary{kind, description}
	}
	return tracing.TraceSummary{e.status.str(), http.status_from_int(e.status).str()}
}
