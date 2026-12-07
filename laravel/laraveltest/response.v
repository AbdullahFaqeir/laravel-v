module laraveltest

import sync
import x.json2
import laravel.httpclient
import laravel.mime
import laravel.session
import laravel.urls

// The Go port's webtest.Response assertions: statuses, redirects, headers,
// downloads, errors, the body, cookies, the session and who is logged in.
// A failed assertion panics with what the response was, as the Go port's
// fail adds its summary.

// redirect_to returns the method and target of the redirect the client
// follows from this response, or none: a 301, 302 or 303 is followed with
// a GET (a HEAD stays a HEAD), a 307 or 308 only for a GET or HEAD, and
// only to the same host, over http or https.
fn (t TestResponse) redirect_to(method string) ?(string, string) {
	mut next := method
	match t.res.status {
		301, 302, 303 {
			if method != 'HEAD' {
				next = 'GET'
			}
		}
		307, 308 {
			if method != 'GET' && method != 'HEAD' {
				return none
			}
		}
		else {
			return none
		}
	}
	raw := t.header('Location')
	if raw == '' {
		return none
	}
	location := resolve_url(t.url, raw).all_before('#')
	scheme := location.all_before('://')
	if scheme !in ['http', 'https'] {
		return none
	}
	if url_host(location).to_lower() != url_host(t.url).to_lower() {
		return none
	}
	return next, location
}

// url_host is a whole URL's host.
fn url_host(url string) string {
	return url.all_after('://').all_before('/').all_before('?').all_before('#')
}

// resolve_url resolves a location against the URL of the request, as a
// browser resolves a redirect.
fn resolve_url(base string, location string) string {
	if location.contains('://') {
		return location
	}
	origin := base.all_before('://') + '://' + url_host(base)
	if location.starts_with('//') {
		return base.all_before('://') + ':' + location
	}
	if location.starts_with('/') {
		return origin + location
	}
	base_path := base.all_after('://')[url_host(base).len..].all_before('?').all_before('#')
	if location.starts_with('?') {
		return origin + base_path + location
	}
	if location.starts_with('#') || location == '' {
		return origin + base_path + base.all_after(base_path).all_before('#') + location
	}
	dir := if base_path.contains('/') { base_path.all_before_last('/') + '/' } else { '/' }
	return origin + clean_dots(dir + location)
}

// clean_dots removes the dot segments of a resolved path, as RFC 3986's
// remove_dot_segments.
fn clean_dots(path_and_query string) string {
	path := path_and_query.all_before('?')
	rest := path_and_query[path.len..]
	mut out := []string{}
	segments := path.split('/')
	for i, segment in segments {
		if segment == '.' {
			if i == segments.len - 1 {
				out << ''
			}
			continue
		}
		if segment == '..' {
			if out.len > 1 {
				out.pop()
			}
			if i == segments.len - 1 {
				out << ''
			}
			continue
		}
		out << segment
	}
	return out.join('/') + rest
}

// sent is the response to the request the test sent: the first redirect
// the client followed, or this response.
fn (t TestResponse) sent() TestResponse {
	if t.redirects.len > 0 {
		return t.redirects[0]
	}
	return t
}

// chain is the redirects the client followed and this response, in order.
fn (t TestResponse) chain() []TestResponse {
	mut all := t.redirects.clone()
	all << t
	return all
}

fn (t TestResponse) is_redirect() bool {
	return t.res.status >= 300 && t.res.status < 400
}

// fail panics with msg and what the response was: the redirects followed,
// its status and where it redirects, its body, its validation errors and
// the error it was rendered from.
fn (t TestResponse) fail(msg string) {
	if !isnil(t.client) && !isnil(t.client.failures) {
		mut failures := t.client.failures
		failures.add('${msg}\n${t.summary()}')
		return
	}
	panic('${t.method} ${t.target}: ${msg}\n${t.summary()}')
}

// AssertionFailures keeps the failures of a recording client's assertions.
@[heap]
struct AssertionFailures {
mut:
	mu   &sync.Mutex = sync.new_mutex()
	list []string
}

fn (mut f AssertionFailures) add(failure string) {
	f.mu.lock()
	f.list << failure
	f.mu.unlock()
}

