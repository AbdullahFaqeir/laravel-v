module httpclient

import context
import io
import time
import laravel.log
import laravel.tracing

// error_body_limit is how much of a failed streamed response's body its
// error holds.
const error_body_limit = 8 << 10

// Sent is a request's outcome: a whole response, or a streamed one.
struct Sent {
	response ?&Response
	stream   ?&Stream
}

// Retry is how often a client tries a request, and how long it waits
// between attempts.
struct Retry {
	times int
	waits []time.Duration
}

// wait returns how long to wait after an attempt, from 1: each wait in
// turn, then the last again.
fn (r Retry) wait(attempt int) time.Duration {
	if r.waits.len == 0 {
		return 0
	}
	i := if attempt < r.waits.len { attempt } else { r.waits.len }
	return r.waits[i - 1]
}

// run sends a request, and tries it again as the client was set to.
fn (c Client) run(ctx context.Context, method string, raw string, streaming bool) !Sent {
	if failed := c.err {
		return InvalidError{
			cause: failed
		}
	}
	url := c.resolve(raw) or { return InvalidError{
		cause: err
	} }
	of := c.outgoing() or { return InvalidError{
		cause: err
	} }
	body := of.body
	mut transport := c.base_transport()
	mut faked := false
	slot := c.fakes
	if !isnil(slot) {
		if f := slot.get() {
			transport = f.transport(transport)
			faked = true
		}
	}
	mut deadline := time.Time{}
	if c.total_limit > 0 {
		deadline = time.now().add(c.total_limit)
	}
	mut attempt := 1
	for {
		sctx, mut span := start_span(ctx, method, url, attempt)
		mut outcome := Sent{}
		mut failure := ?IError(none)
		if got := c.attempt(sctx, mut transport, method, url, body, streaming, c.attempt_timeout(deadline)) {
			outcome = got
		} else {
			failure = err
		}
		end_span(mut span, outcome, failure)
		wait, again := c.retry_wait(ctx, failure, attempt, deadline)
		if !again {
			if f := failure {
				return f
			}
			return outcome
		}
		attempt++
		// A fake answers at once, so a test doesn't wait for its
		// retries, but the skipped wait still counts toward the total
		// timeout, so a faked request stops where a real one would.
		if faked {
			if !unset(deadline) {
				deadline = deadline.add(-wait)
			}
			continue
		}
		if !sleep_unless_done(ctx, wait) {
			return ConnectionError{
				url:   redact(url)
				cause: context.cause(ctx)
			}
		}
	}
	return error('httpclient: no response')
}

// base_transport returns the transport a request goes through before any
// fake: the one set with transport, or the client's pool.
fn (c Client) base_transport() RoundTripper {
	if t := c.custom_transport {
		return t
	}
	mut pool := c.pool
	if isnil(pool) {
		pool = new_pool()
	}
	return RoundTripper(pool)
}

// sleep_unless_done waits d, and returns false when ctx ends first.
fn sleep_unless_done(ctx context.Context, d time.Duration) bool {
	end := time.now().add(d)
	for {
		mut c := ctx
		if c.err() !is none {
			return false
		}
		left := end - time.now()
		if left <= 0 {
			return true
		}
		time.sleep(if left < read_slice { left } else { read_slice })
	}
	return true
}

// attempt_timeout returns how long an attempt that starts now may take:
// its timeout, cut to what's left before deadline, if any.
fn (c Client) attempt_timeout(deadline time.Time) time.Duration {
	if unset(deadline) {
		return c.attempt_limit
	}
	mut left := deadline - time.now()
	if left < time.nanosecond {
		left = time.nanosecond
	}
	if c.attempt_limit == 0 {
		return left
	}
	return if left < c.attempt_limit { left } else { c.attempt_limit }
}

