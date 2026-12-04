// Module laraveltest sends requests to an application in-process and makes
// assertions about the responses. Each client builds its own application,
// so tests never share state.
module laraveltest

import context
import json2
import laravel
import laravel.console
import laravel.db
import laravel.web

@[params]
pub struct Setup {
pub:
	env map[string]string // overrides on top of .env.testing / .env
	// refresh_database gives the test a database of its own, built by your
	// migrations: a new SQLite database in memory. Tests never touch the
	// database DATABASE_URL names in .env, unless env sets one here.
	refresh_database bool
}

@[heap]
pub struct Client {
pub mut:
	app &laravel.Application = unsafe { nil }
}

// new builds the application from opts for a test. A startup problem fails
// the test with every problem listed.
pub fn new(opts laravel.Options, setup Setup) &Client {
	mut env := opts.env.clone()
	for k, v in setup.env {
		env[k] = v
	}
	if setup.refresh_database && 'DATABASE_URL' !in env {
		env['DATABASE_URL'] = 'sqlite::memory:'
	}
	app := laravel.new(laravel.Options{
		...opts
		env:     env
		testing: true
	}) or { panic(err.msg()) }
	if setup.refresh_database {
		app.migrate(app.context()) or { panic(err.msg()) }
	}
	return &Client{
		app: app
	}
}

pub fn (c &Client) context() context.Context {
	return c.app.context()
}

@[params]
pub struct RequestOptions {
pub:
	headers map[string]string
	body    string
}

pub fn (c &Client) request(method string, target string, opts RequestOptions) TestResponse {
	mut r := web.new_request(method, target)
	for k, v in opts.headers {
		r.header.add_custom(k, v) or {}
	}
	r.body = opts.body
	mut res := c.app.handle(mut r)
	if method.to_upper() == 'HEAD' {
		res.body = ''
	}
	return TestResponse{
		res:    res
		method: method
		target: target
	}
}

pub fn (c &Client) get(target string, opts RequestOptions) TestResponse {
	return c.request('GET', target, opts)
}

pub fn (c &Client) get_json(target string) TestResponse {
	return c.request('GET', target, headers: {
		'Accept': 'application/json'
	})
}

pub fn (c &Client) post(target string, form map[string]string) TestResponse {
	return c.request('POST', target,
		headers: {
			'Content-Type': 'application/x-www-form-urlencoded'
		}
		body:    encode_form(form)
	)
}

pub fn (c &Client) post_json[T](target string, data T) TestResponse {
	return c.request('POST', target,
		headers: {
			'Content-Type': 'application/json'
			'Accept':       'application/json'
		}
		body:    json2.encode(data)
	)
}

pub fn (c &Client) put(target string, form map[string]string) TestResponse {
	return c.request('PUT', target,
		headers: {
			'Content-Type': 'application/x-www-form-urlencoded'
		}
		body:    encode_form(form)
	)
}

pub fn (c &Client) delete(target string) TestResponse {
	return c.request('DELETE', target)
}

fn encode_form(form map[string]string) string {
	mut parts := []string{}
	mut keys := form.keys()
	keys.sort()
	for k in keys {
		parts << '${query_escape(k)}=${query_escape(form[k])}'
	}
	return parts.join('&')
}

fn query_escape(s string) string {
	mut out := []u8{}
	for ch in s.bytes() {
		if ch.is_letter() || ch.is_digit() || ch in [`-`, `_`, `.`, `~`] {
			out << ch
		} else if ch == ` ` {
			out << `+`
		} else {
			out << '%${ch.hex().to_upper()}'.bytes()
		}
	}
	return out.bytestr()
}

// seed runs the application's seeders, or only the one you name.
pub fn (c &Client) seed(only string) &Client {
	c.app.seed(c.context(), only) or { panic(err.msg()) }
	return c
}

fn matching(table string, values db.Values) db.Query {
	mut q := db.table(table)
	for column, value in values {
		q = q.where_eq(column, value)
	}
	return q
}

fn describe(values db.Values) string {
	mut keys := values.keys()
	keys.sort()
	return keys.map('${it}=${(values[it] or { db.null }).string_or('NULL')}').join(', ')
}

// assert_database_has checks that a table has a row with these values.
pub fn (c &Client) assert_database_has(table string, values db.Values) &Client {
	found := matching(table, values).exists(c.context()) or { panic(err.msg()) }
	if !found {
		panic('expected the ${table} table to have a row with ${describe(values)}')
	}
	return c
}