fn (mut f AssertionFailures) all() []string {
	f.mu.lock()
	defer {
		f.mu.unlock()
	}
	return f.list.clone()
}

// recording returns a copy of c whose assertions keep their failures in
// the AssertionFailures it returns, instead of failing the test.
fn (c &Client) recording() (&Client, &AssertionFailures) {
	failures := &AssertionFailures{}
	return &Client{
		...*c
		failures: failures
	}, failures
}

fn (t TestResponse) summary() string {
	mut summary := ''
	for hop in t.redirects {
		summary += 'the client followed ${hop.res.status} ${httpclient.status_text(hop.res.status)} to ${hop.header('Location')}\n'
	}
	summary += 'the response is ${t.res.status} ${httpclient.status_text(t.res.status)}'
	location := t.header('Location')
	if location != '' {
		summary += ', redirecting to ${location}'
	}
	// A server error's page shows its cause, which the summary names
	// instead.
	cause := t.sent().res.cause()
	if t.res.body != '' && (cause == none || t.res.status < 500) {
		summary += '\nbody: ' + body_excerpt(t.res.body)
	}
	errs := t.validation_errors('')
	if errs.len > 0 {
		summary += '\nvalidation errors: ${errs}'
	}
	if err := cause {
		summary += '\nrendered from the error: ' + describe_error(err)
	}
	return summary
}

// body_excerpt shortens a body so a failure stays readable. A page starts
// at its <body>, past the styles in its head.
fn body_excerpt(body string) string {
	mut text := body
	if start := text.index('<body') {
		text = text[start..]
	}
	if text.len <= 600 {
		return text
	}
	return text[..600] + '…'
}

fn describe_error(err IError) string {
	return '${err.type_name()} "${err.msg()}"'
}

fn describe_errors(errs []IError) string {
	if errs.len == 0 {
		return 'no errors'
	}
	return errs.map(describe_error(it)).join(', ')
}

// Statuses.

// assert_status fails unless the response's status is code. A redirect
// the client followed fails with a hint: check it with assert_redirect,
// or send the request with client.without_redirects().
pub fn (t TestResponse) assert_status(code int) TestResponse {
	if t.res.status == code {
		return t
	}
	if code >= 300 && code < 400 && t.redirects.len > 0 {
		t.fail('want status ${code} ${httpclient.status_text(code)}, but the client followed the redirect: check it with assert_redirect, or send the request with client.without_redirects()')
		return t
	}
	t.fail('want status ${code} ${httpclient.status_text(code)}')
	return t
}

pub fn (t TestResponse) assert_ok() TestResponse {
	return t.assert_status(200)
}

pub fn (t TestResponse) assert_created() TestResponse {
	return t.assert_status(201)
}

pub fn (t TestResponse) assert_accepted() TestResponse {
	return t.assert_status(202)
}

// assert_no_content checks for a 204 No Content with an empty body.
pub fn (t TestResponse) assert_no_content() TestResponse {
	if t.res.status != 204 || t.res.body != '' {
		t.fail('want status 204 No Content with an empty body')
	}
	return t
}

pub fn (t TestResponse) assert_moved_permanently() TestResponse {
	return t.assert_status(301)
}

pub fn (t TestResponse) assert_found() TestResponse {
	return t.assert_status(302)
}

pub fn (t TestResponse) assert_not_modified() TestResponse {
	return t.assert_status(304)
}

pub fn (t TestResponse) assert_temporary_redirect() TestResponse {
	return t.assert_status(307)
}

pub fn (t TestResponse) assert_permanent_redirect() TestResponse {
	return t.assert_status(308)
}

pub fn (t TestResponse) assert_bad_request() TestResponse {
	return t.assert_status(400)
}

pub fn (t TestResponse) assert_unauthorized() TestResponse {
	return t.assert_status(401)
}

pub fn (t TestResponse) assert_payment_required() TestResponse {
	return t.assert_status(402)
}

pub fn (t TestResponse) assert_forbidden() TestResponse {
	return t.assert_status(403)
}

pub fn (t TestResponse) assert_not_found() TestResponse {
	return t.assert_status(404)
}