// retry_wait returns how long to wait before trying again after an
// attempt failed, and false when it isn't tried again. A Retry-After
// header can make the wait longer.
fn (c Client) retry_wait(ctx context.Context, failure ?IError, attempt int, deadline time.Time) (time.Duration, bool) {
	err := failure or { return 0, false }
	mut cx := ctx
	if attempt >= c.retries.times || cx.err() !is none {
		return 0, false
	}
	is_status := err is StatusError
	if err !is ConnectionError && !is_status {
		return 0, false
	}
	if when := c.retry_filter {
		if !when(err, attempt) {
			return 0, false
		}
	}
	backoff := c.retries.wait(attempt)
	mut asked := time.Duration(0)
	if err is StatusError {
		asked, _ = err.response.retry_after(ctx)
	}
	wait := if asked > backoff { asked } else { backoff }
	if !unset(deadline) {
		return wait, wait < deadline - time.now()
	}
	return wait, asked <= backoff || (c.attempt_limit > 0 && asked <= c.attempt_limit)
}

// attempt sends a request once, waiting up to timeout for its response.
fn (c Client) attempt(ctx context.Context, mut transport RoundTripper, method string, url string, body ?&Outgoing, streaming bool, timeout time.Duration) !Sent {
	mut watch := new_watch(ctx, timeout)
	mut req := c.request(ctx, method, url, body, watch)!
	started := time.now()
	mut incoming := c.follow(mut transport, mut req, ctx) or {
		mapped := connection_error(ctx, url, err)
		c.log(ctx, req, 0, mapped, started)
		return mapped
	}
	failed := c.ensures_success && !(incoming.status >= 200 && incoming.status < 300)
	mut res := &Response{
		status: incoming.status
		header: incoming.header
		url:    incoming.url
	}
	if !streaming {
		data := read_all(mut incoming.body, -1) or {
			incoming.body.close()
			mapped := connection_error(ctx, url, err)
			c.log(ctx, req, 0, mapped, started)
			return mapped
		}
		incoming.body.close()
		res = &Response{
			...res
			body: data
		}
	} else if failed {
		// A body kept for diagnosis mustn't hide the status, or grow
		// without a bound.
		data := read_all(mut incoming.body, error_body_limit) or { []u8{} }
		incoming.body.close()
		res = &Response{
			...res
			body: data
		}
	} else {
		watch.streaming_on()
	}
	c.log(ctx, req, res.status, none, started)
	for hook in c.after_hooks {
		hook(res)
	}
	if failed {
		return StatusError{
			response: res
		}
	}
	if streaming {
		return Sent{
			stream: &Stream{
				status: res.status
				header: res.header
				url:    res.url
				body:   StreamBody{
					inner: incoming.body
					url:   redact(url)
				}
			}
		}
	}
	return Sent{
		response: res
	}
}

// read_all reads a body to its end, or to limit bytes when limit isn't
// negative.
fn read_all(mut body Body, limit int) ![]u8 {
	mut out := []u8{}
	mut buf := []u8{len: 32 * 1024}
	for {
		if limit >= 0 && out.len >= limit {
			break
		}
		n := read_body(mut body, mut buf)!
		if n < 0 {
			break
		}
		if limit >= 0 && out.len + n > limit {
			out << buf[..limit - out.len]
			break
		}
		out << buf[..n]
	}
	return out
}

// read_body reads into buf, and returns -1 at the end of the body.
fn read_body(mut body Body, mut buf []u8) !int {
	return body.read(mut buf) or {
		if err is io.Eof {
			return -1
		}
		return err
	}
}

// request returns the request for one attempt, after the client's
// before_sending hooks.
fn (c Client) request(ctx context.Context, method string, url string, body ?&Outgoing, watch &Watch) !&Request {
	mut header := c.header_values.clone()
	for key, value in tracing.carrier(ctx) {
		header.set(key, value)
	}
	if b := body {
		// A multipart form's type names its boundary, so nothing may
		// replace it.
		if b.content_type != ''
			&& (header.get('Content-Type') == '' || b.content_type.starts_with('multipart/')) {
			header.set('Content-Type', b.content_type)
		}
	}
	mut req := &Request{
		method:          method
		url:             url
		header:          header
		body:            body
		ctx:             ctx
		watch:           watch
		connect_timeout: c.connect_limit
	}
	for hook in c.before_hooks {
		hook(mut req)!
	}
	return req
}

