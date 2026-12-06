// Module httpclienttest replaces an application's outgoing HTTP transport
// with a Fake that answers with scripted responses and records each
// request, so tests never reach the network. It ports the Go port's
// httpclienttest:
//
//	fn test_shows_a_github_profile() {
//		client := laraveltest.new(bootstrap.options())
//		github := httpclienttest.new(client.context()).respond('api.github.com/users/*', httpclienttest.json({
//			'login': 'taylorotwell'
//		}))
//
//		client.get('/profile').assert_ok().assert_see('taylorotwell')
//
//		github.assert_sent(fn (req &httpclienttest.Request) bool {
//			return req.url == 'https://api.github.com/users/taylorotwell'
//		})
//	}
//
// Each application under test has a fake of its own. A failed assertion
// panics with its message, unless report_to gives it a function.
module httpclienttest

import context
import json2
import sync
import laravel.httpclient
import laravel.jsontext
import laravel.mime

// Fake answers an application's outgoing requests with scripted
// responses and records each one. A request no pattern matches gets an
// empty 200 OK, unless prevent_stray_requests or allow_stray_requests
// says otherwise. It may be used from several threads.
@[heap]
pub struct Fake {
mut:
	mu       &sync.Mutex = sync.new_mutex()
	patterns []Pattern
	allowed  []string
	prevent  bool
	records  []Record
	report   fn (message string) = unsafe { nil }
}

// Record is a request and the fake response it got.
pub struct Record {
pub:
	request &Request
	// response is the fake response, or none for a request that failed
	// or reached the network.
	response ?&httpclient.Response
}

struct Pattern {
	pattern string
	answer  Answer
}

// new installs a fake on the application that ctx carries, such as a test
// client's context, and returns it. It panics when ctx carries no
// application, or the application has an HTTP fake already: give that one
// a pattern for each API.
pub fn new(ctx context.Context) &Fake {
	return try_new(ctx) or { panic(err.msg()) }
}

// try_new installs a fake as new does, and fails where new panics.
pub fn try_new(ctx context.Context) !&Fake {
	client := httpclient.client_of(ctx) or {
		return error('httpclienttest.new needs the context of an application, such as client.context()')
	}
	mut f := &Fake{}
	if !client.fake(httpclient.Fake(f)) {
		return error('httpclienttest.new: the application under test has this kind of fake already: give that fake a pattern for each API with respond, as in httpclienttest.new(ctx).respond(\'api.github.com/*\', ...).respond(\'api.stripe.com/*\', ...)')
	}
	return f
}

// report_to makes failed assertions call report with their message, in
// place of panicking.
pub fn (mut f Fake) report_to(report fn (message string)) {
	f.report = report
}

// respond answers the requests whose URL matches pattern, and returns the
// fake. A pattern matches anywhere in the URL, * matching anything, so
// github.com/* matches https://api.github.com/user; it matches the URL as
// sent and with its escapes decoded, so customers/vip@example.com
// matches customers/vip%40example.com. The first pattern given that
// matches answers:
//
//	fake.respond('api.github.com/users/*', httpclienttest.json(user))
//		.respond('api.stripe.com/*', httpclienttest.json(declined).with_status(402))
//		.respond('example.com/health', httpclienttest.status(503))
//		.respond('*', httpclienttest.text('Hello World'))
pub fn (mut f Fake) respond(pattern string, answer Answer) &Fake {
	f.mu.lock()
	f.patterns << Pattern{
		pattern: pattern
		answer:  answer
	}
	f.mu.unlock()
	return f
}

// prevent_stray_requests fails a request no pattern matches with
// httpclient.NotFaked, in place of an empty 200 OK, and returns the fake.
pub fn (mut f Fake) prevent_stray_requests() &Fake {
	f.mu.lock()
	f.prevent = true
	f.mu.unlock()
	return f
}

// allow_stray_requests lets the requests no pattern matches whose URL
// matches one of patterns reach the network, such as a local test
// server, and returns the fake.
pub fn (mut f Fake) allow_stray_requests(patterns ...string) &Fake {
	f.mu.lock()
	f.allowed << patterns
	f.mu.unlock()
	return f
}