pub fn (t TestResponse) assert_method_not_allowed() TestResponse {
	return t.assert_status(405)
}

pub fn (t TestResponse) assert_not_acceptable() TestResponse {
	return t.assert_status(406)
}

pub fn (t TestResponse) assert_request_timeout() TestResponse {
	return t.assert_status(408)
}

pub fn (t TestResponse) assert_conflict() TestResponse {
	return t.assert_status(409)
}

pub fn (t TestResponse) assert_gone() TestResponse {
	return t.assert_status(410)
}

pub fn (t TestResponse) assert_unsupported_media_type() TestResponse {
	return t.assert_status(415)
}

pub fn (t TestResponse) assert_unprocessable() TestResponse {
	return t.assert_status(422)
}

pub fn (t TestResponse) assert_failed_dependency() TestResponse {
	return t.assert_status(424)
}

pub fn (t TestResponse) assert_too_many_requests() TestResponse {
	return t.assert_status(429)
}

pub fn (t TestResponse) assert_internal_server_error() TestResponse {
	return t.assert_status(500)
}

pub fn (t TestResponse) assert_service_unavailable() TestResponse {
	return t.assert_status(503)
}

// assert_successful fails unless the status is 2xx.
pub fn (t TestResponse) assert_successful() TestResponse {
	return t.assert_status_class(2, 'a successful status, 2xx')
}

// assert_client_error fails unless the status is 4xx.
pub fn (t TestResponse) assert_client_error() TestResponse {
	return t.assert_status_class(4, 'a client error, 4xx')
}

// assert_server_error fails unless the status is 5xx.
pub fn (t TestResponse) assert_server_error() TestResponse {
	return t.assert_status_class(5, 'a server error, 5xx')
}

fn (t TestResponse) assert_status_class(class int, want string) TestResponse {
	if t.res.status / 100 != class {
		t.fail('want ${want}')
	}
	return t
}

// Redirects. They check the response to the request the test sent; the
// assertions chained after them check the page the client reached.

// assert_redirect fails unless the request redirected to location: a path
// such as /dashboard matches a redirect to it on any host, or a whole URL.
pub fn (t TestResponse) assert_redirect(location string) TestResponse {
	if location == '' {
		t.fail("assert_redirect needs the location to expect: for a location you can't predict, such as one with a generated ID, use assert_redirect_contains with the part you can, or assert_redirect_to_route")
		return t
	}
	sent := t.sent()
	got := sent.header('Location')
	if !sent.is_redirect() || (got != location && path_of(got) != location) {
		t.fail('want a redirect to ${location}')
	}
	return t
}

// path_of returns a location without its scheme and host, as the Go port's
// test client compares redirects: http://localhost/login is /login.
fn path_of(location string) string {
	scheme_end := location.index('://') or { return location }
	rest := location[scheme_end + 3..]
	slash := rest.index_any('/?#')
	if slash < 0 {
		return '/'
	}
	path := rest[slash..]
	return if path.starts_with('/') { path } else { '/' + path }
}

// assert_redirect_contains fails unless the request redirected to a
// location that contains text, such as a query parameter.
pub fn (t TestResponse) assert_redirect_contains(text string) TestResponse {
	sent := t.sent()
	if !sent.is_redirect() || !sent.header('Location').contains(text) {
		t.fail('want a redirect to a location that contains "${text}"')
	}
	return t
}

// assert_redirect_to_route fails unless the request redirected to the URL
// of the named route with params:
//
//	client.post('/posts', form).assert_redirect_to_route('posts.show', {'post': '1'})
pub fn (t TestResponse) assert_redirect_to_route(name string, params urls.Params) TestResponse {
	want := t.route_url(name, params) or { return t }
	if !t.redirects_to(want) {
		t.fail('want a redirect to ${want}, the route "${name}"')
	}
	return t
}

