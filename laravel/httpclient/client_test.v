// The Go port's httpclient tests, against a local server.
module httpclient

import context
import os
import sync
import time
import laravel.httptest
import laravel.mime

fn ctx() context.Context {
	return context.background()
}

// echo starts a server that answers each request with its method, target,
// some of its headers, and its body.
fn echo() &httptest.Server {
	return httptest.new_server(fn (mut w httptest.ResponseWriter, r &httptest.Request) {
		w.set_header('X-Seen', [r.method, r.uri, r.header_value('Authorization'),
			r.header_value('Content-Type'), r.header_value('User-Agent'),
			r.header_value('X-Tenant')].join(' | '))
		w.write(r.body)
	}) or { panic(err) }
}

fn test_requests_carry_their_options() {
	mut server := echo()
	defer {
		server.close()
	}
	api := new(user_agent: 'Acme/1.0').base_url(server.url + '/v1/').token('secret').header('X-Tenant',
		'acme')

	res := api.query(values({
		'page': '2'
	})).url_parameters('login', '../admin?x=1 #y').json({
		'name': 'Taylor'
	}).post(ctx(), '/users/{login}/posts?sort=new')!

	assert res.header.get('X-Seen') == 'POST | /v1/users/..%2Fadmin%3Fx%3D1%20%23y/posts?sort=new&page=2 | Bearer secret | application/json | Acme/1.0 | acme'
	assert res.text() == '{"name":"Taylor"}'
}

fn test_base_urls_keep_their_query_string() {
	mut server := echo()
	defer {
		server.close()
	}
	api := new().base_url(server.url + '/v1?key=secret').query(values({
		'page': '2'
	}))

	res := api.get(ctx(), '/users?sort=new')!

	assert res.header.get('X-Seen').starts_with('GET | /v1/users?key=secret&sort=new&page=2 |'), res.header.get('X-Seen')
}

fn test_options_leave_the_template_as_it_is() {
	mut server := echo()
	defer {
		server.close()
	}
	template := new().base_url(server.url).query(values({
		'a': '1'
	}))
	_ := template.query(values({
		'a': '2'
	})).header('X-Tenant', 'acme').basic_auth('taylor', 'secret')

	res := template.get(ctx(), '/')!

	assert res.header.get('X-Seen') == 'GET | /?a=1 |  |  | Laravel-V |'
}

fn test_invalid_options_fail_the_request() {
	client := new()
	cases := [
		Case{'header name', client.header('bad name', 'x'), 'https://example.com', '"bad name" isn\'t a valid header name'},
		Case{'relative URL', client, '/users', "isn't absolute, and the client has no base URL"},
		Case{'scheme', client, 'localhost:8000/users', 'must start with http:// or https://'},
		Case{'missing value', client.url_parameters('a', '1'), 'https://example.com/{a}/{b}', 'a {b} placeholder without a value'},
		Case{'dot segment', client.url_parameters('login', '..'), 'https://example.com/users/{login}', 'the URL parameter login can\'t be ".."'},
		Case{'unpaired', client.url_parameters('login'), 'https://example.com', 'names and values in pairs'},
		Case{'attachment on raw', client.json(1).attach('f', attach_data([]u8{}, 'a.txt')), 'https://example.com', "files can't be attached to a JSON or raw body"},
		Case{'file name', client.attach('f', attach_data([]u8{}, 'a\r\nb')), 'https://example.com', "can't hold a line break"},
	]
	for c in cases {
		c.client.get(ctx(), c.url) or {
			assert err.msg().contains(c.want), '${c.name}: ${err.msg()}'
			assert err is InvalidError, c.name
			continue
		}
		assert false, '${c.name}: the request succeeded'
	}
}

struct Case {
	name   string
	client Client
	url    string
	want   string
}

fn test_reserved_placeholders_keep_url_characters() {
	mut server := echo()
	defer {
		server.close()
	}

	res := new().url_parameters('endpoint', server.url + '/docs', 'page', '13.x').get(ctx(),
		'{+endpoint}/{page}')!

	assert res.header.get('X-Seen').starts_with('GET | /docs/13.x |'), res.header.get('X-Seen')
}

@[heap]
struct Seen {
mut:
	mu    &sync.Mutex = sync.new_mutex()
	parts []string
}