// assert_database_missing checks that a table has no row with these values.
pub fn (c &Client) assert_database_missing(table string, values db.Values) &Client {
	found := matching(table, values).exists(c.context()) or { panic(err.msg()) }
	if found {
		panic('expected the ${table} table to have no row with ${describe(values)}')
	}
	return c
}

// assert_database_count checks how many rows a table has.
pub fn (c &Client) assert_database_count(table string, count i64) &Client {
	found := db.table(table).count(c.context()) or { panic(err.msg()) }
	if found != count {
		panic('expected the ${table} table to have ${count} rows, it has ${found}')
	}
	return c
}

// command runs a console command and captures its output.
pub fn (c &Client) command(words ...string) CommandResult {
	mut app := c.app
	name := if words.len > 0 { words[0] } else { 'list' }
	mut con := console.parse(if words.len > 1 { words[1..] } else { []string{} })
	con.capture = true
	code := app.run_command(name, mut con)
	return CommandResult{
		code:   code
		output: con.output()
		errors: con.error_output()
	}
}

pub struct CommandResult {
pub:
	code   int
	output string
	errors string
}

pub fn (r CommandResult) assert_successful() CommandResult {
	if r.code != 0 {
		panic('expected the command to succeed, it exited with ${r.code}: ${r.errors}')
	}
	return r
}

pub fn (r CommandResult) assert_failed() CommandResult {
	if r.code == 0 {
		panic('expected the command to fail, it succeeded')
	}
	return r
}

pub fn (r CommandResult) assert_output_contains(s string) CommandResult {
	if !r.output.contains(s) {
		panic('expected the command output to contain "${s}", got:\n${r.output}')
	}
	return r
}

// TestResponse wraps a response with assertions that panic with a readable
// message, which fails the calling test.
pub struct TestResponse {
pub:
	res    web.Response
	method string
	target string
}

fn (t TestResponse) fail(msg string) {
	panic('${t.method} ${t.target}: ${msg}\nbody: ${t.res.body.limit(500)}')
}

pub fn (t TestResponse) status() int {
	return t.res.status
}

pub fn (t TestResponse) body() string {
	return t.res.body
}

pub fn (t TestResponse) header(name string) string {
	return t.res.header.get_custom(name) or { '' }
}

pub fn (t TestResponse) assert_status(code int) TestResponse {
	if t.res.status != code {
		t.fail('expected status ${code}, got ${t.res.status}')
	}
	return t
}

pub fn (t TestResponse) assert_ok() TestResponse {
	return t.assert_status(200)
}

pub fn (t TestResponse) assert_not_found() TestResponse {
	return t.assert_status(404)
}

pub fn (t TestResponse) assert_redirect(to string) TestResponse {
	if t.res.status < 300 || t.res.status >= 400 {
		t.fail('expected a redirect, got status ${t.res.status}')
	}
	if to != '' && t.header('Location') != to {
		t.fail('expected a redirect to ${to}, got ${t.header('Location')}')
	}
	return t
}

pub fn (t TestResponse) assert_see(text string) TestResponse {
	if !t.res.body.contains(text) {
		t.fail('expected the body to contain "${text}"')
	}
	return t
}

pub fn (t TestResponse) assert_dont_see(text string) TestResponse {
	if t.res.body.contains(text) {
		t.fail('expected the body not to contain "${text}"')
	}
	return t
}

pub fn (t TestResponse) assert_header(name string, value string) TestResponse {
	if t.header(name) != value {
		t.fail('expected header ${name} to be "${value}", got "${t.header(name)}"')
	}
	return t
}

// assert_json checks that the body equals the JSON encoding of want, ignoring
// key order and whitespace.
pub fn (t TestResponse) assert_json[T](want T) TestResponse {
	expected := json2.decode[json2.Any](json2.encode(want)) or {
		t.fail('cannot encode the expected value: ${err}')
		return t
	}
	got := json2.decode[json2.Any](t.res.body) or {
		t.fail('the body is not valid JSON: ${err}')
		return t
	}
	if canonical(got) != canonical(expected) {
		t.fail('expected JSON ${canonical(expected)}, got ${canonical(got)}')
	}
	return t
}

// canonical renders JSON with sorted keys so equal documents compare equal.
fn canonical(v json2.Any) string {
	match v {
		map[string]json2.Any {
			mut keys := v.keys()
			keys.sort()
			return '{' + keys.map(json2.encode(it) + ':' + canonical(v[it] or { json2.Any('') })).join(',') + '}'
		}
		[]json2.Any {
			return '[' + v.map(canonical(it)).join(',') + ']'
		}
		else {
			return json2.encode(v)
		}
	}
}