// assert_redirect_to_signed_route fails unless the request redirected to
// a valid, unexpired signed URL of the named route with params.
pub fn (t TestResponse) assert_redirect_to_signed_route(name string, params urls.Params) TestResponse {
	want := t.route_url(name, params) or { return t }
	sent := t.sent()
	location := resolve_url(sent.url, sent.header('Location'))
	if !sent.is_redirect() {
		t.fail('want a redirect to a signed URL of the route "${name}"')
		return t
	}
	path := location.all_after('://')[url_host(location).len..]
	raw_path := path.all_before('?')
	raw_query := if path.contains('?') { path.all_after('?') } else { '' }
	mut req := sent.request
	urls.verify(&req, raw_path, raw_query) or {
		t.fail('want a redirect to a signed URL of the route "${name}", but its signature fails: ${err.msg()}')
		return t
	}
	kept := raw_query.split('&').filter(it != '' && it.all_before('=') !in ['expires', 'signature'])
	unsigned := location.all_before('?') + if kept.len > 0 { '?' + kept.join('&') } else { '' }
	if unsigned != resolve_url(sent.url, want) {
		t.fail('want a redirect to a signed URL of ${want}, the route "${name}"')
	}
	return t
}

fn (t TestResponse) route_url(name string, params urls.Params) ?string {
	sent := t.sent()
	mut req := sent.request
	return urls.route(&req, name, params) or {
		t.fail("the URL of the route \"${name}\" can't be built: ${err.msg()}")
		return none
	}
}

// assert_redirect_back fails unless the request redirected back to its
// Referer, as web.back does. Send it from the page with client.from:
//
//	client.from('/profile/edit').post('/profile', form).assert_redirect_back()
pub fn (t TestResponse) assert_redirect_back() TestResponse {
	from := t.sent().referer
	if from == '' {
		t.fail("the request didn't say which page it came from: send it from the page, as in client.from('/profile/edit').post('/profile', form)")
	} else if !t.redirects_to(from) {
		t.fail('want a redirect back to ${from}')
	}
	return t
}

// assert_redirect_back_with_errors is assert_redirect_back and
// assert_invalid for fields.
pub fn (t TestResponse) assert_redirect_back_with_errors(fields ...string) TestResponse {
	return t.assert_redirect_back().assert_invalid(...fields)
}

// assert_redirect_back_without_errors is assert_redirect_back and
// assert_valid.
pub fn (t TestResponse) assert_redirect_back_without_errors() TestResponse {
	return t.assert_redirect_back().assert_valid()
}

// redirects_to reports whether the request the test sent redirected to
// location, both resolved against its URL.
fn (t TestResponse) redirects_to(location string) bool {
	sent := t.sent()
	return sent.is_redirect()
		&& resolve_url(sent.url, sent.header('Location')) == resolve_url(sent.url, location)
}

// Validation.

// validation_errors returns a response's validation errors by field: a
// 422's JSON errors, or the errors a redirect flashed to a bag of its
// session.
fn (t TestResponse) validation_errors(bag string) map[string][]string {
	mut out := map[string][]string{}
	if t.res.status == 422 {
		data := json2.decode[json2.Any](t.res.body) or { return out }
		errs := data.as_map()['errors'] or { return out }
		for field, list in errs.as_map() {
			out[field] = list.as_array().map(it.str())
		}
		return out
	}
	sent := t.sent()
	if sent.is_redirect() && sent.request.has_session() {
		mut req := sent.request
		mut s := req.session()
		for e in s.errors(bag) {
			out[e.field] = e.messages
		}
	}
	return out
}

// assert_valid fails when validation reported errors in the default bag,
// or, with fields, for any of them.
pub fn (t TestResponse) assert_valid(fields ...string) TestResponse {
	return t.assert_valid_in('', ...fields)
}

// assert_valid_in is assert_valid for a named bag.
pub fn (t TestResponse) assert_valid_in(bag string, fields ...string) TestResponse {
	errs := t.validation_errors(bag)
	invalid := fields.filter((errs[it] or { []string{} }).len > 0)
	if t.res.status == 422 && errs.len == 0 {
		t.fail('validation failed with a 422 that has no JSON errors')
	} else if fields.len == 0 && errs.len > 0 {
		t.fail('want validation to pass')
	} else if invalid.len > 0 {
		t.fail('validation has errors for ${invalid}')
	}
	return t
}

// Headers and downloads.

pub fn (t TestResponse) assert_header(name string, value string) TestResponse {
	got := t.header(name)
	if got != value {
		t.fail('header ${name} is "${got}", want "${value}"')
	}
	return t
}

