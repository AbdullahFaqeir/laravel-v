module web

import math
import context
import laravel.validation

fn test_new_request_parses_and_decodes() {
	r := new_request('get', '/caf%C3%A9/menu?page=2&sort=new#top')
	assert r.method == 'GET'
	assert r.raw_path == '/caf%C3%A9/menu'
	assert r.path == '/café/menu'
	assert r.query_value('page') == '2'
	assert r.query_value('missing') == ''
}

fn test_path_values() {
	mut r := new_request('GET', '/posts/12')
	r.set_path_value('post', '12')
	assert r.path_value('post') == '12'
	assert r.path_value('other') == ''
	assert r.path_int('post')! == 12
	r.set_path_value('post', 'hello')
	r.path_int('post') or {
		assert err.code() == 404
		return
	}
	assert false
}

fn takes_context(ctx context.Context) string {
	v := ctx.value('tenant') or { return 'none' }
	if v is string {
		return v
	}
	return 'other'
}

fn test_a_request_is_a_context() {
	mut r := new_request('GET', '/')
	assert takes_context(r) == 'none'
	r.with_value('tenant', context.Any('acme'))
	assert takes_context(r) == 'acme'
}

fn test_parse_input_reads_forms_and_json() {
	mut form := new_request('POST', '/x?q=1')
	form.header.add_custom('Content-Type', 'application/x-www-form-urlencoded; charset=utf-8')!
	form.body = 'title=Hello+World&n=3'
	assert form.input('title') == 'Hello World'
	assert form.input('q') == '1'

	mut js := new_request('POST', '/x')
	js.header.add_custom('Content-Type', 'application/json')!
	js.body = '{"title":"Hi","n":3}'
	assert js.input('title') == 'Hi'
	assert js.input('n') == '3'
}

fn test_malformed_bodies_fail_with_400() {
	mut js := new_request('POST', '/x')
	js.header.add_custom('Content-Type', 'application/json')!
	js.body = '{"title":'
	js.parse_input() or {
		assert err.code() == 400
		assert err.msg() == 'The request body is not valid JSON.'
		return
	}
	assert false
}

fn accept(value string) Request {
	mut r := new_request('GET', '/')
	if value != '' {
		r.header.add_custom('Accept', value) or { panic(err) }
	}
	return r
}

fn test_accept_header_preferences() {
	assert accept('text/html, application/json;q=0.9').accepted() == ['text/html', 'application/json']
	assert accept('text/html;q=0.5, application/json').accepted() == ['application/json', 'text/html']
	assert accept('text/html;q=0, application/json').accepted() == ['application/json']
	assert accept('application/json').wants_json()
	assert accept('application/problem+json').wants_json()
	assert !accept('text/html, application/json').wants_json()
	assert !accept('').wants_json()
}

fn test_expects_json() {
	assert !accept('').expects_json()
	assert accept('application/json').expects_json()
	// an AJAX request expects JSON only when it accepts anything
	mut ajax := accept('')
	ajax.header.add_custom('X-Requested-With', 'XMLHttpRequest')!
	assert ajax.expects_json()
	mut ajax_html := accept('text/html')
	ajax_html.header.add_custom('X-Requested-With', 'XMLHttpRequest')!
	assert !ajax_html.expects_json()
	// a JSON route always answers errors as JSON
	mut api := accept('text/html')
	api.set_route(Route{
		json: true
	})
	assert api.expects_json()
}

fn test_path_is_and_wildcards() {
	r := new_request('GET', '/admin/users/7')
	assert r.path_is('admin/*')
	assert r.path_is('/admin/*/7')
	assert !r.path_is('admin')
	assert wildcard_match('a*c*e', 'abcde') && !wildcard_match('a*c*e', 'abcdf')
}

fn test_bearer_token() {
	mut r := new_request('GET', '/')
	r.header.add_custom('Authorization', 'Bearer abc123')!
	assert r.bearer_token() == 'abc123'
}

fn run_handler(h Handler, target string, accept_json bool) Response {
	mut r := new_request('GET', target)
	if accept_json {
		r.header.add_custom('Accept', 'application/json') or { panic(err) }
	}
	return respond(h, mut r)
}

fn test_failures_render_as_pages_or_json() {
	forbidden := fn (mut r Request) Response {
		return abort_with(403, 'Not your <post>')
	}
	page := run_handler(forbidden, '/', false)
	assert page.status == 403
	assert page.body.contains('Not your &lt;post&gt;')
	assert run_handler(forbidden, '/', true).body == '{"message":"Not your <post>"}'
	assert run_handler(fn (mut r Request) Response {
		return abort(404)
	}, '/', true).body == '{"message":"Not Found"}'
}

fn test_server_errors_hide_their_cause_but_chosen_ones_speak() {
	hidden := run_handler(fn (mut r Request) Response {
		return fail(error('database password is hunter2'))
	}, '/', true)
	assert hidden.status == 500
	assert hidden.body == '{"message":"Server Error"}'
	// a status the handler chose shows its own message
	chosen := run_handler(fn (mut r Request) Response {
		return abort_with(503, 'Back at noon')
	}, '/', true)
	assert chosen.status == 503 && chosen.body == '{"message":"Back at noon"}'
}

