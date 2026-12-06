// The HTTP client fake in an application, as the Go port's
// httpclienttest tests check it.
module laraveltest

import context
import sync
import time
import laravel
import laravel.config
import laravel.date
import laravel.httpclient
import laravel.httpclienttest
import laravel.httptest
import laravel.queue
import laravel.queuetest
import laravel.routing
import laravel.web

struct GitHubUser {
	name string
}

// profile is a handler that shows a GitHub user's name.
fn profile(mut r web.Request) web.Response {
	res := httpclient.token('secret').ensure_successful().get(r, 'https://api.github.com/users/' +
		r.query_value('login')) or { return web.fail(err) }
	user := res.json[GitHubUser]() or { return web.fail(err) }
	return web.text(user.name)
}

// SyncProfile is a job that fetches a GitHub user with the application's
// client.
struct SyncProfile {
	login string
}

fn (j SyncProfile) handle(ctx context.Context) ! {
	httpclient.base_url('https://api.github.com').accept_json().ensure_successful().get(ctx,
		'/users/' + j.login)!
}

fn profile_routes(mut route routing.Router, _ &config.Config) {
	route.get('/profile', profile)
}

fn profile_app() &Client {
	return new(laravel.Options{
		root:   '/nonexistent-laravel-root'
		jobs:   [queue.job[SyncProfile]()]
		routes: laravel.Routes{
			web: profile_routes
		}
	}, Setup{})
}

fn test_each_application_has_its_own_fake() {
	for name in ['Taylor Otwell', 'Abigail Otwell', 'Jess Archer'] {
		client := profile_app()
		github := httpclienttest.new(client.context()).respond('api.github.com/users/*',
			httpclienttest.json({
			'name': name
		}))

		for _ in 0 .. 5 {
			client.get('/profile?login=x').assert_ok().assert_see(name)
		}

		github.assert_sent_count(5)
		github.assert_sent(fn (req &httpclienttest.Request) bool {
			return req.method == 'GET' && req.url == 'https://api.github.com/users/x'
				&& req.has_header('Authorization', 'Bearer secret')
		})
	}
}

struct Expected {
	url    string
	status int
	body   string
}

fn test_the_first_matching_pattern_answers() {
	client := profile_app()
	fake := httpclienttest.new(client.context()).respond('api.stripe.com/*', httpclienttest.json({
		'error': 'card_declined'
	}).with_status(402).with_header('X-Request-Id', 'abc')).respond('example.com/health',
		httpclienttest.status(503)).respond('example.com/users/*/posts', httpclienttest.text('posts')).respond('*',
		httpclienttest.text('Hello World'))

	for test in [
		Expected{'https://api.stripe.com/v1/charges', 402, '{"error":"card_declined"}'},
		Expected{'https://example.com/health/', 503, ''},
		Expected{'https://example.com/users/1/posts', 200, 'posts'},
		Expected{'https://example.com/users/1/posts/2', 200, 'Hello World'},
	] {
		res := httpclient.get(client.context(), test.url)!
		assert res.status == test.status && res.text() == test.body, '${test.url}: got ${res.status} ${res.text()}'
	}

	records := fake.recorded()
	first := records[0].response or { panic('no response') }
	assert first.header.get('X-Request-Id') == 'abc' && first.status == 402
}

fn test_patterns_match_the_url_with_its_escapes_decoded() {
	client := profile_app()
	httpclienttest.new(client.context()).respond('example.com/customers/vip@example.com',
		httpclienttest.text('vip')).respond('example.com/customers/*', httpclienttest.status(404))

	res := httpclient.url_parameters('email', 'vip@example.com').get(client.context(), 'https://example.com/customers/{email}')!

	assert res.status == 200 && res.text() == 'vip'
}

