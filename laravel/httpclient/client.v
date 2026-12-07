// Module httpclient sends outgoing HTTP requests to other services, such
// as GitHub or a payment provider, and lets tests fake them. It ports the
// Go port's httpclient package.
//
// Call a verb such as get directly, or set options such as token,
// accept_json and ensure_successful first. A request goes through the
// client of the application its ctx carries, so a handler passes r, and
// jobs, listeners and commands pass their ctx:
//
//	res := httpclient.get(r, 'https://api.github.com/users/taylorotwell')!
//	res := httpclient.token(token).accept_json().ensure_successful().get(ctx, 'https://api.github.com/user')!
//
// Every option returns a new client, so a configured client can be kept as
// a template for an API and shared between threads. stream and events read
// a response as it arrives, such as server-sent events. httpclienttest
// fakes requests in tests.
module httpclient

import context
import encoding.base64
import sync
import time
import laravel.jsontext
import laravel.log
import laravel.tracing

// Change is an option a module function set, which a request applies to
// the client of the application its ctx carries.
type Change = fn (mut c Client)

// BeforeSending is a hook that sees each attempt's request before it's
// sent, such as to add a header or sign it. An error fails the request
// at once.
pub type BeforeSending = fn (mut req Request) !

// AfterResponse is a hook that sees every response, of every attempt.
pub type AfterResponse = fn (res &Response)

// RedirectPolicy decides whether a redirect is followed, as Go's
// CheckRedirect does: req is the next request, and via the ones made so
// far. Return use_last_response to stop at the redirect itself, or another
// error to fail.
pub type RedirectPolicy = fn (req &Request, via []&Request) !

// RetryWhen decides whether a failed attempt is tried again; attempt
// counts from 1.
pub type RetryWhen = fn (err IError, attempt int) bool

// UseLastResponse is what a RedirectPolicy returns to get the redirect
// itself as the response, as Go's http.ErrUseLastResponse.
pub struct UseLastResponse {
	Error
}

pub fn (e UseLastResponse) msg() string {
	return 'net/http: use last response'
}

// use_last_response is the error a RedirectPolicy returns to stop at the
// redirect.
pub const use_last_response = UseLastResponse{}

// Client configures and sends outgoing requests. The module's functions,
// such as base_url and get, start one that takes the client of the
// application ctx carries.
//
// Each option returns a new client, so a configured one can be kept and
// shared:
//
//	github := httpclient.base_url('https://api.github.com').token(token).accept_json()
//	user := github.get(ctx, '/user')!
//
// By default a request waits up to 30 seconds for its whole response, up
// to 10 seconds to connect, and follows up to 10 redirects.
pub struct Client {
mut:
	// app is true for a client that a module function started, which
	// holds only its changes, for a request to apply to its
	// application's client.
	app     bool
	changes []Change
	logger  &log.Logger = unsafe { nil }
	// base_path is where relative files are read from.
	base_path string
	// fakes holds the fake a test installs, shared by the clients made
	// from this one, so it answers them all.
	fakes            &FakeSlot = unsafe { nil }
	custom_transport ?RoundTripper
	pool             &Pool = unsafe { nil }
	redirect_policy  ?RedirectPolicy
	attempt_limit    time.Duration
	total_limit      time.Duration
	before_hooks     []BeforeSending
	after_hooks      []AfterResponse
	connect_limit    time.Duration

	base            string
	header_values   Header
	query_values    Values
	params          map[string]string
	payload         Payload
	attachments     []AttachedFile
	retries         Retry
	retry_filter    ?RetryWhen
	ensures_success bool
	// err is the first invalid option, which every request fails with.
	err ?IError
}

// Options are what new builds a client from.
@[params]
pub struct Options {
pub:
	// base_path is the directory relative files for body_file and
	// attach_file are read from; empty is the working directory.
	base_path string
	// logger takes a debug line for each attempt; nil is the default
	// logger.
	logger &log.Logger = unsafe { nil }
	// user_agent is the User-Agent of a request that sets none; empty is
	// Laravel-V.
	user_agent string
}

// Fake answers a client's requests in tests, in place of the network, as
// httpclienttest's does.
pub interface Fake {
	// transport returns a transport that answers faked requests and
	// sends the rest through next.
	transport(next RoundTripper) RoundTripper
}