// follow sends a request and the requests its redirects ask for, as Go's
// http.Client does.
fn (c Client) follow(mut transport RoundTripper, mut first Request, ctx context.Context) !&Incoming {
	mut via := []&Request{}
	mut req := unsafe { &first }
	mut include_body := true
	mut strip_sensitive := false
	mut redirect_method := ''
	mut last := &Incoming{}
	for {
		if via.len > 0 {
			location := last.header.get('Location')
			if location == '' {
				return last
			}
			next_url := resolve_reference(req.url, location) or {
				last.body.close()
				return error('failed to parse Location header ${quote(location)}: ${err.msg()}')
			}
			initial := via[0]
			mut next := &Request{
				method:          redirect_method
				url:             next_url
				header:          Header(map[string][]string{})
				ctx:             initial.ctx
				watch:           initial.watch
				connect_timeout: initial.connect_timeout
			}
			if include_body {
				next.body = initial.body
			}
			if !strip_sensitive && host_of(initial.url) != host_of(next_url) {
				if !domain_or_subdomain(hostname_of(next_url), hostname_of(initial.url)) {
					strip_sensitive = true
				}
			}
			for key, list in initial.header {
				sensitive := key in ['Authorization', 'Www-Authenticate', 'Cookie', 'Cookie2',
					'Proxy-Authorization', 'Proxy-Authenticate']
				if !(sensitive && strip_sensitive) {
					next.header[key] = list.clone()
				}
			}
			previous := via[via.len - 1]
			referer := referer_for(previous.url, next_url, next.header.get('Referer'))
			if referer != '' {
				next.header.set('Referer', referer)
			}
			mut refused := ?IError(none)
			if policy := c.redirect_policy {
				policy(next, via) or { refused = err }
			} else if via.len >= 10 {
				refused = error('stopped after 10 redirects')
			}
			if r := refused {
				if r is UseLastResponse {
					return last
				}
			}
			last.body.close()
			if r := refused {
				return r
			}
			req = next
		}
		via << req
		last = transport.round_trip(req)!
		method, should, keep_body := redirect_behavior(req.method, last.status, via[0])
		redirect_method = method
		if !should {
			return last
		}
		if !keep_body {
			include_body = false
		}
	}
	return last
}

fn redirect_behavior(method string, status int, initial &Request) (string, bool, bool) {
	match status {
		301, 302, 303 {
			return if method != 'GET' && method != 'HEAD' { 'GET' } else { method }, true, false
		}
		307, 308 {
			return method, true, true
		}
		else {
			return method, false, false
		}
	}
}

fn host_of(url string) string {
	return parse_target(url) or { return '' }.authority
}

fn hostname_of(url string) string {
	return parse_target(url) or { return '' }.hostname.to_lower()
}

fn domain_or_subdomain(sub string, parent string) bool {
	if sub == parent {
		return true
	}
	if sub.contains_any(':%') {
		return false
	}
	return sub.ends_with('.' + parent)
}

// referer_for returns the Referer of a redirect, as Go's client sets it:
// none from https to http, an explicit one, or the last URL without its
// credentials.
fn referer_for(last string, next string, explicit string) string {
	if last.starts_with('https://') && next.starts_with('http://') {
		return ''
	}
	if explicit != '' {
		return explicit
	}
	target := parse_target(last) or { return last }
	if target.userinfo != '' {
		return last.replace_once(target.userinfo + '@', '')
	}
	return last
}

// resolve_reference resolves a Location against the URL of the request
// that got it.
fn resolve_reference(base string, location string) !string {
	if location.starts_with('http://') || location.starts_with('https://') {
		return location
	}
	target := parse_target(base)!
	origin := '${target.scheme}://${target.authority}'
	if location.starts_with('//') {
		return '${target.scheme}:${location}'
	}
	if location.starts_with('/') {
		return origin + location
	}
	if location.starts_with('?') {
		path, _ := cut(target.path, '?')
		return origin + path + location
	}
	path, _ := cut(target.path, '?')
	dir := path.all_before_last('/')
	return origin + dir + '/' + location
}