// assert_header_missing fails if the response has the header.
pub fn (t TestResponse) assert_header_missing(name string) TestResponse {
	values := t.res.header.custom_values(name)
	if values.len > 0 {
		t.fail('header ${name} is ${values}, want it missing')
	}
	return t
}

// assert_header_present fails unless the response has the header, with
// any value.
pub fn (t TestResponse) assert_header_present(name string) TestResponse {
	if t.res.header.custom_values(name).len == 0 {
		t.fail('want the header ${name}')
	}
	return t
}

// assert_header_contains fails unless the header's value contains text,
// such as charset=utf-8 in Content-Type.
pub fn (t TestResponse) assert_header_contains(name string, text string) TestResponse {
	got := t.header(name)
	if !got.contains(text) {
		t.fail('header ${name} is "${got}", want it to contain "${text}"')
	}
	return t
}

// assert_download fails unless the response sends a file attachment named
// name, by its Content-Disposition.
pub fn (t TestResponse) assert_download(name string) TestResponse {
	disposition := t.header('Content-Disposition')
	if disposition == '' {
		t.fail('want a download of "${name}", but the response has no Content-Disposition header')
		return t
	}
	kind, params := mime.parse_media_type(disposition) or {
		t.fail('want a download of "${name}", but the Content-Disposition is "${disposition}"')
		return t
	}
	if kind != 'attachment' {
		t.fail('want a download of "${name}", but the Content-Disposition is "${disposition}"')
	} else if (params['filename'] or { '' }) != name {
		t.fail('want a download of "${name}", but it downloads "${params['filename'] or { '' }}"')
	}
	return t
}

// Errors.

// Unwrapping is an error that wraps another.
interface Unwrapping {
	unwrap() IError
}

// errors_of is err and the errors it wraps, outermost first.
fn errors_of(err IError) []IError {
	mut all := []IError{}
	mut current := err
	for _ in 0 .. 32 {
		all << current
		if current is Unwrapping {
			current = current.unwrap()
			continue
		}
		break
	}
	return all
}

// matches_error reports whether err or an error it wraps is target: of
// its type with its message, as errors.Is finds a sentinel.
fn matches_error(err IError, target IError) bool {
	return errors_of(err).any(it.type_name() == target.type_name() && it.msg() == target.msg())
}

// assert_error fails unless the response, or a redirect followed to reach
// it, was rendered from an error that is target or wraps it:
//
//	client.post('/checkout', form).assert_status(402).assert_error(billing.card_declined)
pub fn (t TestResponse) assert_error(target IError) TestResponse {
	for hop in t.chain() {
		if cause := hop.res.cause() {
			if matches_error(cause, target) {
				return t
			}
		}
	}
	t.fail('the response was rendered from ${t.sent_cause()}, want ${describe_error(target)}')
	return t
}

fn (t TestResponse) sent_cause() string {
	cause := t.sent().res.cause() or { return 'no error' }
	return describe_error(cause)
}

// assert_error_where fails unless the response, or a redirect followed to
// reach it, was rendered from an error of type E, or one wrapping it, for
// which check holds:
//
//	res.assert_error_where(fn (err billing.DeclinedError) bool { return err.reason == 'insufficient funds' })
pub fn (t TestResponse) assert_error_where[E](check fn (E) bool) TestResponse {
	mut found := []E{}
	for hop in t.chain() {
		if cause := hop.res.cause() {
			for err in errors_of(cause) {
				if err is E {
					found << err
				}
			}
		}
	}
	if found.len == 0 {
		t.fail('the response was rendered from ${t.sent_cause()}, want a ${typeof[E]().name}')
	} else if !found.any(check(it)) {
		t.fail('the response was rendered from ${describe_error(IError(found[0]))}, which fails the check')
	}
	return t
}

// reported_errors are the errors the request, and the redirects the
// client followed, reported, in order.
fn (t TestResponse) reported_errors() []IError {
	mut all := []IError{}
	for hop in t.chain() {
		all << hop.reported
	}
	return all
}