// FakeSlot holds the fake installed on a client and the clients made from
// it.
@[heap]
pub struct FakeSlot {
mut:
	mu   &sync.Mutex = sync.new_mutex()
	fake ?Fake
}

fn (s &FakeSlot) get() ?Fake {
	mut slot := unsafe { s }
	slot.mu.lock()
	defer {
		slot.mu.unlock()
	}
	return slot.fake
}

// NotFaked is the error of a request that no fake answers: a stray
// request a fake prevents, or one a sequence has no answer left for.
// Retries don't retry it.
pub struct NotFaked {
	Error
pub:
	detail string
}

pub fn (e NotFaked) msg() string {
	if e.detail == '' {
		return 'httpclient: no fake answers the request'
	}
	return 'httpclient: no fake answers the request: ${e.detail}'
}

// new makes a client with the default timeouts: 30 seconds for the whole
// response, and 10 seconds to connect.
pub fn new(opts Options) Client {
	mut header := Header(map[string][]string{})
	header.set('User-Agent', if opts.user_agent == '' { 'Laravel-V' } else { opts.user_agent })
	return Client{
		logger:          if isnil(opts.logger) { log.default_logger() } else { opts.logger }
		base_path:       opts.base_path
		fakes:         &FakeSlot{}
		pool:          new_pool()
		connect_limit: 10 * time.second
		attempt_limit: 30 * time.second
		header_values: header
	}
}

// fake makes f answer the requests of this client and the clients made
// from it. It returns false, and changes nothing, when a fake is there
// already.
pub fn (c Client) fake(f Fake) bool {
	mut slot := c.fakes
	slot.mu.lock()
	defer {
		slot.mu.unlock()
	}
	if _ := slot.fake {
		return false
	}
	slot.fake = f
	return true
}

// with returns a copy of c changed by change, sharing no list or map with
// c.
fn (c Client) with(change Change) Client {
	if c.app {
		mut changes := c.changes.clone()
		changes << change
		return Client{
			app:     true
			changes: changes
		}
	}
	mut next := Client{
		...c
		header_values: c.header_values.clone()
		query_values:  clone_values(c.query_values)
		params:        c.params.clone()
		before_hooks:  c.before_hooks.clone()
		after_hooks:   c.after_hooks.clone()
		attachments:   c.attachments.clone()
	}
	change(mut next)
	return next
}

// invalid returns a copy of c whose requests fail with err, unless an
// option before it was invalid already.
fn (c Client) invalid(err IError) Client {
	return c.with(fn [err] (mut c Client) {
		if c.err == none {
			c.err = err
		}
	})
}

// base_url returns a client that resolves relative URLs against base:
// with https://api.example.com/v1, get(ctx, '/users') requests
// https://api.example.com/v1/users. A query string on base comes before
// the request URL's. A URL starting with http:// or https:// is used as
// it is.
pub fn (c Client) base_url(base string) Client {
	return c.with(fn [base] (mut c Client) {
		c.base = base
	})
}

// header returns a client that sets the header called name to value. A
// name that isn't an HTTP token, or a value with control characters,
// fails the request.
pub fn (c Client) header(name string, value string) Client {
	if !valid_header_name(name) {
		return c.invalid(error("httpclient: ${quote(name)} isn't a valid header name"))
	}
	for r in value.runes() {
		if (r < ` ` && r != `\t`) || r == 0x7f {
			return c.invalid(error("httpclient: the ${name} header's value isn't valid"))
		}
	}
	return c.with(fn [name, value] (mut c Client) {
		c.header_values.set(name, value)
	})
}

// headers returns a client that sets each header given.
pub fn (c Client) headers(headers map[string]string) Client {
	mut names := headers.keys()
	names.sort()
	mut next := c
	for name in names {
		next = next.header(name, headers[name] or { '' })
	}
	return next
}

// accept returns a client that sets the Accept header.
pub fn (c Client) accept(content_type string) Client {
	return c.header('Accept', content_type)
}

// accept_json returns a client that accepts application/json.
pub fn (c Client) accept_json() Client {
	return c.accept('application/json')
}

// token returns a client that sends a bearer token in the Authorization
// header.
pub fn (c Client) token(token string) Client {
	return c.header('Authorization', 'Bearer ' + token)
}