// connection_error returns the error of an attempt that got no response.
fn connection_error(ctx context.Context, url string, err IError) IError {
	if err is NotFaked || err is InvalidError {
		return err
	}
	if err is StatusError || err is ConnectionError {
		return err
	}
	mut cx := ctx
	if cx.err() !is none {
		return ConnectionError{
			url:   redact(url)
			cause: context.cause(ctx)
		}
	}
	if err is Canceled {
		return ConnectionError{
			url:   redact(url)
			cause: err.cause
		}
	}
	if err is TimedOut {
		return ConnectionError{
			url:     redact(url)
			cause:   err
			timeout: true
		}
	}
	return ConnectionError{
		url:   redact(url)
		cause: err
	}
}

// log writes a debug line for an attempt.
fn (c Client) log(ctx context.Context, req &Request, status int, failure ?IError, started time.Time) {
	if isnil(c.logger) {
		return
	}
	elapsed := time.now() - started
	duration_ms := f64(elapsed.microseconds()) / 1000
	target := req.method + ' ' + redact(req.url)
	if f := failure {
		c.logger.debug(ctx, target + ' failed', log.err('error', f), log.float_attr('duration_ms',
			duration_ms))
		return
	}
	c.logger.debug(ctx, '${target} ${status}', log.int_attr('status', status), log.float_attr('duration_ms',
		duration_ms))
}

// StreamBody is a streamed response's body, which turns a stalled read
// into a ConnectionError.
@[heap]
struct StreamBody {
	url string
mut:
	inner Body
}

pub fn (mut b StreamBody) read(mut buf []u8) !int {
	return b.inner.read(mut buf) or {
		if err is TimedOut {
			return ConnectionError{
				url:     b.url
				cause:   err
				timeout: true
			}
		}
		if err is Canceled {
			return ConnectionError{
				url:   b.url
				cause: err.cause
			}
		}
		return err
	}
}

pub fn (mut b StreamBody) close() {
	b.inner.close()
}

const known_methods = ['GET', 'HEAD', 'POST', 'PUT', 'DELETE', 'CONNECT', 'OPTIONS', 'TRACE',
	'PATCH']

// start_span starts the span of one attempt, inside ctx's span, so each
// attempt sends its own traceparent.
fn start_span(ctx context.Context, method string, url string, attempt int) (context.Context, ?tracing.Span) {
	mut tracer := tracing.tracer_of(ctx) or { return ctx, none }
	target := parse_target(url) or { Target{} }
	known := method in known_methods
	mut attrs := [
		tracing.Attr{'http.request.method', if known { method } else { '_OTHER' }},
	]
	if !known {
		attrs << tracing.Attr{'http.request.method_original', method}
	}
	attrs << tracing.Attr{'url.full', span_url(url)}
	attrs << tracing.Attr{'server.address', target.hostname}
	attrs << tracing.Attr{'server.port', target.port.str()}
	if attempt > 1 {
		attrs << tracing.Attr{'http.request.resend_count', (attempt - 1).str()}
	}
	sctx, span := tracer.start(ctx, if known { method } else { 'HTTP' }, .client, time.now(),
		attrs)
	return sctx, span
}

// span_url returns a URL for a span's url.full: without credentials or a
// fragment, and each query value REDACTED, keeping the names.
fn span_url(url string) string {
	mut u := url.all_before('#')
	target := parse_target(u) or { return redact(u) }
	if target.userinfo != '' {
		u = u.replace_once(target.userinfo + '@', '')
	}
	path, query := cut(u, '?')
	if query == '' {
		return path
	}
	mut params := query.split('&')
	for i, param in params {
		if eq := param.index('=') {
			params[i] = param[..eq] + '=REDACTED'
		}
	}
	return path + '?' + params.join('&')
}

// end_span ends an attempt's span, with its status, failed by a 4xx or 5xx
// response or the error of an attempt that got none.
fn end_span(mut span ?tracing.Span, outcome Sent, failure ?IError) {
	mut s := span or { return }
	mut status := 0
	if res := outcome.response {
		status = res.status
	} else if st := outcome.stream {
		status = st.status
	} else if f := failure {
		if f is StatusError {
			status = f.response.status
		}
	}
	if status > 0 {
		s.set(tracing.Attr{'http.response.status_code', status.str()})
	}
	if status >= 400 {
		s.end(error('HTTP ${status}'))
		return
	}
	s.end(failure)
}