fn test_unmatched_requests_get_an_empty_ok_unless_prevented() {
	client := profile_app()
	httpclienttest.new(client.context())
	res := httpclient.get(client.context(), 'https://example.com')!
	assert res.status == 200 && res.body.len == 0

	other := profile_app()
	mut prevented := httpclienttest.new(other.context())
	prevented.prevent_stray_requests()
	httpclient.retry(3).post(other.context(), 'https://example.com/users') or {
		assert err is httpclient.NotFaked, err.msg()
		assert err.msg().contains('no fake matches POST https://example.com/users'), err.msg()
		prevented.assert_nothing_sent()
		return
	}
	assert false, 'want a stray request error'
}

fn test_allowed_stray_requests_reach_the_network() {
	mut server := httptest.new_server(fn (mut w httptest.ResponseWriter, r &httptest.Request) {
		w.write_string('real ' + r.body.bytestr())
	})!
	defer {
		server.close()
	}
	client := profile_app()
	mut fake := httpclienttest.new(client.context())
	fake.prevent_stray_requests().allow_stray_requests(server.url + '/*')

	res := httpclient.json('hi').post(client.context(), server.url + '/echo')!

	assert res.text() == 'real "hi"'
	fake.assert_sent(fn (req &httpclienttest.Request) bool {
		return req.body.bytestr() == '"hi"'
	})
}

fn test_sequences_answer_in_turn_and_retries_dont_wait() {
	client := profile_app()
	fake := httpclienttest.new(client.context()).respond('api.github.com/*', httpclienttest.sequence(httpclienttest.failed_connection(),
		httpclienttest.status(503), httpclienttest.json({
		'login': 'taylorotwell'
	})))

	started := time.now()
	res := httpclient.retry(3, time.minute).get(client.context(), 'https://api.github.com/user')!
	assert res.text() == '{"login":"taylorotwell"}'
	assert time.now() - started < 10 * time.second
	fake.assert_sent_count(3)
	records := fake.recorded()
	assert records[0].response == none
	second := records[1].response or { panic('no response') }
	assert second.status == 503

	httpclient.get(client.context(), 'https://api.github.com/user') or {
		assert err is httpclient.NotFaked && err.msg().contains('has no answers left'), err.msg()
		return
	}
	assert false, 'want the sequence to run out'
}

fn test_empty_sequences_may_keep_answering() {
	client := profile_app()
	mut seq := httpclienttest.sequence(httpclienttest.text('first'))
	seq.when_empty(httpclienttest.status(404))
	httpclienttest.new(client.context()).respond('*', seq)

	mut statuses := []int{}
	for _ in 0 .. 3 {
		res := httpclient.get(client.context(), 'https://example.com')!
		statuses << res.status
	}

	assert statuses == [200, 404, 404]
}

fn test_failed_connections_are_connection_errors() {
	client := profile_app()
	httpclienttest.new(client.context()).respond('api.github.com/*', httpclienttest.failed_connection())

	httpclient.get(client.context(), 'https://api.github.com/user') or {
		assert err is httpclient.ConnectionError, err.msg()
		if err is httpclient.ConnectionError {
			assert err.url == 'https://api.github.com/user'
		}
		return
	}
	assert false
}

fn test_answer_funcs_see_the_request() {
	client := profile_app()
	httpclienttest.new(client.context()).respond('api.example.com/*', httpclienttest.answer_func(fn (req &httpclienttest.Request) httpclienttest.Answer {
		if req.has_header('Authorization', 'Bearer secret') {
			return httpclienttest.status(200)
		}
		return httpclienttest.status(401)
	}))

	allowed := httpclient.token('secret').get(client.context(), 'https://api.example.com/user')!
	refused := httpclient.get(client.context(), 'https://api.example.com/user')!

	assert allowed.status == 200 && refused.status == 401
}

struct UserPayload {
	age int
}