// transport wraps next in a transport that the fake answers, sending on
// only the requests allow_stray_requests lets through.
pub fn (f &Fake) transport(next httpclient.RoundTripper) httpclient.RoundTripper {
	return httpclient.RoundTripper(&FakeTransport{
		fake: unsafe { f }
		next: next
	})
}

@[heap]
struct FakeTransport {
mut:
	fake &Fake
	next httpclient.RoundTripper
}

fn (mut t FakeTransport) round_trip(req &httpclient.Request) !&httpclient.Incoming {
	return t.fake.round_trip(req, mut t.next)
}

fn (mut f Fake) round_trip(req &httpclient.Request, mut next httpclient.RoundTripper) !&httpclient.Incoming {
	sent := snapshot(req)!
	f.mu.lock()
	mut answer := ?Answer(none)
	for p in f.patterns {
		if matches(p.pattern, sent.url) {
			answer = p.answer
			break
		}
	}
	allowed := f.allowed.any(matches(it, sent.url))
	prevent := f.prevent
	f.mu.unlock()

	if answer == none && allowed {
		f.record(sent, none)
		return next.round_trip(req)
	}
	mut chosen := Answer(status(200))
	if found := answer {
		chosen = found
	} else if prevent {
		return httpclient.NotFaked{
			detail: 'no fake matches ${sent.method} ${sent.url}, and stray requests are prevented: fake it with respond, or let it reach the network with allow_stray_requests'
		}
	}
	// The answer may call back into the fake, so it runs without the
	// lock.
	response := chosen.answer(sent) or {
		f.record(sent, none)
		return err
	}
	f.record(sent, &httpclient.Response{
		status: response.status
		header: response.header.clone()
		body:   response.body.clone()
		url:    req.url
	})
	return &httpclient.Incoming{
		status: response.status
		header: response.header.clone()
		url:    req.url
		body:   httpclient.text_body(response.body.bytestr())
	}
}

fn (mut f Fake) record(req &Request, res ?&httpclient.Response) {
	f.mu.lock()
	f.records << Record{
		request:  req
		response: res
	}
	f.mu.unlock()
}

// sent returns every request the fake saw, in order, retries and failed
// requests included.
pub fn (f &Fake) sent() []&Request {
	return f.recorded().map(it.request)
}

// recorded returns every request and the response it got, in order. A
// request that failed or reached the network has no response.
pub fn (f &Fake) recorded() []Record {
	mut fake := unsafe { f }
	fake.mu.lock()
	defer {
		fake.mu.unlock()
	}
	return f.records.clone()
}

// assert_sent fails unless a request that matches was sent:
//
//	fake.assert_sent(fn (req &httpclienttest.Request) bool {
//		return req.method == 'POST' && req.url == 'https://example.com/users'
//			&& req.has_header('X-Tenant', 'acme') && req.data()['name'] == 'Taylor'
//	})
pub fn (f &Fake) assert_sent(match_ fn (req &Request) bool) {
	sent := f.sent()
	if !sent.any(match_(it)) {
		f.fail('httpclienttest: expected a matching request to be sent, but none was. Sent:\n${describe(sent)}')
	}
}

// assert_not_sent fails when a request that matches was sent.
pub fn (f &Fake) assert_not_sent(match_ fn (req &Request) bool) {
	sent := f.sent()
	for req in sent {
		if match_(req) {
			f.fail('httpclienttest: expected no matching request to be sent, but ${req.method} ${req.url} was. Sent:\n${describe(sent)}')
			return
		}
	}
}

// assert_sent_count fails unless count requests were sent, retries
// included.
pub fn (f &Fake) assert_sent_count(count int) {
	sent := f.sent()
	if sent.len != count {
		f.fail('httpclienttest: expected ${count} requests to be sent, but ${sent.len} were. Sent:\n${describe(sent)}')
	}
}

// assert_nothing_sent fails when any request was sent.
pub fn (f &Fake) assert_nothing_sent() {
	sent := f.sent()
	if sent.len > 0 {
		f.fail('httpclienttest: expected no requests to be sent, but ${sent.len} were. Sent:\n${describe(sent)}')
	}
}

fn (f &Fake) fail(message string) {
	if f.report != unsafe { nil } {
		f.report(message)
		return
	}
	panic(message)
}

fn describe(sent []&Request) string {
	if sent.len == 0 {
		return '  (nothing)'
	}
	return sent.map('  ${it.method} ${it.url}').join('\n')
}

