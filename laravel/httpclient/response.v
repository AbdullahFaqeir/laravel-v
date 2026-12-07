module httpclient

import context
import json2
import time
import laravel.date
import laravel.tracing

// Response is the status, headers, whole body and final URL of a request.
@[heap]
pub struct Response {
pub:
	// status is the HTTP status code, such as 200.
	status int
	header Header
	body   []u8
	// url is the URL that answered, after any redirects.
	url string
}

// successful tells whether the status is 2xx.
pub fn (r &Response) successful() bool {
	return r.status >= 200 && r.status < 300
}

// redirect tells whether the status is 3xx. A client follows up to 10
// redirects, so it's usually true only with check_redirect.
pub fn (r &Response) redirect() bool {
	return r.status >= 300 && r.status < 400
}

// failed tells whether the status is 4xx or 5xx.
pub fn (r &Response) failed() bool {
	return r.client_error() || r.server_error()
}

// client_error tells whether the status is 4xx.
pub fn (r &Response) client_error() bool {
	return r.status >= 400 && r.status < 500
}

// server_error tells whether the status is 5xx.
pub fn (r &Response) server_error() bool {
	return r.status >= 500 && r.status < 600
}

// text returns the body as a string.
pub fn (r &Response) text() string {
	return r.body.bytestr()
}

// json reads the body as T, whatever the status. A body that isn't JSON
// for T fails with a DecodeError:
//
//	user := res.json[GitHubUser]()!
pub fn (r &Response) json[T]() !T {
	return json2.decode[T](r.body.bytestr()) or {
		return DecodeError{
			url:       redact(r.url)
			status:    r.status
			type_name: typeof[T]().name
			body:      summarize(r.body)
			cause:     err
		}
	}
}

// ensure_successful fails with a StatusError when the status isn't 2xx.
pub fn (r &Response) ensure_successful() ! {
	if !r.successful() {
		return StatusError{
			response: r
		}
	}
}

// retry_after reads the Retry-After header of a 429 or 503 response: how
// long the server asks to wait before trying again, as seconds or an HTTP
// date, which is measured against the application's clock in ctx. It
// returns false for another status, or a header that's missing or isn't
// either.
//
// A queued job can release itself after a rate limit:
//
//	if err is httpclient.StatusError {
//		wait, ok := err.response.retry_after(ctx)
//		if ok {
//			return queue.release(wait)
//		}
//	}
pub fn (r &Response) retry_after(ctx context.Context) (time.Duration, bool) {
	if r.status != 429 && r.status != 503 {
		return 0, false
	}
	value := r.header.get('Retry-After').trim_space()
	if value != '' && value.bytes().all(it >= `0` && it <= `9`) {
		seconds := value.u64()
		max_seconds := u64(max_i64 / i64(time.second))
		capped := if seconds > max_seconds || value.len > 19 { max_seconds } else { seconds }
		return time.Duration(i64(capped) * i64(time.second)), true
	}
	at := parse_http_time(value) or { return 0, false }
	wait := at - date.now(ctx)
	return if wait > 0 { wait } else { time.Duration(0) }, true
}

// parse_http_time reads an HTTP date in any of the three forms Go's
// http.ParseTime takes: RFC 1123, RFC 850 and asctime, in GMT.
pub fn parse_http_time(value string) ?time.Time {
	months := ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov',
		'Dec']
	fields := value.split(' ').filter(it != '')
	mut day, mut month, mut year, mut clock := 0, 0, 0, ''
	if fields.len == 6 && fields[0].ends_with(',') && fields[5] == 'GMT' {
		// Mon, 02 Jan 2006 15:04:05 GMT
		day = fields[1].int()
		month = months.index(fields[2]) + 1
		year = fields[3].int()
		clock = fields[4]
		if fields[1].len != 2 || fields[3].len != 4 {
			return none
		}
	} else if fields.len == 4 && fields[0].ends_with(',') && fields[3] == 'GMT' {
		// Monday, 02-Jan-06 15:04:05 GMT
		parts := fields[1].split('-')
		if parts.len != 3 || parts[0].len != 2 || parts[2].len != 2 {
			return none
		}
		day = parts[0].int()
		month = months.index(parts[1]) + 1
		yy := parts[2].int()
		year = if yy >= 69 { 1900 + yy } else { 2000 + yy }
		clock = fields[2]
	} else if fields.len == 5 {
		// Mon Jan _2 15:04:05 2006
		month = months.index(fields[1]) + 1
		day = fields[2].int()
		clock = fields[3]
		year = fields[4].int()
		if fields[4].len != 4 {
			return none
		}
	} else {
		return none
	}
	parts := clock.split(':')
	if month < 1 || day < 1 || day > 31 || parts.len != 3 || parts.any(it.len != 2) {
		return none
	}
	hour, minute, second := parts[0].int(), parts[1].int(), parts[2].int()
	if hour > 23 || minute > 59 || second > 59 {
		return none
	}
	return time.new(year: year, month: month, day: day, hour: hour, minute: minute, second: second)
}