// basic_auth returns a client that authenticates with HTTP Basic
// authentication.
pub fn (c Client) basic_auth(username string, password string) Client {
	return c.header('Authorization', 'Basic ' + base64.encode_str(username + ':' + password))
}

// user_agent returns a client that sets the User-Agent header.
pub fn (c Client) user_agent(user_agent string) Client {
	return c.header('User-Agent', user_agent)
}

// query returns a client that adds values to each request's query
// string, after the parameters already in the URL. Calls add up.
pub fn (c Client) query(values Values) Client {
	added := clone_values(values)
	return c.with(fn [added] (mut c Client) {
		for key, list in added {
			mut all := c.query_values[key] or { []string{} }
			all << list
			c.query_values[key] = all
		}
	})
}

fn clone_values(v Values) Values {
	mut out := Values(map[string][]string{})
	for key, list in v {
		out[key] = list.clone()
	}
	return out
}

// query_param returns a client that adds one query parameter to each
// request's query string, as query does:
//
//	httpclient.query_param('page', '2').query_param('per_page', '50').get(r, url)!
pub fn (c Client) query_param(key string, value string) Client {
	return c.query(values({
		key: value
	}))
}

// url_parameters returns a client that fills {name} placeholders in the
// request URL, from names and values in turn:
//
//	httpclient.url_parameters('owner', owner, 'repo', repo).get(ctx, 'https://api.github.com/repos/{owner}/{repo}')!
//
// A {name} value fills one path segment, escaped, and can't be empty, .
// or .., so it can't move out of its place in the path. {+name} inserts a
// value as it is, such as a whole base URL. An odd number of arguments,
// or a placeholder without a value, fails the request.
pub fn (c Client) url_parameters(pairs ...string) Client {
	if pairs.len % 2 != 0 {
		return c.invalid(error('httpclient: give the URL parameters as names and values in pairs'))
	}
	return c.with(fn [pairs] (mut c Client) {
		for i := 0; i < pairs.len; i += 2 {
			c.params[pairs[i]] = pairs[i + 1]
		}
	})
}

// json returns a client that sends body as JSON, as Go's encoding/json
// writes it, with Content-Type application/json. A body that can't be
// written fails the request.
pub fn (c Client) json[T](body T) Client {
	encoded := jsontext.encode(body) or {
		return c.invalid(error("httpclient: the JSON body can't be encoded: ${err.msg()}"))
	}
	return c.body(encoded.bytes(), 'application/json')
}

// form returns a client that sends values as an
// application/x-www-form-urlencoded body. With attach, the fields go in
// the multipart form with the files.
pub fn (c Client) form(values Values) Client {
	copied := clone_values(values)
	return c.with(fn [copied] (mut c Client) {
		c.payload = Payload{
			form:     copied
			has_form: true
		}
	})
}

// body returns a client that sends body as it is, with content_type.
pub fn (c Client) body(body []u8, content_type string) Client {
	data := body.clone()
	return c.with(fn [data, content_type] (mut c Client) {
		c.payload = Payload{
			bytes:        data
			has_bytes:    true
			content_type: content_type
		}
	})
}

// body_file returns a client that sends the file at path as the body,
// read from disk as it's sent. A relative path is read from the
// application's base path.
pub fn (c Client) body_file(path string, content_type string) Client {
	return c.with(fn [path, content_type] (mut c Client) {
		c.payload = Payload{
			file:         path
			content_type: content_type
		}
	})
}

// attach returns a client that attaches file to a multipart request under
// the form field called field, with any form fields. Call it again to
// send more files, under one field or several.
pub fn (c Client) attach(field string, file Attachment) Client {
	return c.with(fn [field, file] (mut c Client) {
		c.attachments << AttachedFile{
			field: field
			file:  file
		}
	})
}

// timeout returns a client whose requests wait this long for the whole
// response, in place of 30 seconds; 0 is no limit. For stream, it limits
// each wait for more of the body, not the whole of it.
pub fn (c Client) timeout(timeout time.Duration) Client {
	return c.with(fn [timeout] (mut c Client) {
		c.attempt_limit = timeout
	})
}