fn test_forms_files_and_multipart() {
	dir := os.join_path(os.temp_dir(), 'httpclient_${os.getpid()}')
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	os.write_file(os.join_path(dir, 'q3.pdf'), '%PDF')!
	mut seen := &Seen{}
	mut server := httptest.new_server(fn [mut seen] (mut w httptest.ResponseWriter, r &httptest.Request) {
		content_type := r.header_value('Content-Type')
		if content_type.starts_with('multipart/') {
			_, params := mime.parse_media_type(content_type) or { return }
			mut reader := mime.new_multipart_reader(r.body.bytestr(), params['boundary'] or { '' })
			seen.mu.lock()
			for {
				mut part, ok := reader.next_part() or { break }
				if !ok {
					break
				}
				name := part.form_name()
				data := part.read_all() or { '' }
				if part.has_file_name() {
					seen.parts << '${name}: ${part.file_name()} ${(part.header['Content-Type'] or {
						['']
					})[0]} ${data}'
				} else {
					seen.parts << '${name}=${data}'
				}
			}
			seen.mu.unlock()
			return
		}
		w.write_string(content_type + ' ' + r.body.bytestr())
	})!
	defer {
		server.close()
	}
	client := new(base_path: dir)

	mut res := client.form(values({
		'name': 'Sara Smith'
	})).post(ctx(), server.url)!
	assert res.text() == 'application/x-www-form-urlencoded name=Sara+Smith'
	res = client.body_file('q3.pdf', 'application/pdf').put(ctx(), server.url)!
	assert res.text() == 'application/pdf %PDF'

	client.attach('report', attach_file('q3.pdf')).attach('avatar', attach_data('png'.bytes(),
		'a.tmp').as('avatar.png')).form(values({
		'quarter': 'Q3'
	})).post(ctx(), server.url)!

	assert seen.parts == ['quarter=Q3', 'report: q3.pdf application/pdf %PDF',
		'avatar: avatar.png image/png png']
}

fn test_statuses_are_responses_unless_ensured_successful() {
	mut server := httptest.new_server(fn (mut w httptest.ResponseWriter, r &httptest.Request) {
		w.write_header(404)
		w.write_string('{"message":"Not found"}')
	})!
	defer {
		server.close()
	}
	client := new()

	res := client.get(ctx(), server.url + '/users?token=secret')!
	assert res.status == 404 && res.client_error() && res.failed() && !res.successful()

	client.ensure_successful().get(ctx(), server.url + '/users?token=secret') or {
		assert err is StatusError
		if err is StatusError {
			assert err.response.status == 404
		}
		assert err.msg() == 'httpclient: the request to ${server.url}/users returned 404 Not Found: {"message":"Not found"}'
		return
	}
	assert false, 'want a status error'
}

fn test_status_errors_say_whether_sending_again_can_succeed() {
	for status, permanent in {
		400: true
		404: true
		410: true
		422: true
		408: false
		409: false
		429: false
		500: false
		503: false
	} {
		res := &Response{
			status: status
			url:    'https://discord.com'
		}
		res.ensure_successful() or {
			// A queued delivery stops retrying on an error with this method.
			got := if err is Permanent { err.permanent() } else { false }
			assert got == permanent, 'a ${status} response is permanent = ${got}'
			continue
		}
		assert false
	}
}

// Permanent is how a queued delivery asks an error whether to stop.
interface Permanent {
	IError
	permanent() bool
}

struct User {
	login string
}

fn test_json_failures_name_the_body() {
	res := &Response{
		status: 200
		body:   '<html>'.bytes()
		url:    'https://example.com?key=secret'
	}

	res.json[User]() or {
		assert err is DecodeError
		assert err.msg().starts_with("httpclient: the response from https://example.com (200) can't be decoded as httpclient.User (its body starts: <html>)"), err.msg()
		return
	}
	assert false
}

@[heap]
struct Counter {
mut:
	mu    &sync.Mutex = sync.new_mutex()
	n     int
	seen  []int
}

fn (mut c Counter) add() int {
	c.mu.lock()
	c.n++
	n := c.n
	c.mu.unlock()
	return n
}

fn (mut c Counter) count() int {
	c.mu.lock()
	defer {
		c.mu.unlock()
	}
	return c.n
}

fn (mut c Counter) note(v int) {
	c.mu.lock()
	c.seen << v
	c.mu.unlock()
}

fn test_retries_until_a_success() {
	mut attempts := &Counter{}
	mut server := httptest.new_server(fn [mut attempts] (mut w httptest.ResponseWriter, r &httptest.Request) {
		if attempts.add() < 3 {
			w.write_header(503)
		}
	})!
	defer {
		server.close()
	}
	mut statuses := &Counter{}
	client := new().after_response(fn [mut statuses] (res &Response) {
		statuses.note(res.status)
	})

	started := time.now()
	res := client.retry(3, 20 * time.millisecond, 40 * time.millisecond).get(ctx(), server.url)!
	assert res.status == 200

	assert time.now() - started >= 60 * time.millisecond
	assert statuses.seen == [503, 503, 200]
}