// assert_reported fails unless the request, or a redirect followed to
// reach it, reported target or an error that wraps it, such as a server
// error or one passed to web.report.
pub fn (t TestResponse) assert_reported(target IError) TestResponse {
	reported := t.reported_errors()
	if !reported.any(matches_error(it, target)) {
		t.fail('the request reported ${describe_errors(reported)}, want ${describe_error(target)} among them')
	}
	return t
}

// assert_reported_where fails unless the request, or a redirect followed
// to reach it, reported an error of type E, or one wrapping it, for which
// check holds.
pub fn (t TestResponse) assert_reported_where[E](check fn (E) bool) TestResponse {
	mut found := []E{}
	for reported in t.reported_errors() {
		for err in errors_of(reported) {
			if err is E {
				found << err
			}
		}
	}
	if found.len == 0 {
		t.fail('the request reported ${describe_errors(t.reported_errors())}, want a reported ${typeof[E]().name}')
	} else if !found.any(check(it)) {
		t.fail('the request reported ${describe_error(IError(found[0]))}, which fails the check')
	}
	return t
}

// assert_not_reported fails if the request, or a redirect followed to
// reach it, reported target or an error that wraps it. Other errors may be
// reported.
pub fn (t TestResponse) assert_not_reported(target IError) TestResponse {
	for err in t.reported_errors() {
		if matches_error(err, target) {
			t.fail('the request reported ${describe_error(err)}, want no ${describe_error(target)}')
			break
		}
	}
	return t
}

// assert_nothing_reported fails if the request, or a redirect followed to
// reach it, reported any error.
pub fn (t TestResponse) assert_nothing_reported() TestResponse {
	reported := t.reported_errors()
	if reported.len > 0 {
		t.fail('the request reported ${describe_errors(reported)}, want none')
	}
	return t
}

// The body.

// escape_html escapes text as the template engine and Go's html/template
// do in a page's text and quoted attributes.
fn escape_html(text string) string {
	return text.replace_each(['&', '&amp;', '"', '&#34;', "'", '&#39;', '+', '&#43;', '<', '&lt;',
		'>', '&gt;'])
}

// sees reports whether the body has text, as written or HTML-escaped.
fn (t TestResponse) sees(text string) bool {
	return t.res.body.contains(text) || t.res.body.contains(escape_html(text))
		|| t.res.body.contains(escape_minijinja(text))
}

// escape_minijinja escapes text as the template engine's html escaping
// does, which writes &quot; and &#x27;.
fn escape_minijinja(text string) string {
	return text.replace_each(['&', '&amp;', '"', '&quot;', "'", '&#x27;', '<', '&lt;', '>', '&gt;'])
}

// assert_see fails unless the body has text, as written or HTML-escaped,
// so O'Brien matches an escaped page.
pub fn (t TestResponse) assert_see(text string) TestResponse {
	if !t.sees(text) {
		t.fail("body doesn't contain \"${text}\"")
	}
	return t
}

// assert_dont_see fails if the body has text, as written or HTML-escaped.
pub fn (t TestResponse) assert_dont_see(text string) TestResponse {
	if t.sees(text) {
		t.fail('body contains "${text}"')
	}
	return t
}

// assert_see_in_order fails unless the body has each of texts in order,
// each as written or HTML-escaped.
pub fn (t TestResponse) assert_see_in_order(texts ...string) TestResponse {
	mut rest := t.res.body
	for text in texts {
		mut end := -1
		for form in [text, escape_html(text), escape_minijinja(text)] {
			if at := rest.index(form) {
				if end < 0 || at + form.len < end {
					end = at + form.len
				}
			}
		}
		if end < 0 {
			t.fail("body doesn't contain ${texts} in order: \"${text}\" isn't after those before it")
			return t
		}
		rest = rest[end..]
	}
	return t
}

// assert_see_html fails unless the body has markup as written, without
// escaping it.
pub fn (t TestResponse) assert_see_html(markup string) TestResponse {
	if !t.res.body.contains(markup) {
		t.fail("body doesn't contain \"${markup}\"")
	}
	return t
}

// assert_dont_see_html fails if the body has markup as written.
pub fn (t TestResponse) assert_dont_see_html(markup string) TestResponse {
	if t.res.body.contains(markup) {
		t.fail('body contains "${markup}"')
	}
	return t
}