// total_timeout returns a client that limits the whole time of every
// retry attempt and the waits between them:
//
//	httpclient.timeout(2 * time.second).retry(5, 200 * time.millisecond).total_timeout(5 * time.second)
//
// Each attempt waits the shorter of its timeout and what's left, and
// retries stop when the next wait would pass the limit. 0, the default,
// is no limit.
pub fn (c Client) total_timeout(timeout time.Duration) Client {
	return c.with(fn [timeout] (mut c Client) {
		c.total_limit = timeout
	})
}

// connect_timeout returns a client that waits up to timeout to connect,
// in place of 10 seconds and any transport set before; 0 is no limit.
// Requests still share the client's idle connections.
pub fn (c Client) connect_timeout(timeout time.Duration) Client {
	return c.with(fn [timeout] (mut c Client) {
		c.custom_transport = none
		c.connect_limit = timeout
	})
}

// transport returns a client that sends requests through transport. A
// fake a test installs still answers them first.
pub fn (c Client) transport(transport RoundTripper) Client {
	return c.with(fn [transport] (mut c Client) {
		c.custom_transport = transport
	})
}

// check_redirect returns a client whose policy decides whether to follow
// each redirect. Return use_last_response to stop at the redirect.
pub fn (c Client) check_redirect(policy RedirectPolicy) Client {
	return c.with(fn [policy] (mut c Client) {
		c.redirect_policy = policy
	})
}

// retry returns a client that makes up to times attempts when a request
// fails to connect or gets a status outside 2xx, which makes it
// ensure_successful.
//
// One wait is a fixed backoff; several are waited in turn, the last again
// for the attempts left:
//
//	httpclient.retry(3, 100 * time.millisecond)
//	httpclient.retry(5, 100 * time.millisecond, 200 * time.millisecond, 400 * time.millisecond)
//
// When every attempt fails, the request fails with the last attempt's
// error. It isn't tried again when ctx ends, when an option is invalid,
// or when a fake has no answer for it.
//
// A 429 or 503 response's Retry-After (seconds or an HTTP date) makes the
// next wait at least that long. When it asks for longer than timeout (or
// the backoff, without a timeout), the request fails with the
// StatusError at once; Response.retry_after reads the header. With
// total_timeout, retries stop when the next wait would pass the limit.
//
// A faked request doesn't wait between attempts, but the waits still
// count toward total_timeout, so a test makes the attempts a real
// request would.
pub fn (c Client) retry(times int, waits ...time.Duration) Client {
	list := waits.clone()
	return c.with(fn [times, list] (mut c Client) {
		c.retries = Retry{
			times: times
			waits: list
		}
		c.ensures_success = true
	})
}

// retry_when returns a client that tries a failed attempt again only when
// retry returns true:
//
//	httpclient.retry(3, 100 * time.millisecond).retry_when(fn (err IError, attempt int) bool {
//		return err is httpclient.ConnectionError
//	})
pub fn (c Client) retry_when(retry RetryWhen) Client {
	return c.with(fn [retry] (mut c Client) {
		c.retry_filter = retry
	})
}

// ensure_successful returns a client whose requests fail with a
// StatusError for a status outside 2xx.
pub fn (c Client) ensure_successful() Client {
	return c.with(fn (mut c Client) {
		c.ensures_success = true
	})
}

// before_sending returns a client that runs hook on each attempt's request
// just before it's sent, such as to add a header or sign it. Hooks run in
// the order given; an error fails the request at once, without retries.
// Check the request's host to limit a hook to one service.
pub fn (c Client) before_sending(hook BeforeSending) Client {
	return c.with(fn [hook] (mut c Client) {
		c.before_hooks << hook
	})
}

// after_response returns a client that runs hook after every response,
// including retried and faked ones, such as to count them. For stream,
// the response's body is empty unless the status failed
// ensure_successful.
pub fn (c Client) after_response(hook AfterResponse) Client {
	return c.with(fn [hook] (mut c Client) {
		c.after_hooks << hook
	})
}

// get sends a GET request, as send does.
pub fn (c Client) get(ctx context.Context, url string) !&Response {
	return c.in(ctx, 'httpclient.get').send(ctx, 'GET', url)
}

