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
	// refresh_database gives the test a database built by your migrations,
	// and runs the test in a transaction that is never committed, so what
	// it writes is gone when it ends. Tests never use the database that
	// DATABASE_URL names, since they would change your development data:
	// on SQLite each client gets a new database in memory, and on
	// PostgreSQL, MySQL and MariaDB each test program borrows a numbered
	// copy beside yours, such as laravel_test_1, which it creates when it
	// must and rebuilds when the tests change. A DATABASE_URL in env here
	// is used as it is, after running its pending migrations.
	refresh_database bool
	// seed_once runs the seeders it names, or every seeder when it names
	// none (as db:seed does), once whenever refresh_database rebuilds the
	// test program's copy of the database:
	//
	//	client := laraveltest.new(bootstrap.options(), refresh_database: true, seed_once: ['roles'])
	//
	// Their rows are committed into the copy, so every test starts with
	// them, and the seeders run again only when the tests change. Since the
	// copy is seeded once, give every test of a program the same seed_once,
	// such as in a shared helper: a test that names other seeders fails, as
	// does one without refresh_database. On SQLite, or with a DATABASE_URL
	// in env, the seeders run inside each test's transaction instead.
	seed_once ?[]string
	// keep_clients leaves the clients made before this one open. On a
	// server database, a new client otherwise ends the earlier ones of the
	// test program, whose open transactions would hold locks the new test
	// waits for. Set it for a test that uses two clients at once.
	keep_clients bool
}

@[heap]
pub struct Client {
pub mut:
	app &laravel.Application = unsafe { nil }
mut:
	tx     &db.Transaction = unsafe { nil }
	closed bool
}

// new builds the application from opts for a test. A startup problem fails
// the test with every problem listed.
pub fn new(opts laravel.Options, setup Setup) &Client {
	return try_new(opts, setup) or { panic(err.msg()) }
}

// try_new is new, returning what stops the client being built, such as a
// startup problem or a test database it can't prepare, instead of failing
// the test. A test of your own test helpers can check that message.
pub fn try_new(opts laravel.Options, setup Setup) !&Client {
	mut env := opts.env.clone()
	for k, v in setup.env {
		env[k] = v
	}
	mut on_server := false
	mut seeded_once := false
	if _ := setup.seed_once {
		if !setup.refresh_database {
			return error('laraveltest: seed_once seeds the test database, so set refresh_database too')
		}
	}
	if setup.refresh_database {
		// A database the test names itself is used as it is.
		named := 'DATABASE_URL' in setup.env
		configured := if named { setup.env['DATABASE_URL'] } else { configured_database_url(opts, env) }
		scheme := configured.all_before(':').to_lower()
		if configured == '' || scheme == 'sqlite' {
			if !named {
				env['DATABASE_URL'] = 'sqlite::memory:'
			}
		} else {
			on_server = true
			if !setup.keep_clients {
				end_earlier_clients()
			}
			if named {
				migrate_once(configured, opts, env) or {
					return error('laraveltest: preparing the test database: ${err.msg()}')
				}
			} else {
				env['DATABASE_URL'] = claim_copy(configured, opts, env, setup.seed_once) or {
					return error('laraveltest: preparing the test database: ${err.msg()}')
				}
				seeded_once = true
			}
		}
	}
	mut app := laravel.new(laravel.Options{
		...opts
		env:     env
		testing: true
	})!
	mut client := &Client{
		app: app
	}
	if setup.refresh_database {
		if !on_server {
			app.migrate(app.context()) or {
				app.close()
				return error('laraveltest: migrating the test database: ${err.msg()}')
			}
		}
		client.tx = in_transaction(mut app) or {
			app.close()
			return error('laraveltest: beginning the test\'s transaction: ${err.msg()}')
		}
		if on_server {
			remember_client(client)
		}
		if names := setup.seed_once {
			if !seeded_once {
				app.seed(app.context(), ...names) or {
					client.close()
					return error('laraveltest: seeding the test database: ${err.msg()}')
				}
			}
		}
	}
	return client
}

// close ends the client: it rolls back the test's transaction and closes
// the application's database connections. The test program ends every
// client when it exits, so call it only to end one sooner.
pub fn (mut c Client) close() {
	if c.closed {
		return
	}
	c.closed = true
	if c.tx != unsafe { nil } {
		c.tx.rollback() or {}
	}
	c.app.close()
}

pub fn (c &Client) context() context.Context {
	return c.app.context()
}

// swap registers a service in place of the application's T, and returns
// it, so a test can make assertions on a fake:
//
//	stripe := client.swap(stripe.fake())
//	client.post('/checkout').assert_redirect('/orders')
//	stripe.assert_charged(2_000)
//
// After a swap, everything that resolves the service receives the
// replacement: handlers, middleware, commands and factories. Services
// already built with the original keep the original, so swap a service
// before you send the requests that use it.
pub fn (c &Client) swap[T](service &T) &T {
	mut services := c.app.container()
	services.insert[T](service)
	return service
}