// matches tells whether pattern matches a URL, as sent or with its
// escapes decoded, with or without a trailing slash.
fn matches(pattern string, url string) bool {
	mut urls := [url]
	decoded := path_unescape(url) or { url }
	if decoded != url {
		urls << decoded
	}
	for u in urls {
		if glob(pattern, u) || (u.ends_with('/') && glob(pattern, u[..u.len - 1])) {
			return true
		}
	}
	return false
}

// glob matches pattern anywhere in s, as the Go port's ^.*part.*part$
// expression does: the parts in order, the last at the end of s.
fn glob(pattern string, s string) bool {
	parts := pattern.trim_left('*').split('*')
	mut pos := 0
	for i, part in parts {
		if i == parts.len - 1 {
			return s.len - part.len >= pos && s.ends_with(part)
		}
		found := s[pos..].index(part) or { return false }
		pos += found + part.len
	}
	return true
}

fn path_unescape(s string) !string {
	mut out := []u8{cap: s.len}
	mut i := 0
	for i < s.len {
		if s[i] == `%` {
			if i + 2 >= s.len {
				return error('bad escape')
			}
			out << u8(s[i + 1..i + 3].parse_uint(16, 8)!)
			i += 3
			continue
		}
		out << s[i]
		i++
	}
	return out.bytestr()
}

// Request is a request as the application sent it: its final URL,
// headers, body and attached files.
@[heap]
pub struct Request {
pub:
	method string
	// url is the whole URL, with its base URL and query string.
	url    string
	header httpclient.Header
	// body is the raw body. It's empty for a multipart form, whose fields
	// data returns and whose uploads are in files.
	body  []u8
	files []File
mut:
	fields    httpclient.Values
	multipart bool
}

// File is a file uploaded in a multipart form.
pub struct File {
pub:
	field        string
	name         string
	content_type string
	contents     []u8
}

// has_header tells whether the request has the header called name with
// value.
pub fn (r &Request) has_header(name string, value string) bool {
	return value in r.header.values(name)
}

// json reads the body as T.
pub fn (r &Request) json[T]() !T {
	return json2.decode[T](r.body.bytestr())
}

// data returns the payload by name, for quick assertions such as
// req.data()['name'] == 'Taylor': the fields of a form, the first value
// of each, or the members of a JSON object, strings as they are and other
// values as JSON. It's empty for any other body.
pub fn (r &Request) data() map[string]string {
	mut fields := r.fields.clone()
	if !r.multipart && r.header.get('Content-Type').starts_with('application/x-www-form-urlencoded') {
		fields = httpclient.parse_query(r.body.bytestr())
	}
	mut out := map[string]string{}
	if r.multipart || fields.len > 0 {
		for key, list in fields {
			out[key] = if list.len > 0 { list[0] } else { '' }
		}
		return out
	}
	decoded := json2.decode[json2.Any](r.body.bytestr()) or { return out }
	if decoded is map[string]json2.Any {
		for key, value in decoded {
			out[key] = if value is string { value } else { value.json_str() }
		}
	}
	return out
}

// has_file tells whether the request attached a file called name under
// the form field called field.
pub fn (r &Request) has_file(field string, name string) bool {
	return r.files.any(it.field == field && it.name == name)
}

// snapshot reads the request as it's sent, for the fake to answer and
// record.
fn snapshot(req &httpclient.Request) !&Request {
	body := req.body_bytes()!
	media, params := mime.parse_media_type(req.header.get('Content-Type')) or {
		'', map[string]string{}
	}
	if media != 'multipart/form-data' {
		return &Request{
			method: req.method
			url:    req.url
			header: req.header.clone()
			body:   body
		}
	}
	mut fields := httpclient.Values(map[string][]string{})
	mut files := []File{}
	mut reader := mime.new_multipart_reader(body.bytestr(), params['boundary'] or { '' })
	for {
		mut part, ok := reader.next_part()!
		if !ok {
			break
		}
		contents := part.read_all()!
		name := part.form_name()
		if !part.has_file_name() {
			mut list := fields[name] or { []string{} }
			list << contents
			fields[name] = list
			continue
		}
		files << File{
			field:        name
			name:         part.file_name()
			content_type: (part.header['Content-Type'] or { [''] })[0]
			contents:     contents.bytes()
		}
	}
	return &Request{
		method:    req.method
		url:       req.url
		header:    req.header.clone()
		files:     files
		fields:    fields
		multipart: true
	}
}