fn test_panics_become_500s() {
	res := run_handler(fn (mut r Request) Response {
		items := [1]
		return text(items[r.path.len + 5].str())
	}, '/', true)
	assert res.status == 500
	assert res.body == '{"message":"Server Error"}'
}

fn test_invalid_input_renders_field_errors() {
	res := run_handler(fn (mut r Request) Response {
		return fail(InputError{
			fields: [validation.FieldError{
				field:    'title'
				messages: ['The title field is required.']
			}]
		})
	}, '/', true)
	assert res.status == 422
	assert res.body == '{"errors":{"title":["The title field is required."]},"message":"The title field is required."}'
}

fn test_headers_on_a_failure_are_kept() {
	res := run_handler(fn (mut r Request) Response {
		return fail(HttpError{
			status:  429
			headers: {
				'Retry-After': '30'
			}
		}).with_header('X-Extra', '1')
	}, '/', true)
	assert res.status == 429
	assert res.header.get_custom('Retry-After') or { '' } == '30'
	assert res.header.get_custom('X-Extra') or { '' } == '1'
	assert res.body == '{"message":"Too Many Requests"}'
}

struct Tag {
	name string
}

fn (t Tag) handle(mut r Request, next Next) Response {
	res := next(mut r)
	return res.with_header('X-Order', (res.header.get_custom('X-Order') or { '' }) + t.name)
}

struct SeesStatus {}

fn (s SeesStatus) handle(mut r Request, next Next) Response {
	res := next(mut r)
	return res.with_header('X-Saw', '${res.status}:${res.body.len > 0}')
}

fn test_through_runs_first_middleware_outermost() {
	h := through(fn (mut r Request) Response {
		return text('ok')
	}, [Middleware(Tag{'a'}), Tag{'b'}])
	mut r := new_request('GET', '/')
	assert h(mut r).header.get_custom('X-Order') or { '' } == 'ba'
}

fn test_middleware_sees_a_finished_error_response() {
	h := through(fn (mut r Request) Response {
		return abort(404)
	}, [Middleware(SeesStatus{})])
	mut r := new_request('GET', '/')
	res := respond(h, mut r)
	// the 404 page was already rendered when the middleware saw it
	assert res.header.get_custom('X-Saw') or { '' } == '404:true'
}

fn test_middleware_func_and_type_identity() {
	m := middleware_func(fn (mut r Request, next Next) Response {
		return next(mut r).with_header('X-Robots-Tag', 'noindex')
	})
	h := through(fn (mut r Request) Response {
		return no_content()
	}, [m])
	mut r := new_request('GET', '/')
	res := h(mut r)
	assert res.status == 204
	assert res.header.get_custom('X-Robots-Tag') or { '' } == 'noindex'
	assert type_name_of(Tag{'a'}) == 'Tag'
	assert type_idx_of(Tag{'a'}) == type_idx_of(Tag{'b'})
	assert type_idx_of(Tag{'a'}) != type_idx_of(SeesStatus{})
}

fn test_response_helpers() {
	res := json({
		'laravel': '0.1.0'
	})
	assert res.body == '{"laravel":"0.1.0"}'
	assert res.header.get_custom('Content-Type') or { '' } == 'application/json'
	assert redirect('/login').status == 302
	assert redirect('/login').header.get_custom('Location') or { '' } == '/login'
	assert html('<p>x</p>').header.get_custom('Content-Type') or { '' } == 'text/html; charset=utf-8'
	assert text('x').with_status(201).status == 201
	// copies never share headers
	base := text('x')
	a := base.with_header('X-Test', '1')
	b := base.with_header('X-Test', '2')
	assert a.header.get_custom('X-Test') or { '' } == '1'
	assert b.header.get_custom('X-Test') or { '' } == '2'
	assert reason(419) == 'Page Expired' && reason(404) == 'Not Found'
}

// json writes as Go's json.Marshal does, and a value it can't write fails
// the response as the Go port's JSON does.
fn test_json_writes_as_go_s_json_marshal() {
	res := json({
		'b': '<a href="x">&</a>'
		'a': 'z'
	})
	assert res.body == '{"a":"z","b":"\\u003ca href=\\"x\\"\\u003e\\u0026\\u003c/a\\u003e"}'
	assert res.header.get_custom('Content-Type') or { '' } == 'application/json'
	failed := json(math.nan())
	assert failed.err or { error('') }.msg() == 'web: encoding a JSON response: json: unsupported value: NaN'
}

// Ported from the Go port's TestDeeplyNestedBracketKeysAreDropped: the
// query string keeps keys up to 64 bracket levels, as the body does.
fn test_the_query_string_drops_keys_nested_too_deep() {
	query := 'ok${'%5Ba%5D'.repeat(64)}=1&deep${'%5Ba%5D'.repeat(65)}=1&empty${'%5B%5D'.repeat(65)}=1&name=Taylor'
	mut r := new_request('GET', '/?${query}')
	mut names := r.query_data()!.keys()
	names.sort()
	assert names == ['name', 'ok']
}