// Stream is a response whose body is read as it arrives. Close its body
// when done.
@[heap]
pub struct Stream {
pub:
	status int
	header Header
	url    string
pub mut:
	body Body
}

// ConnectionError is a request that got no response: a host that
// couldn't be found or reached, a TLS failure, a timeout, a canceled
// context, or a faked failed connection.
pub struct ConnectionError {
	Error
pub:
	// url is the request URL without credentials, query string or
	// fragment.
	url string
	// cause is the transport's error, or the context's cause.
	cause IError
	// timeout is true when a timeout passed.
	timeout bool
}

pub fn (e ConnectionError) msg() string {
	reason := if e.timeout { 'it timed out' } else { e.cause.msg() }
	return 'httpclient: the request to ${e.url} failed: ${reason}'
}

// unwrap is the error's cause.
pub fn (e ConnectionError) unwrap() IError {
	return e.cause
}

// timed_out tells whether a timeout passed.
pub fn (e ConnectionError) timed_out() bool {
	return e.timeout
}

// trace_summary describes the failure by its kind: timeout,
// connection_refused, tls, dns or _OTHER.
pub fn (e ConnectionError) trace_summary() tracing.TraceSummary {
	text := e.cause.msg().to_lower()
	kind := if e.timeout || e.cause is TimedOut {
		'timeout'
	} else if text.contains('connection refused') {
		'connection_refused'
	} else if text.contains('could not resolve') || text.contains('no such host')
		|| text.contains('name or service not known') {
		'dns'
	} else if text.contains('ssl') || text.contains('tls') || text.contains('certificate') {
		'tls'
	} else {
		'_OTHER'
	}
	return tracing.TraceSummary{kind, kind}
}

// StatusError is a response with a status outside 2xx, when
// ensure_successful or retry is set. Its message has the URL, the status
// and the start of the body.
pub struct StatusError {
	Error
pub:
	response &Response
}

pub fn (e StatusError) msg() string {
	mut message := 'httpclient: the request to ${redact(e.response.url)} returned ${e.response.status} ${status_text(e.response.status)}'
	summary := summarize(e.response.body)
	if summary != '' {
		message += ': ' + summary
	}
	return message
}

pub fn (e StatusError) code() int {
	return e.response.status
}

// permanent tells whether sending again can't succeed, as
// permanent_status says. Queued mail, texts and notifications that fail
// with a permanent error aren't tried again.
pub fn (e StatusError) permanent() bool {
	return permanent_status(e.response.status)
}

// trace_summary describes the failure by its status, never its body.
pub fn (e StatusError) trace_summary() tracing.TraceSummary {
	return tracing.TraceSummary{e.response.status.str(), 'HTTP ${e.response.status}'}
}

// permanent_status tells whether a status is a client error that sending
// again can't fix: any 4xx but 408 Request Timeout, 409 Conflict and 429
// Too Many Requests.
pub fn permanent_status(status int) bool {
	return status >= 400 && status < 500 && status != 408 && status != 409 && status != 429
}