// Answer makes a fake response, or an error, for a request: status, text,
// json, sequence, failed_connection or answer_func make one.
pub interface Answer {
	answer(req &Request) !Response
}

// Response is a scripted response: status, text or json make one, and
// with_status, with_header and with_body change it.
pub struct Response {
pub:
	status int
	header httpclient.Header
	body   []u8
}

// status returns an empty response with a status.
pub fn status(code int) Response {
	return Response{
		status: code
		header: httpclient.Header(map[string][]string{})
	}
}

// text returns a 200 OK response with body.
pub fn text(body string) Response {
	return status(200).with_body(body.bytes())
}

// json returns a 200 OK response with body written as JSON, and
// Content-Type application/json. It panics for a body that can't be
// written.
pub fn json[T](body T) Response {
	encoded := jsontext.encode(body) or {
		panic("httpclienttest: the fake JSON body can't be encoded: ${err.msg()}")
	}
	return status(200).with_header('Content-Type', 'application/json').with_body(encoded.bytes())
}

// with_status returns the response with another status.
pub fn (r Response) with_status(code int) Response {
	return Response{
		...r
		status: code
	}
}

// with_header returns the response with the header called name set to
// value.
pub fn (r Response) with_header(name string, value string) Response {
	mut header := r.header.clone()
	header.set(name, value)
	return Response{
		...r
		header: header
	}
}

// with_body returns the response with another body.
pub fn (r Response) with_body(body []u8) Response {
	return Response{
		...r
		body: body.clone()
	}
}

fn (r Response) answer(_ &Request) !Response {
	return r
}

// failed_connection returns an answer that fails as an unreachable host
// does: the request fails with an httpclient.ConnectionError.
pub fn failed_connection() Answer {
	return FailedConnection{}
}

struct FailedConnection {}

fn (f FailedConnection) answer(_ &Request) !Response {
	return error('the connection failed (faked)')
}

// answer_func makes an answer of a function, for a response that depends
// on the request:
//
//	httpclienttest.answer_func(fn (req &httpclienttest.Request) httpclienttest.Answer {
//		if req.has_header('Authorization', 'Bearer secret') {
//			return httpclienttest.status(200)
//		}
//		return httpclienttest.status(401)
//	})
pub fn answer_func(f fn (req &Request) Answer) Answer {
	return FuncAnswer{
		f: f
	}
}

struct FuncAnswer {
	f fn (req &Request) Answer = unsafe { nil }
}

fn (a FuncAnswer) answer(req &Request) !Response {
	inner := a.f(req)
	return inner.answer(req)
}

// Sequence answers each matching request with the next answer in turn.
// sequence makes one. It may be used from several threads.
@[heap]
pub struct Sequence {
mut:
	mu         &sync.Mutex = sync.new_mutex()
	answers    []Answer
	when_empty ?Answer
}

// sequence returns answers served in turn, such as two failures and then
// a success:
//
//	httpclienttest.sequence(httpclienttest.failed_connection(), httpclienttest.status(503),
//		httpclienttest.json(user))
//
// Once each is used, a request fails with httpclient.NotFaked, unless
// when_empty gives an answer for the rest.
pub fn sequence(answers ...Answer) &Sequence {
	return &Sequence{
		answers: answers
	}
}

// when_empty answers with answer once the sequence's answers are used,
// and returns the sequence.
pub fn (mut s Sequence) when_empty(answer Answer) &Sequence {
	s.mu.lock()
	s.when_empty = answer
	s.mu.unlock()
	return s
}

fn (s &Sequence) answer(req &Request) !Response {
	mut next := s.next() or {
		return httpclient.NotFaked{
			detail: 'the fake sequence for ${req.method} ${req.url} has no answers left: add more, or one for when_empty'
		}
	}
	return next.answer(req)
}

fn (s &Sequence) next() ?Answer {
	mut seq := unsafe { s }
	seq.mu.lock()
	defer {
		seq.mu.unlock()
	}
	if seq.answers.len == 0 {
		return seq.when_empty
	}
	first := seq.answers[0]
	seq.answers = seq.answers[1..].clone()
	return first
}