fn test_requests_show_their_data() {
	app := profile_app()
	fake := httpclienttest.new(app.context())
	ctx := app.context()
	client := httpclient.base_url('https://example.com/v1')

	client.body('{"name":"Taylor","age":40}'.bytes(), 'application/json').post(ctx, '/users')!
	client.form(httpclient.values({
		'name': 'Sara'
	})).query(httpclient.values({
		'page': '2'
	})).post(ctx, '/users')!
	client.attach('report', httpclient.attach_data('%PDF'.bytes(), 'q3.pdf')).form(httpclient.values({
		'quarter': 'Q3'
	})).post(ctx, '/reports')!

	sent := fake.sent()
	decoded := sent[0].json[UserPayload]()!
	assert decoded.age == 40 && sent[0].data()['name'] == 'Taylor'
	assert sent[0].data()['age'] == '40'
	assert sent[1].url == 'https://example.com/v1/users?page=2' && sent[1].data()['name'] == 'Sara'
	assert sent[2].has_file('report', 'q3.pdf') && sent[2].data()['quarter'] == 'Q3'
		&& sent[2].files[0].contents.bytestr() == '%PDF'
		&& sent[2].files[0].content_type == 'application/pdf'
}

@[heap]
struct HttpFailures {
mut:
	mu   &sync.Mutex = sync.new_mutex()
	list []string
}

fn test_failed_assertions_list_the_requests() {
	client := profile_app()
	mut fake := httpclienttest.new(client.context())
	mut failures := &HttpFailures{}
	fake.report_to(fn [mut failures] (message string) {
		failures.mu.lock()
		failures.list << message
		failures.mu.unlock()
	})
	httpclient.get(client.context(), 'https://example.com/users')!
	httpclient.delete(client.context(), 'https://example.com/users/1')!

	fake.assert_sent(fn (req &httpclienttest.Request) bool {
		return req.method == 'POST'
	})
	fake.assert_not_sent(fn (req &httpclienttest.Request) bool {
		return req.method == 'DELETE'
	})
	fake.assert_sent_count(1)
	fake.assert_nothing_sent()

	sent := '  GET https://example.com/users\n  DELETE https://example.com/users/1'
	assert failures.list == [
		'httpclienttest: expected a matching request to be sent, but none was. Sent:\n' + sent,
		'httpclienttest: expected no matching request to be sent, but DELETE https://example.com/users/1 was. Sent:\n' +
			sent,
		'httpclienttest: expected 1 requests to be sent, but 2 were. Sent:\n' + sent,
		'httpclienttest: expected no requests to be sent, but 2 were. Sent:\n' + sent,
	]
}

@[heap]
struct Statuses {
mut:
	mu   &sync.Mutex = sync.new_mutex()
	list []int
}

fn test_the_applications_client_may_be_configured() {
	mut statuses := &Statuses{}
	client := new(laravel.Options{
		root:   '/nonexistent-laravel-root'
		http:   fn [mut statuses] (c httpclient.Client) httpclient.Client {
			return c.user_agent('Acme/1.0').after_response(fn [mut statuses] (res &httpclient.Response) {
				statuses.mu.lock()
				statuses.list << res.status
				statuses.mu.unlock()
			})
		}
		routes: laravel.Routes{
			web: profile_routes
		}
	}, Setup{})
	fake := httpclienttest.new(client.context()).respond('*', httpclienttest.json({
		'name': 'Taylor Otwell'
	}))

	client.get('/profile?login=taylor').assert_ok()

	fake.assert_sent(fn (req &httpclienttest.Request) bool {
		return req.has_header('User-Agent', 'Acme/1.0')
	})
	assert statuses.list == [200]
}

fn test_the_applications_client_names_laravel_v_as_its_user_agent() {
	client := profile_app()
	fake := httpclienttest.new(client.context())

	httpclient.get(client.context(), 'https://example.com')!

	fake.assert_sent(fn (req &httpclienttest.Request) bool {
		return req.has_header('User-Agent', 'Laravel-V/' + laravel.version)
	})
}