// head sends a HEAD request, as send does.
pub fn (c Client) head(ctx context.Context, url string) !&Response {
	return c.in(ctx, 'httpclient.head').send(ctx, 'HEAD', url)
}

// post sends a POST request, as send does. Give it a body first with
// json, form, body or body_file.
pub fn (c Client) post(ctx context.Context, url string) !&Response {
	return c.in(ctx, 'httpclient.post').send(ctx, 'POST', url)
}

// put sends a PUT request, as send does.
pub fn (c Client) put(ctx context.Context, url string) !&Response {
	return c.in(ctx, 'httpclient.put').send(ctx, 'PUT', url)
}

// patch sends a PATCH request, as send does.
pub fn (c Client) patch(ctx context.Context, url string) !&Response {
	return c.in(ctx, 'httpclient.patch').send(ctx, 'PATCH', url)
}

// delete sends a DELETE request, as send does.
pub fn (c Client) delete(ctx context.Context, url string) !&Response {
	return c.in(ctx, 'httpclient.delete').send(ctx, 'DELETE', url)
}

// get_json sends a GET request, fails with a StatusError for a status
// outside 2xx, and reads the body as T with Response.json:
//
//	user := httpclient.token(token).get_json[GitHubUser](r, 'https://api.github.com/user')!
pub fn (c Client) get_json[T](ctx context.Context, url string) !T {
	return send_json[T](c, ctx, 'GET', url, 'httpclient.get_json')
}

// post_json sends a POST request and reads the body as T, as get_json
// does.
pub fn (c Client) post_json[T](ctx context.Context, url string) !T {
	return send_json[T](c, ctx, 'POST', url, 'httpclient.post_json')
}

// put_json sends a PUT request and reads the body as T, as get_json does.
pub fn (c Client) put_json[T](ctx context.Context, url string) !T {
	return send_json[T](c, ctx, 'PUT', url, 'httpclient.put_json')
}

// patch_json sends a PATCH request and reads the body as T, as get_json
// does.
pub fn (c Client) patch_json[T](ctx context.Context, url string) !T {
	return send_json[T](c, ctx, 'PATCH', url, 'httpclient.patch_json')
}

// delete_json sends a DELETE request and reads the body as T, as get_json
// does.
pub fn (c Client) delete_json[T](ctx context.Context, url string) !T {
	return send_json[T](c, ctx, 'DELETE', url, 'httpclient.delete_json')
}

fn send_json[T](c Client, ctx context.Context, method string, url string, caller string) !T {
	res := c.in(ctx, caller).send(ctx, method, url)!
	res.ensure_successful()!
	return res.json[T]()
}

// send sends a request and reads its whole body into a Response. Any
// status is a Response, unless ensure_successful or retry is set, when a
// status outside 2xx fails with a StatusError.
//
// A request that gets no response, after its retries, fails with a
// ConnectionError. A client a module function started panics when ctx
// carries no application.
pub fn (c Client) send(ctx context.Context, method string, url string) !&Response {
	result := c.in(ctx, 'httpclient.send').run(ctx, method, url, false)!
	return result.response or { error('httpclient: no response') }
}

// stream sends a request and returns as soon as its response's headers
// arrive, so a large download or events can be read as they come. Close
// its body when done.
//
// Retries, ensure_successful and fakes work as they do for send. When a
// status outside 2xx fails the request, the StatusError holds up to 8 KiB
// of the body.
pub fn (c Client) stream(ctx context.Context, method string, url string) !&Stream {
	result := c.in(ctx, 'httpclient.stream').run(ctx, method, url, true)!
	return result.stream or { error('httpclient: no response') }
}

// in returns the client that sends c's requests: c, or the client of the
// application ctx carries with c's options, when a module function
// started c.
fn (c Client) in(ctx context.Context, function string) Client {
	if !c.app {
		return c
	}
	app := client_of(ctx) or {
		panic(function +
			" needs the application's context, but ctx doesn't carry it: pass the request, the ctx that your command received, or client.context() in a test, not context.background()")
	}
	mut client := *app
	for change in c.changes {
		client = client.with(change)
	}
	return client
}

// trace_summary describes the failure without the request.
pub fn (e NotFaked) trace_summary() tracing.TraceSummary {
	return tracing.TraceSummary{'stray', 'no fake answers the HTTP request'}
}