fn test_retries_return_the_last_error() {
	mut attempts := &Counter{}
	mut server := httptest.new_server(fn [mut attempts] (mut w httptest.ResponseWriter, r &httptest.Request) {
		attempts.add()
		w.write_header(429)
	})!
	defer {
		server.close()
	}
	mut seen := &Counter{}
	client := new().retry(5).retry_when(fn [mut seen] (err IError, attempt int) bool {
		seen.note(attempt)
		return attempt < 2
	})

	client.get(ctx(), server.url) or {
		assert err is StatusError && err.code() == 429, err.msg()
		assert attempts.count() == 2 && seen.seen == [1, 2]
		return
	}
	assert false
}

struct AfterCase {
	name     string
	status   int
	header   string
	client   fn (c Client) Client = unsafe { nil }
	attempts int
	at_least time.Duration
}

fn test_retry_after_sets_the_shortest_wait() {
	cases := [
		AfterCase{'seconds within the timeout', 503, '1', fn (c Client) Client {
			return c.timeout(5 * time.second)
		}, 2, time.second},
		AfterCase{'seconds within the total timeout', 429, '1', fn (c Client) Client {
			return c.timeout(200 * time.millisecond).total_timeout(3 * time.second)
		}, 2, time.second},
		AfterCase{'a date that has passed', 503, 'Mon, 01 Jan 2001 00:00:00 GMT', fn (c Client) Client {
			return c
		}, 2, 0},
		AfterCase{'another status', 500, '3600', fn (c Client) Client {
			return c
		}, 2, 0},
		AfterCase{'longer than the timeout', 429, '3600', fn (c Client) Client {
			return c.timeout(5 * time.second)
		}, 1, 0},
		AfterCase{'longer than the backoff without a timeout', 503, '1', fn (c Client) Client {
			return c.timeout(0)
		}, 1, 0},
		AfterCase{'longer than the total timeout', 503, '1', fn (c Client) Client {
			return c.timeout(5 * time.second).total_timeout(500 * time.millisecond)
		}, 1, 0},
	]
	for test in cases {
		mut attempts := &Counter{}
		header := test.header
		status := test.status
		mut server := httptest.new_server(fn [mut attempts, header, status] (mut w httptest.ResponseWriter, r &httptest.Request) {
			if attempts.add() == 1 {
				w.set_header('Retry-After', header)
				w.write_header(status)
			}
		})!
		started := time.now()
		mut got_status := 0
		mut failed := ''
		if res := test.client(new().retry(2, 10 * time.millisecond)).get(ctx(), server.url) {
			got_status = res.status
		} else {
			failed = err.msg()
			if err is StatusError {
				got_status = err.response.status
			}
		}
		elapsed := time.now() - started
		server.close()
		assert attempts.count() == test.attempts, '${test.name}: made ${attempts.count()} attempts'
		if test.attempts == 2 {
			assert failed == '' && got_status == 200, '${test.name}: ${failed}'
		} else {
			assert failed != '' && got_status == test.status, '${test.name}: ${failed}'
		}
		assert elapsed >= test.at_least, '${test.name}: took ${elapsed}'
		if test.at_least == 0 {
			assert elapsed <= 500 * time.millisecond, '${test.name}: took ${elapsed}'
		}
	}
}

fn stall(timeout time.Duration) httptest.Handler {
	return fn [timeout] (mut w httptest.ResponseWriter, r &httptest.Request) {
		r.wait_closed(timeout)
	}
}

fn test_total_timeout_cuts_an_attempt() {
	mut attempts := &Counter{}
	mut server := httptest.new_server(fn [mut attempts] (mut w httptest.ResponseWriter, r &httptest.Request) {
		attempts.add()
		r.wait_closed(5 * time.second)
	})!
	defer {
		server.close()
	}

	started := time.now()
	new().timeout(5 * time.second).retry(3, 10 * time.millisecond).total_timeout(200 * time.millisecond).get(ctx(),
		server.url) or {
		elapsed := time.now() - started
		assert err is ConnectionError && (err as ConnectionError).timed_out(), err.msg()
		assert attempts.count() == 1 && elapsed >= 200 * time.millisecond && elapsed <= time.second, 'made ${attempts.count()} attempts in ${elapsed}'
		return
	}
	assert false
}