// The session, read after the request the test sent finished, with the
// data it flashed for the next one.

fn (t TestResponse) session() ?&session.Session {
	sent := t.sent()
	if !sent.request.has_session() {
		t.fail('the request had no session: its route needs the StartSession middleware')
		return none
	}
	mut req := sent.request
	return req.session()
}

fn as_json[T](value T) json2.Any {
	return json2.decode[json2.Any](json2.encode(value)) or { json2.Any(json2.null) }
}

// assert_session_has fails unless the session holds want at key, as JSON
// compares them.
pub fn (t TestResponse) assert_session_has[T](key string, want T) TestResponse {
	mut s := t.session() or { return t }
	if !s.exists(key) {
		t.fail('the session has nothing at "${key}"; it holds ${canonical(json2.Any(s.all()))}')
		return t
	}
	got := s.get(key) or { json2.Any(json2.null) }
	expected := as_json(want)
	if canonical(got) != canonical(expected) {
		t.fail('the session value at "${key}" is ${canonical(got)}, want ${canonical(expected)}')
	}
	return t
}

// assert_session_missing fails if the session holds anything at key.
pub fn (t TestResponse) assert_session_missing(key string) TestResponse {
	mut s := t.session() or { return t }
	if s.exists(key) {
		got := s.get(key) or { json2.Any(json2.null) }
		t.fail('the session has ${canonical(got)} at "${key}", want nothing')
	}
	return t
}

// assert_session_present fails unless the session holds a value that
// isn't null at key.
pub fn (t TestResponse) assert_session_present(key string) TestResponse {
	mut s := t.session() or { return t }
	got := s.get(key) or { json2.Any(json2.null) }
	if got is json2.Null {
		t.fail('the session has nothing at "${key}"; it holds ${canonical(json2.Any(s.all()))}')
	}
	return t
}

// assert_session_where fails unless the session value at key reads as a T,
// as the next request would read it, and check holds for it:
//
//	res.assert_session_where[[]int]('cart.items', fn (items []int) bool { return 7 in items })
pub fn (t TestResponse) assert_session_where[T](key string, check fn (T) bool) TestResponse {
	mut s := t.session() or { return t }
	if !s.exists(key) {
		t.fail('the session has nothing at "${key}"; it holds ${canonical(json2.Any(s.all()))}')
		return t
	}
	got := s.get(key) or { json2.Any(json2.null) }
	value := json2.decode[T](json2.encode(got)) or {
		t.fail("the session value at \"${key}\" is ${canonical(got)}, which isn't a ${typeof[T]().name}")
		return t
	}
	if !check(value) {
		t.fail('the session value at "${key}" is ${canonical(got)}, which fails the check')
	}
	return t
}

// assert_session_has_input fails unless the request flashed old input at
// the dot path key equal to want, as after a failed validation:
//
//	client.post('/sign-up', form).
//		assert_session_has_input('email', 'taylor@laravel.com').
//		assert_session_missing_input('password')
pub fn (t TestResponse) assert_session_has_input[T](key string, want T) TestResponse {
	mut s := t.session() or { return t }
	got := s.old_input(key) or {
		t.fail('the request flashed no old input at "${key}"')
		return t
	}
	expected := as_json(want)
	if canonical(got) != canonical(expected) {
		t.fail('the old input at "${key}" is ${canonical(got)}, want ${canonical(expected)}')
	}
	return t
}

// assert_session_missing_input fails if the request flashed old input at
// the dot path key, such as a password.
pub fn (t TestResponse) assert_session_missing_input(key string) TestResponse {
	mut s := t.session() or { return t }
	if got := s.old_input(key) {
		t.fail('the request flashed ${canonical(got)} as old input at "${key}", want nothing')
	}
	return t
}

// Who is logged in to the session after the request the test sent.

fn (t TestResponse) logged_in() ?string {
	mut s := t.session()?
	return session.value[string](mut s, session.user_id_key) or { '' }
}

// assert_authenticated fails unless a user is logged in to the session,
// as after a login form. acting_as doesn't write to the session, so its
// requests pass only when the handler logs a user in.
pub fn (t TestResponse) assert_authenticated() TestResponse {
	if id := t.logged_in() {
		if id == '' {
			t.fail('want a user logged in to the session, but none is')
		}
	}
	return t
}