// swap_as registers a service in place of the application's service
// under the interface I. Keep your own reference to the fake to make
// assertions on it.
pub fn (c &Client) swap_as[I](service I) &Client {
	mut services := c.app.container()
	services.insert_as[I](service)
	return c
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

// seed runs the seeders you name, or every seeder when you name none, as
// db:seed does.
pub fn (c &Client) seed(names ...string) &Client {
	c.app.seed(c.context(), ...names) or { panic(err.msg()) }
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

// assert_database_empty checks that a table has no rows.
pub fn (c &Client) assert_database_empty(table string) &Client {
	return c.assert_database_count(table, 0)
}

// split_line splits a command line into words, as a shell does: quotes
// keep the spaces inside them.
fn split_line(line string) ![]string {
	mut words := []string{}
	mut word := []u8{}
	mut quoted := u8(0)
	mut started := false
	for ch in line.bytes() {
		if quoted != 0 {
			if ch == quoted {
				quoted = 0
			} else {
				word << ch
			}
		} else if ch == `'` || ch == `"` {
			quoted = ch
			started = true
		} else if ch == ` ` || ch == `\t` {
			if started || word.len > 0 {
				words << word.bytestr()
				word = []u8{}
				started = false
			}
		} else {
			word << ch
		}
	}
	if quoted != 0 {
		return error('the command line `${line}` has a quote that never closes')
	}
	if started || word.len > 0 {
		words << word.bytestr()
	}
	return words
}

// command runs a console command, written as you would type it, and
// captures what it prints:
//
//	client.command('migrate:status --database=reporting').assert_successful()
pub fn (c &Client) command(line string) CommandResult {
	words := split_line(line) or { panic(err.msg()) }
	return c.command_args(words)
}

// command_args runs a console command from its words: the name, then its
// arguments and options.
pub fn (c &Client) command_args(words []string) CommandResult {
	mut app := c.app
	name := if words.len > 0 { words[0] } else { 'list' }
	mut con := console.parse(if words.len > 1 { words[1..] } else { []string{} })
	con.capture = true
	code := app.run_command(name, mut con)
	return CommandResult{
		code:   code
		stdout: con.output()
		stderr: con.error_output()
	}
}

// CommandResult is what a command printed and how it ended.
pub struct CommandResult {
pub:
	code int
	// stdout holds the command's results: its lines and tables.
	stdout string
	// stderr holds the command's messages: what it did, and what failed.
	stderr string
}

pub fn (r CommandResult) assert_successful() CommandResult {
	return r.assert_exit_code(0)
}

pub fn (r CommandResult) assert_failed() CommandResult {
	if r.code == 0 {
		panic('expected the command to fail, it succeeded\nstdout:\n${r.stdout}\nstderr:\n${r.stderr}')
	}
	return r
}

pub fn (r CommandResult) assert_exit_code(code int) CommandResult {
	if r.code != code {
		panic('expected the command to exit with ${code}, it exited with ${r.code}\nstdout:\n${r.stdout}\nstderr:\n${r.stderr}')
	}
	return r
}

// assert_output_contains checks the command's results on standard output.
pub fn (r CommandResult) assert_output_contains(s string) CommandResult {
	if !r.stdout.contains(s) {
		panic('expected the command\'s output to contain "${s}", got:\n${r.stdout}')
	}
	return r
}

pub fn (r CommandResult) assert_output_missing(s string) CommandResult {
	if r.stdout.contains(s) {
		panic('expected the command\'s output not to contain "${s}", got:\n${r.stdout}')
	}
	return r
}

// assert_error_output checks that the command's messages on standard error
// are exactly s.
pub fn (r CommandResult) assert_error_output(s string) CommandResult {
	if r.stderr != s {
		panic('expected the command\'s error output to be "${s}", got:\n${r.stderr}')
	}
	return r
}

// assert_error_output_contains checks the command's messages on standard
// error, such as "2 migrations ran." or what failed.
pub fn (r CommandResult) assert_error_output_contains(s string) CommandResult {
	if !r.stderr.contains(s) {
		panic('expected the command\'s error output to contain "${s}", got:\n${r.stderr}')
	}
	return r
}

pub fn (r CommandResult) assert_error_output_missing(s string) CommandResult {
	if r.stderr.contains(s) {
		panic('expected the command\'s error output not to contain "${s}", got:\n${r.stderr}')
	}
	return r
}

pub fn (r CommandResult) assert_no_output() CommandResult {
	if r.stdout != '' || r.stderr != '' {
		panic('expected the command to print nothing\nstdout:\n${r.stdout}\nstderr:\n${r.stderr}')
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

// assert_no_content checks for a 204 No Content with an empty body.
pub fn (t TestResponse) assert_no_content() TestResponse {
	if t.res.status != 204 || t.res.body != '' {
		t.fail('want status 204 No Content with an empty body, got ${t.res.status}')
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