fn test_jobs_and_tests_send_with_the_applications_fake() {
	client := profile_app()
	github := httpclienttest.new(client.context()).respond('api.github.com/users/taylorotwell',
		httpclienttest.json({
		'login': 'taylorotwell'
	})).respond('api.github.com/users/missing', httpclienttest.status(404))

	queuetest.attempt(client.context(), SyncProfile{'taylorotwell'}, 1).assert_succeeded()
	queuetest.attempt(client.context(), SyncProfile{'missing'}, 1).assert_failed()
	res := httpclient.get(client.context(), 'https://api.github.com/users/taylorotwell')!
	assert res.status == 200

	github.assert_sent_count(3)
	github.assert_sent(fn (req &httpclienttest.Request) bool {
		return req.url == 'https://api.github.com/users/missing'
			&& req.has_header('Accept', 'application/json')
	})
}

fn test_streamed_fakes_carry_events() {
	client := profile_app()
	httpclienttest.new(client.context()).respond('api.openai.com/*', httpclienttest.text('data: Hel\n\ndata: lo!\n\ndata: [DONE]\n\n').with_header('Content-Type',
		'text/event-stream'))

	mut stream := httpclient.stream(client.context(), 'POST', 'https://api.openai.com/v1/chat/completions')!
	defer {
		stream.body.close()
	}
	mut data := []string{}
	mut events := httpclient.events(stream.body)
	for {
		event, ok := events.next()!
		if !ok {
			break
		}
		data << event.data
	}

	assert data == ['Hel', 'lo!', '[DONE]']
	assert stream.header.get('Content-Type') == 'text/event-stream'
}

fn test_faked_retries_stop_at_the_total_timeout_as_real_ones_do() {
	client := profile_app()
	fake := httpclienttest.new(client.context()).respond('*', httpclienttest.status(503).with_header('Retry-After',
		'2'))

	httpclient.ensure_successful().retry(5, 100 * time.millisecond).total_timeout(3 * time.second).get(client.context(),
		'https://example.com') or {
		// The first 2-second wait fits in 3 seconds, and a second one
		// doesn't.
		fake.assert_sent_count(2)
		return
	}
	assert false, 'the request succeeded, want the 503'
}

fn test_retry_after_reads_a_date_against_the_applications_clock() {
	client := profile_app()
	// A whole second, as the Go port's FreezeSecond makes it, since an
	// HTTP date has no fractions.
	client.travel_to(time.unix(time.now().unix() + 48 * 3600))
	fake := httpclienttest.new(client.context())
	ctx := client.context()
	later := time.unix(date.now(ctx).unix()).add(time.hour).http_header_string()
	fake.respond('example.com/date', httpclienttest.status(503).with_header('Retry-After', later)).respond('example.com/seconds',
		httpclienttest.status(429).with_header('Retry-After', '120')).respond('example.com/error',
		httpclienttest.status(500).with_header('Retry-After', '120'))

	for path, want in {
		'date':    time.hour
		'seconds': 2 * time.minute
	} {
		res := httpclient.get(ctx, 'https://example.com/' + path)!
		wait, ok := res.retry_after(ctx)
		assert ok && wait == want, '${path}: retry_after = ${wait}, ${ok}'
	}
	res := httpclient.get(ctx, 'https://example.com/error')!
	_, ok := res.retry_after(ctx)
	assert !ok
}

fn test_a_second_fake_fails_rather_than_replacing_the_first() {
	client := profile_app()
	github := httpclienttest.new(client.context()).respond('api.github.com/*', httpclienttest.text('github'))

	httpclienttest.try_new(client.context()) or {
		assert err.msg().contains('httpclienttest.new: the application under test has this kind of fake already')
			&& err.msg().contains('respond'), err.msg()
		res := httpclient.get(client.context(), 'https://api.github.com/user')!
		assert res.text() == 'github'
		github.assert_sent_count(1)
		return
	}
	assert false, 'the second fake was installed'
}