// assert_authenticated_as fails unless user is logged in to the session,
// by its id field:
//
//	client.post('/login', form).assert_authenticated_as(user)
pub fn (t TestResponse) assert_authenticated_as[U](user U) TestResponse {
	mut want := ''
	mut has_id := false
	$for f in U.fields {
		if f.name == 'id' {
			v := user.$(f.name)
			want = '${v}'
			has_id = true
		}
	}
	if !has_id {
		panic('laraveltest: assert_authenticated_as reads the user\'s id field, but ${typeof[U]().name} has none')
	}
	if id := t.logged_in() {
		if id == '' {
			t.fail('want the user with ID ${want} logged in to the session, but no user is')
		} else if id != want {
			t.fail('want the user with ID ${want} logged in to the session, but the user with ID ${id} is')
		}
	}
	return t
}

// assert_guest fails if a user is logged in to the session, as after a
// logout or a failed login.
pub fn (t TestResponse) assert_guest() TestResponse {
	if id := t.logged_in() {
		if id != '' {
			t.fail('want no user logged in to the session, but the user with ID ${id} is')
		}
	}
	return t
}

// The client's builders, beside with_header and with_cookie.

// from returns a copy of c whose requests say they came from page (a path
// or a whole URL), for assert_redirect_back.
pub fn (c &Client) from(page string) &Client {
	return c.with_header('Referer', page)
}

// with_ip returns a copy of c whose requests come from ip instead of
// 127.0.0.1: a load balancer's, to test trusted proxies, or a client's,
// to test r.ip:
//
//	client.with_ip('10.0.0.1').with_header('X-Forwarded-For', '203.0.113.7').get('/')
pub fn (c &Client) with_ip(ip string) &Client {
	return &Client{
		...*c
		ip: ip
	}
}

// without_redirects returns a copy of c that returns redirects as they
// are, without following them.
pub fn (c &Client) without_redirects() &Client {
	return &Client{
		...*c
		stay: true
	}
}

// put_json sends data as JSON in a PUT, accepting JSON.
pub fn (c &Client) put_json[T](target string, data T) TestResponse {
	return c.send_json('PUT', target, json2.encode(data))
}

// patch_json sends data as JSON in a PATCH, accepting JSON.
pub fn (c &Client) patch_json[T](target string, data T) TestResponse {
	return c.send_json('PATCH', target, json2.encode(data))
}

// delete_json sends a DELETE that accepts JSON; with data, it sends it as
// JSON too.
pub fn (c &Client) delete_json[T](target string, data ?T) TestResponse {
	if value := data {
		return c.send_json('DELETE', target, json2.encode(value))
	}
	return c.request('DELETE', target, headers: {
		'Accept': 'application/json'
	})
}

fn (c &Client) send_json(method string, target string, body string) TestResponse {
	return c.request(method, target,
		headers: {
			'Content-Type': 'application/json'
			'Accept':       'application/json'
		}
		body:    body
	)
}

// post_body sends body as it is, with its content type, in a POST.
pub fn (c &Client) post_body(target string, content_type string, body []u8) TestResponse {
	return c.send_body('POST', target, content_type, body)
}

// put_body sends body as it is, with its content type, in a PUT.
pub fn (c &Client) put_body(target string, content_type string, body []u8) TestResponse {
	return c.send_body('PUT', target, content_type, body)
}

// patch_body sends body as it is, with its content type, in a PATCH.
pub fn (c &Client) patch_body(target string, content_type string, body []u8) TestResponse {
	return c.send_body('PATCH', target, content_type, body)
}

fn (c &Client) send_body(method string, target string, content_type string, body []u8) TestResponse {
	return c.request(method, target,
		headers: {
			'Content-Type': content_type
		}
		body:    body.bytestr()
	)
}

// json decodes the body as a T, failing the test when it isn't one.
pub fn (t TestResponse) json[T]() T {
	return json2.decode[T](t.res.body) or {
		t.fail("the body isn't JSON for a ${typeof[T]().name}: ${err.msg()}")
		panic('unreachable')
	}
}