// DecodeError is a body that Response.json can't read as its type.
pub struct DecodeError {
	Error
pub:
	// url is the response URL without credentials, query string or
	// fragment.
	url       string
	status    int
	type_name string
	// body is the start of the body.
	body  string
	cause IError
}

pub fn (e DecodeError) msg() string {
	body := if e.body == '' { 'its body is empty' } else { 'its body starts: ' + e.body }
	return "httpclient: the response from ${e.url} (${e.status}) can't be decoded as ${e.type_name} (${body}): ${e.cause.msg()}"
}

// unwrap is the error's cause.
pub fn (e DecodeError) unwrap() IError {
	return e.cause
}

// trace_summary describes the failure without the body.
pub fn (e DecodeError) trace_summary() tracing.TraceSummary {
	return tracing.TraceSummary{'decode', 'HTTP response decode failed'}
}

// InvalidError is a request that's never sent, because its URL, a header
// or its body isn't valid.
pub struct InvalidError {
	Error
pub:
	cause IError
}

pub fn (e InvalidError) msg() string {
	return e.cause.msg()
}

// unwrap is the error's cause.
pub fn (e InvalidError) unwrap() IError {
	return e.cause
}

// trace_summary describes the request without quoting it.
pub fn (e InvalidError) trace_summary() tracing.TraceSummary {
	return tracing.TraceSummary{'invalid', 'the HTTP request is invalid'}
}

// summarize returns the start of a body, for messages.
fn summarize(body []u8) string {
	text := body.bytestr().trim_space().runes()
	if text.len > 120 {
		return text[..120].string() + ' (truncated...)'
	}
	return text.string()
}

// status_text returns a status's text, as Go's http.StatusText does.
pub fn status_text(status int) string {
	return match status {
		100 { 'Continue' }
		101 { 'Switching Protocols' }
		102 { 'Processing' }
		103 { 'Early Hints' }
		200 { 'OK' }
		201 { 'Created' }
		202 { 'Accepted' }
		203 { 'Non-Authoritative Information' }
		204 { 'No Content' }
		205 { 'Reset Content' }
		206 { 'Partial Content' }
		207 { 'Multi-Status' }
		208 { 'Already Reported' }
		226 { 'IM Used' }
		300 { 'Multiple Choices' }
		301 { 'Moved Permanently' }
		302 { 'Found' }
		303 { 'See Other' }
		304 { 'Not Modified' }
		305 { 'Use Proxy' }
		307 { 'Temporary Redirect' }
		308 { 'Permanent Redirect' }
		400 { 'Bad Request' }
		401 { 'Unauthorized' }
		402 { 'Payment Required' }
		403 { 'Forbidden' }
		404 { 'Not Found' }
		405 { 'Method Not Allowed' }
		406 { 'Not Acceptable' }
		407 { 'Proxy Authentication Required' }
		408 { 'Request Timeout' }
		409 { 'Conflict' }
		410 { 'Gone' }
		411 { 'Length Required' }
		412 { 'Precondition Failed' }
		413 { 'Request Entity Too Large' }
		414 { 'Request URI Too Long' }
		415 { 'Unsupported Media Type' }
		416 { 'Requested Range Not Satisfiable' }
		417 { 'Expectation Failed' }
		418 { "I'm a teapot" }
		421 { 'Misdirected Request' }
		422 { 'Unprocessable Entity' }
		423 { 'Locked' }
		424 { 'Failed Dependency' }
		425 { 'Too Early' }
		426 { 'Upgrade Required' }
		428 { 'Precondition Required' }
		429 { 'Too Many Requests' }
		431 { 'Request Header Fields Too Large' }
		451 { 'Unavailable For Legal Reasons' }
		500 { 'Internal Server Error' }
		501 { 'Not Implemented' }
		502 { 'Bad Gateway' }
		503 { 'Service Unavailable' }
		504 { 'Gateway Timeout' }
		505 { 'HTTP Version Not Supported' }
		506 { 'Variant Also Negotiates' }
		507 { 'Insufficient Storage' }
		508 { 'Loop Detected' }
		510 { 'Not Extended' }
		511 { 'Network Authentication Required' }
		else { '' }
	}
}
