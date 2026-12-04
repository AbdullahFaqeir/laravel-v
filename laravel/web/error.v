module web

import net.http
import laravel.foundation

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

pub fn (e HttpError) msg() string {
	return if e.message != '' { e.message } else { reason(e.status) }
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
		419 { 'Page Expired' }
		else { http.status_from_int(status).str() }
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

// render_error answers an error: JSON for a client that expects it, and a
// page otherwise. Server errors that the handler didn't choose are logged.
pub fn render_error(r &Request, err IError) Response {
	status := status_of(err)
	message := public_message(r, err)
	debug := debug_of(r)
	mut fault := status >= 500
	if err is HttpError {
		fault = fault && err.cause != none
	}
	if fault {
		eprintln('[${r.id}] ${r.method} ${r.path}: ${err.msg()}')
	}
	mut res := if r.expects_json() {
		mut body := '{"message":${json_string(message)}'
		if err is InputError {
			body += ',"errors":${err.errors_json()}'
		}
		if debug && status >= 500 {
			body += ',"error":${json_string(err.type_name())}'
		}
		Response{
			body: body + '}'
		}.with_header('Content-Type', 'application/json')
	} else {
		html(error_page(status, message))
	}
	res.status = status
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
	fields map[string][]string
}

pub fn (e InputError) msg() string {
	for _, messages in e.fields {
		if messages.len > 0 {
			extra := e.count() - 1
			return if extra > 0 {
				'${messages[0]} (and ${extra} more ${if extra == 1 { 'error' } else { 'errors' }})'
			} else {
				messages[0]
			}
		}
	}
	return 'The given data was invalid.'
}

pub fn (e InputError) code() int {
	return 422
}

fn (e InputError) count() int {
	mut n := 0
	for _, messages in e.fields {
		n += messages.len
	}
	return n
}

fn (e InputError) errors_json() string {
	mut parts := []string{}
	for field, messages in e.fields {
		parts << json_string(field) + ':[' + messages.map(json_string(it)).join(',') + ']'
	}
	return '{' + parts.join(',') + '}'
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

fn error_page(status int, message string) string {
	title := escape_html(reason(status))
	msg := escape_html(message)
	return '<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>${status} ${title}</title><style>body{margin:0;font-family:ui-sans-serif,system-ui,sans-serif}.center{display:flex;align-items:center;justify-content:center;min-height:100vh;gap:1rem;color:#4b5563}strong{font-size:1.125rem;padding-right:1rem;border-right:1px solid #d1d5db}</style></head><body><div class="laravel-error"><div class="center"><strong>${status}</strong><span>${msg}</span></div></div></body></html>'
}
