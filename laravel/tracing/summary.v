module tracing

import x.json2

// Summarizer is a framework error that knows how a span may describe it:
// its error.type and status description, which never quote what the
// error's message may hold, such as a statement's values or an email
// address, as the Go port's telemetry summarizer. An empty error type
// means the error only wraps the one that describes the failure.
pub interface Summarizer {
	trace_summary() TraceSummary
}

// TraceSummary is how a span describes a failure: its error.type and
// status description.
pub struct TraceSummary {
pub:
	kind        string
	description string
}

// Unwrapper is an error that wraps another.
interface Unwrapper {
	unwrap() IError
}

// summary returns the error.type and status description that a span
// exports for err: a framework error's own summary, found through the
// errors it wraps, json for the JSON decoder's errors, or else _OTHER and
// the error's message, which the application wrote.
pub fn summary(err IError) (string, string) {
	mut current := err
	for _ in 0 .. 32 {
		if current is Summarizer {
			s := current.trace_summary()
			if s.kind != '' {
				return s.kind, s.description
			}
		}
		// The JSON decoder's errors quote the input around what it couldn't
		// read, as the Go port's isJSON.
		if current is json2.JsonDecodeError || current is json2.JsonScanError {
			return 'json', 'JSON error'
		}
		if current is Unwrapper {
			current = current.unwrap()
			continue
		}
		break
	}
	return '_OTHER', err.msg()
}

// Failure is a failure without an error of its own, such as a 5xx
// response or an exit status, with the error.type and description its
// span exports.
pub struct Failure {
	Error
pub:
	kind        string
	description string
}

pub fn (f Failure) msg() string {
	return f.description
}

pub fn (f Failure) trace_summary() TraceSummary {
	return TraceSummary{f.kind, f.description}
}

// method returns the method for a span's name and attributes: one of the
// standard methods, or _OTHER, so a client's made-up methods don't each
// name spans of their own.
pub fn method(m string) string {
	return if m in ['GET', 'HEAD', 'POST', 'PUT', 'PATCH', 'DELETE', 'OPTIONS', 'CONNECT', 'TRACE'] {
		m
	} else {
		'_OTHER'
	}
}

// span_method returns the method that names a span: one of the standard
// methods, or HTTP for any other, as the HTTP conventions name it.
pub fn span_method(m string) string {
	normalized := method(m)
	return if normalized == '_OTHER' { 'HTTP' } else { normalized }
}

// method_attrs returns a request's http.request.method, and its
// http.request.method_original when the method isn't a standard one.
pub fn method_attrs(raw string) []Attr {
	normalized := method(raw)
	if normalized == '_OTHER' && raw != '' {
		return [str_attr('http.request.method', normalized),
			str_attr('http.request.method_original', raw)]
	}
	return [str_attr('http.request.method', normalized)]
}
