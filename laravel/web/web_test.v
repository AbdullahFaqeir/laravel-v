module web

fn test_new_request_parses_query() {
	r := new_request('get', '/posts?page=2&sort=new')
	assert r.method == 'GET'
	assert r.path == '/posts'
	assert r.query_value('page') == '2'
	assert r.query_value('missing') == ''
}

fn test_param_int_rejects_non_numbers_with_404() {
	mut r := new_request('GET', '/posts/x')
	r.params['post'] = '12'
	assert r.param_int('post')! == 12
	r.params['post'] = 'hello'
	r.param_int('post') or {
		assert err.code() == 404
		return
	}
	assert false
}

fn test_input_reads_form_json_and_query() {
	mut form := new_request('POST', '/x?q=1')
	form.header.add_custom('Content-Type', 'application/x-www-form-urlencoded')!
	form.body = 'title=Hello+World&n=3'
	assert form.input('title') == 'Hello World'
	assert form.input('q') == '1'

	mut js := new_request('POST', '/x')
	js.header.add_custom('Content-Type', 'application/json')!
	js.body = '{"title":"Hi","n":3}'
	assert js.input('title') == 'Hi'
	assert js.input('n') == '3'
}

fn test_json_expectations_and_bearer() {
	mut r := new_request('GET', '/')
	assert !r.expects_json()
	r.header.add_custom('Accept', 'application/json')!
	assert r.expects_json()
	r.header.add_custom('Authorization', 'Bearer abc123')!
	assert r.bearer_token() == 'abc123'
}

fn test_fail_keeps_http_statuses_and_hides_others() {
	assert abort(403).status == 403
	assert fail(error('db down')).status == 500
	res := abort_with(409, 'Already taken')
	if e := res.err {
		assert e.msg() == 'Already taken'
	} else {
		assert false
	}
}

struct Tag {
	name string
}

fn (t Tag) handle(mut r Request, next Next) Response {
	res := next(mut r)
	return res.with_header('X-Order', (res.header.get_custom('X-Order') or { '' }) + t.name)
}

fn test_pipeline_runs_first_middleware_outermost() ! {
	h := pipeline([Middleware(Tag{'a'}), Tag{'b'}], fn (mut r Request) Response {
		return text('ok')
	})
	mut r := new_request('GET', '/')
	// responses travel back out: b wraps first, then a
	assert h(mut r).header.get_custom('X-Order')? == 'ba'
}

fn test_json_response() ! {
	res := json({
		'laravel': '0.1.0'
	})
	assert res.body == '{"laravel":"0.1.0"}'
	assert res.header.get_custom('Content-Type')? == 'application/json'
}