fn test_timeouts_are_connection_errors() {
	mut server := httptest.new_server(stall(5 * time.second))!
	defer {
		server.close()
	}

	new().timeout(50 * time.millisecond).get(ctx(), server.url + '/slow?key=secret') or {
		assert err is ConnectionError && (err as ConnectionError).timed_out(), err.msg()
		assert err.msg() == 'httpclient: the request to ${server.url}/slow failed: it timed out'
		return
	}
	assert false
}

struct Slow {
	Error
}

fn (e Slow) msg() string {
	return 'routing: GET /probe took longer than 100ms to answer'
}

fn test_a_context_ended_with_a_cause_matches_both() {
	mut server := httptest.new_server(stall(5 * time.second))!
	defer {
		server.close()
	}
	for name, client in {
		'waiting for a response': new()
		'waiting to retry':       new().timeout(50 * time.millisecond).retry(2, time.hour)
	} {
		mut background := context.background()
		c, cancel := context.with_cancel_cause(mut background)
		spawn fn [cancel] () {
			time.sleep(100 * time.millisecond)
			cancel(Slow{})
		}()

		client.get(c, server.url) or {
			assert err is ConnectionError, '${name}: ${err.msg()}'
			if err is ConnectionError {
				assert err.cause is Slow, '${name}: the cause is ${err.cause.msg()}'
			}
			assert err.msg() == 'httpclient: the request to ${server.url} failed: ${Slow{}.msg()}', name
			continue
		}
		assert false, name
	}
}

fn test_unreachable_hosts_are_connection_errors() {
	mut server := httptest.new_server(fn (mut w httptest.ResponseWriter, r &httptest.Request) {})!
	url := server.url
	server.close()

	new().get(ctx(), url) or {
		assert err is ConnectionError && !(err as ConnectionError).timed_out(), err.msg()
		return
	}
	assert false
}

fn test_connect_timeouts_reuse_connections() {
	mut server := httptest.new_server(fn (mut w httptest.ResponseWriter, r &httptest.Request) {
		w.write_header(404)
	})!
	defer {
		server.close()
	}
	client := new()

	for _ in 0 .. 20 {
		client.connect_timeout(5 * time.second).get(ctx(), server.url)!
	}

	assert server.accepted() == 1, 'opened ${server.accepted()} connections'
}

fn test_connect_timeouts_limit_dialing() {
	mut server := httptest.new_server(fn (mut w httptest.ResponseWriter, r &httptest.Request) {})!
	defer {
		server.close()
	}

	new().connect_timeout(time.nanosecond).get(ctx(), server.url) or {
		assert err is ConnectionError && (err as ConnectionError).timed_out(), err.msg()
		return
	}
	assert false
}

fn test_streams_time_out_only_while_waiting() {
	mut server := httptest.new_server(fn (mut w httptest.ResponseWriter, r &httptest.Request) {
		w.set_header('Content-Type', 'text/event-stream')
		w.flush()
		for i in 0 .. 4 {
			w.write_string('data: ${rune(`a` + i)}\n\n')
			time.sleep(30 * time.millisecond)
		}
		// Then it stalls.
		r.wait_closed(5 * time.second)
	})!
	defer {
		server.close()
	}

	mut stream := new().timeout(80 * time.millisecond).stream(ctx(), 'GET', server.url)!
	defer {
		stream.body.close()
	}
	mut data := []string{}
	mut failed := ?IError(none)
	mut events := events(stream.body)
	for {
		event, ok := events.next() or {
			failed = err
			break
		}
		if !ok {
			break
		}
		data << event.data
	}

	assert data == ['a', 'b', 'c', 'd']
	f := failed or { panic('want a timeout once the stream stalls') }
	assert f is ConnectionError && (f as ConnectionError).timed_out(), f.msg()
}

fn test_failed_streams_keep_the_start_of_their_body() {
	mut server := httptest.new_server(fn (mut w httptest.ResponseWriter, r &httptest.Request) {
		w.write_header(500)
		w.write_string('x'.repeat(20 << 10))
	})!
	defer {
		server.close()
	}

	new().ensure_successful().stream(ctx(), 'GET', server.url) or {
		assert err is StatusError && (err as StatusError).response.body.len == 8 << 10, err.msg()
		return
	}
	assert false
}

struct Refused {
	Error
}

fn (e Refused) msg() string {
	return 'refused'
}

fn test_hooks_see_each_request_and_response() {
	mut server := echo()
	defer {
		server.close()
	}
	host := server.url.all_after('http://')
	client := new().before_sending(fn [host] (mut req Request) ! {
		if req.host() == host {
			req.header.set('X-Tenant', 'acme')
		}
	})

	res := client.get(ctx(), server.url)!
	assert res.header.get('X-Seen').ends_with('| acme'), res.header.get('X-Seen')

	client.retry(3).before_sending(fn (mut req Request) ! {
		return Refused{}
	}).get(ctx(), server.url) or {
		assert err is Refused, err.msg()
		return
	}
	assert false
}

fn test_redirect_policy() {
	mut server := httptest.new_server(fn (mut w httptest.ResponseWriter, r &httptest.Request) {
		w.set_header('Location', '/elsewhere')
		w.write_header(302)
	})!
	defer {
		server.close()
	}

	res := new().check_redirect(fn (_ &Request, _ []&Request) ! {
		return use_last_response
	}).get(ctx(), server.url)!

	assert res.status == 302 && res.redirect()
}

fn test_redirects_are_followed_with_the_methods_go_uses() {
	mut server := httptest.new_server(fn (mut w httptest.ResponseWriter, r &httptest.Request) {
		match r.path {
			'/see-other' {
				w.set_header('Location', '/landed')
				w.write_header(303)
			}
			'/temporary' {
				w.set_header('Location', 'landed')
				w.write_header(307)
			}
			else {
				w.write_string('${r.method} ${r.path} ${r.body.bytestr()} ${r.header_value('Referer')}')
			}
		}
	})!
	defer {
		server.close()
	}

	mut res := new().body('hi'.bytes(), 'text/plain').post(ctx(), server.url + '/see-other')!
	assert res.text() == 'GET /landed  ${server.url}/see-other'
	assert res.url == server.url + '/landed'
	res = new().body('hi'.bytes(), 'text/plain').post(ctx(), server.url + '/temporary')!
	assert res.text() == 'POST /landed hi ${server.url}/temporary'
}

fn test_events_follow_the_specification() {
	body := '﻿event: added\r\n: a comment\r\nid: 7\r\ndata: first\r\ndata:second\r\n\r\ndata\n\nevent: ignored\n\ndata: unfinished'

	mut all := []Event{}
	mut stream := events(text_body(body))
	for {
		event, ok := stream.next()!
		if !ok {
			break
		}
		all << event
	}

	assert all == [Event{
		name: 'added'
		data: 'first\nsecond'
		id:   '7'
	}, Event{
		data: ''
		id:   '7'
	}]
}

struct Chunk {
	delta string
}

fn test_event_json_decodes_event_data() {
	mut stream := events(text_body('data: {"delta":"hi"}\n\n'))
	event, ok := stream.next()!
	assert ok
	got := event.json[Chunk]()!
	assert got.delta == 'hi'
}

struct Payload2 {
	method string
	page   string
	filter string
	name   string
}

fn test_query_param_and_typed_json_verbs() {
	mut server := httptest.new_server(fn (mut w httptest.ResponseWriter, r &httptest.Request) {
		if r.path == '/not-found' {
			w.write_header(404)
			w.write_string('{"error":"missing"}')
			return
		}
		if r.path == '/bad-json' {
			w.write_string('not json')
			return
		}
		mut name := ''
		if r.body.len > 0 {
			name = r.body.bytestr().all_after('"name":"').all_before('"')
		}
		w.set_header('Content-Type', 'application/json')
		w.write_string('{"method":"${r.method}","page":"${r.query_value('page')}","filter":"${r.query_value('filter')}","name":"${name}"}')
	})!
	defer {
		server.close()
	}

	base := new().base_url(server.url).query_param('page', '2')
	got := base.query_param('filter', 'active').get_json[Payload2](ctx(), '/items')!
	assert got == Payload2{
		method: 'GET'
		page:   '2'
		filter: 'active'
	}
	// query_param left base as it was.
	got_base := base.get_json[Payload2](ctx(), '/items')!
	assert got_base.filter == '' && got_base.page == '2'

	body := {
		'name': 'Taylor'
	}
	for method in ['POST', 'PUT', 'PATCH', 'DELETE'] {
		with_body := base.json(body)
		answer := match method {
			'POST' { with_body.post_json[Payload2](ctx(), '/items')! }
			'PUT' { with_body.put_json[Payload2](ctx(), '/items')! }
			'PATCH' { with_body.patch_json[Payload2](ctx(), '/items')! }
			else { with_body.delete_json[Payload2](ctx(), '/items')! }
		}
		assert answer == Payload2{
			method: method
			page:   '2'
			name:   'Taylor'
		}
	}

	base.get_json[Payload2](ctx(), '/not-found') or {
		assert err is StatusError && err.code() == 404, err.msg()
		base.get_json[Payload2](ctx(), '/bad-json') or {
			assert err is DecodeError, err.msg()
			return
		}
		assert false, 'want a DecodeError'
		return
	}
	assert false, 'want a StatusError'
}
