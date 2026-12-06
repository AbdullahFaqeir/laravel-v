// Module laraveltest sends requests to an application in-process and makes
// assertions about the responses. Each client builds its own application,
// so tests never share state.
module laraveltest

import context
import sync
import time
import json2
import laravel
import laravel.auth
import laravel.auth.social
import laravel.cache
import laravel.feature
import laravel.foundation
import laravel.console
import laravel.cookie
import laravel.crypt
import laravel.date
import laravel.db
import laravel.model
import laravel.factory
import laravel.hash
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
	// faker is the faker the client's factories draw from, with the
	// application's clock and hasher. Give the clients of one test the same
	// one, so their unique values don't repeat, and seed it so a failing
	// test makes the same values when it runs again:
	//
	//	fake := &factory.Faker{seed: 7}
	//	first := laraveltest.new(opts, faker: fake)
	//
	// Without it, each client has its own, with a random seed. (The Go port
	// shares one faker among a test's clients, seeded from the test's
	// name, which V doesn't give a test.)
	faker &factory.Faker = unsafe { nil }
	// keep_clients leaves the clients made before this one open. On a
	// server database, a new client otherwise ends the earlier ones of the
	// test program, whose open transactions would hold locks the new test
	// waits for. Set it for a test that uses two clients at once.
	keep_clients bool
	// fake_disks replaces the disks it names with local ones in new
	// temporary directories, so tests never read or change real storage:
	//
	//	client := laraveltest.new(bootstrap.options(), fake_disks: ['public'])
	//
	// An empty list fakes the default disk, the one FILESYSTEM_DISK names.
	// Faked local disks keep their mount and visibility; faked S3 disks
	// become public and serve files at /<name>; faked Laravel Cloud buckets
	// also mount at /<name>, a private one serving files only through
	// temporary URLs. It runs after Options.configure, so it fakes the
	// disks configure adds, and a name that isn't a disk fails the test.
	fake_disks ?[]string
}

@[heap]
pub struct Client {
pub mut:
	app &laravel.Application = unsafe { nil }
mut:
	tx     &db.Transaction = unsafe { nil }
	closed bool
	faker  &factory.Faker = unsafe { nil }
	// jar holds the cookies responses set, as a browser does; every client
	// made from this one shares it.
	jar &Jar = &Jar{}
	// plain are the cookies with_cookie sends as they are, escaped.
	plain map[string]string
	// headers go with every request that doesn't set them itself.
	headers map[string]string
	// contexts change every request's context, as acting_as does.
	contexts []fn (context.Context) context.Context
	// disk_dirs are the directories of the disks fake_disks made.
	disk_dirs []string
}

// with_context returns a copy of c whose requests' contexts change, as
// change makes them.
pub fn (c &Client) with_context(change fn (ctx context.Context) context.Context) &Client {
	mut clone := &Client{
		...*c
		contexts: c.contexts.clone()
	}
	clone.contexts << change
	return clone
}

// fake_social returns a copy of c whose social logins with provider are
// faked with social.fake: redirects go to
// https://social.fake/{provider}/authorize, and social.user in the
// callback returns profile:
//
//	google := client.fake_social(social.google, social.Profile{id: 'google-123', email: 'taylor@laravel.com', email_verified: true})
pub fn (c &Client) fake_social(provider string, profile social.Profile) &Client {
	return c.with_context(fn [provider, profile] (ctx context.Context) context.Context {
		return social.fake(ctx, provider, profile)
	})
}

// fake_social_denied returns a copy of c whose social logins with
// provider fail with social.denied, as if the user cancelled at the
// provider.
pub fn (c &Client) fake_social_denied(provider string) &Client {
	return c.with_context(fn [provider] (ctx context.Context) context.Context {
		return social.fake_denied(ctx, provider)
	})
}

// acting_as returns a copy of c whose requests are made as the user, past
// the session and request guards.
pub fn (c &Client) acting_as[U](u U) &Client {
	mut clone := &Client{
		...*c
		contexts: c.contexts.clone()
	}
	clone.contexts << fn [u] [U](ctx context.Context) context.Context {
		return auth.with_user(ctx, u)
	}
	return clone
}

// with_token returns a copy of c that sends a bearer token.
pub fn (c &Client) with_token(token string) &Client {
	return c.with_header('Authorization', 'Bearer ${token}')
}

// with_header returns a copy of c that sends a header with every request.
pub fn (c &Client) with_header(name string, value string) &Client {
	mut clone := &Client{
		...*c
		headers: c.headers.clone()
	}
	clone.headers[name] = value
	return clone
}

// Jar holds the cookies responses set, escaped, as a browser holds them.
@[heap]
pub struct Jar {
mut:
	mu      &sync.Mutex = sync.new_mutex()
	cookies map[string]string
}

fn (mut j Jar) all() map[string]string {
	j.mu.lock()
	defer {
		j.mu.unlock()
	}
	return j.cookies.clone()
}

fn (mut j Jar) set(name string, value string) {
	j.mu.lock()
	j.cookies[name] = value
	j.mu.unlock()
}

// keep stores the cookies a response sets, and drops those it removes.
fn (mut j Jar) keep(set []cookie.Cookie) {
	j.mu.lock()
	defer {
		j.mu.unlock()
	}
	for c in set {
		if removes(c) {
			j.cookies.delete(c.name)
		} else {
			j.cookies[c.name] = c.value
		}
	}
}

// removes reports whether a cookie a response sets tells the browser to
// remove it.
fn removes(c cookie.Cookie) bool {
	return c.max_age < 0 || (c.max_age == 0 && c.expires.year > 1
		&& c.expires.unix() <= time.now().unix())
}

// with_cookie returns a copy of c that sends a cookie with a plain value
// on every request; handlers read it as given, without decryption. The
// copy shares the cookies responses set with c.
pub fn (c &Client) with_cookie(name string, value string) &Client {
	mut clone := &Client{
		...*c
		plain: c.plain.clone()
	}
	clone.plain[name] = cookie.escape(value)
	return clone
}

// set_cookie puts a cookie in the shared jar, as if a response had set
// it; middleware reads it as a browser's, so pass an encrypted value for
// an encrypted cookie.
pub fn (c &Client) set_cookie(name string, value string) {
	mut j := c.jar
	j.set(name, cookie.escape(value))
}

// new_browser returns a client of the same application with an empty
// cookie jar, as a second browser in the same test.
pub fn (c &Client) new_browser() &Client {
	return &Client{
		...*c
		jar:     &Jar{}
		plain:   map[string]string{}
		headers: {
			'Sec-Fetch-Site': 'same-origin'
		}
	}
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
	// A test runs in the testing environment unless it names another, as
	// the Go port's laraveltest makes it, whatever .env says.
	if 'APP_ENV' !in env {
		env['APP_ENV'] = 'testing'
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
	faked := &FakedDisks{}
	mut configured_opts := opts
	if names := setup.fake_disks {
		configured_opts = fake_disks(opts, names, faked)
	}
	mut app := laravel.new(laravel.Options{
		...configured_opts
		env:     env
		testing: true
	}) or {
		remove_faked_disks(faked.dirs)
		return err
	}
	if faked.missing != '' {
		app.close()
		remove_faked_disks(faked.dirs)
		return error("laraveltest: there's no disk named ${faked.missing} to fake in config.filesystems.disks")
	}
	app_ctx := app.context()
	base := if setup.faker != unsafe { nil } { setup.faker } else { &factory.Faker{} }
	mut client := &Client{
		// A browser sends Sec-Fetch-Site, so a test's forms pass the CSRF
		// check as a page of the application's own would.
		headers: {
			'Sec-Fetch-Site': 'same-origin'
		}
		app:       app
		disk_dirs: faked.dirs.clone()
		faker: base.with(fn [app_ctx] () time.Time {
			return date.now(app_ctx)
		}, hash.from(app_ctx))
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
	remove_faked_disks(c.disk_dirs)
}

// context returns the application's context, with the client's faker for
// the factories it runs.
pub fn (c &Client) context() context.Context {
	return factory.with_faker(foundation.with_unit(feature.fresh(cache.with_memos(c.app.context()))), c.faker)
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
	// ip is the client's address; 127.0.0.1 when empty.
	ip string
}

pub fn (c &Client) request(method string, target_in string, opts RequestOptions) TestResponse {
	// A full URL, such as a temporary URL, is sent to its host, as Go's
	// httptest.NewRequest does.
	mut target := target_in
	mut host := ''
	mut scheme := ''
	if target.starts_with('http://') || target.starts_with('https://') {
		scheme = target.all_before('://')
		rest := target.all_after('://')
		host = rest.all_before('/').all_before('?')
		target = rest[host.len..]
		if !target.starts_with('/') {
			target = '/' + target
		}
	}
	mut r := web.new_request(method, target)
	if host != '' {
		r.header.add_custom('Host', host) or {}
		r.scheme = scheme
	}
	for k, v in opts.headers {
		r.header.add_custom(k, v) or {}
	}
	for k, v in c.headers {
		if k !in opts.headers {
			r.header.add_custom(k, v) or {}
		}
	}
	r.body = opts.body
	r.ip = if opts.ip != '' { opts.ip } else { '127.0.0.1' }
	mut jar := c.jar
	mut sent := jar.all()
	for name, value in c.plain {
		sent[name] = value
	}
	given := cookie.read_cookies(r.header.custom_values('Cookie')).map(it.name)
	mut plain := []string{}
	mut pairs := []string{}
	mut names := sent.keys()
	names.sort()
	for name in names {
		if name in given {
			continue
		}
		pairs << '${name}=${sent[name]}'
		if name in c.plain {
			plain << name
		}
	}
	if pairs.len > 0 {
		r.header.add_custom('Cookie', pairs.join('; ')) or {}
	}
	r.set_plain_cookies(plain)
	r.context_changes = c.contexts.clone()
	mut res := c.app.handle(mut r)
	if method.to_upper() == 'HEAD' {
		res.body = ''
	}
	mut set := []cookie.Cookie{}
	for line in res.header.custom_values('Set-Cookie') {
		if parsed := cookie.parse_set_cookie(line) {
			set << parsed
		}
	}
	jar.keep(set)
	return TestResponse{
		res:     res
		method:  method
		target:  target
		cookies: set
		ctx:     r.ctx
		request: r
		client:  c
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

pub fn (c &Client) patch(target string, form map[string]string) TestResponse {
	return c.request('PATCH', target,
		headers: {
			'Content-Type': 'application/x-www-form-urlencoded'
		}
		body:    encode_form(form)
	)
}

pub fn (c &Client) delete(target string) TestResponse {
	return c.request('DELETE', target)
}

pub fn (c &Client) head(target string) TestResponse {
	return c.request('HEAD', target)
}

// UploadFile is a file for Client.upload: the field it's sent as, the
// name the client gives it and its bytes.
pub struct UploadFile {
pub:
	field   string
	name    string
	content string
}

// upload POSTs fields and files to target as multipart/form-data, as a
// browser's form with file inputs sends them.
pub fn (c &Client) upload(target string, fields map[string]string, files ...UploadFile) TestResponse {
	boundary := 'laraveltest-boundary-0123456789'
	mut body := ''
	mut names := fields.keys()
	names.sort()
	for name in names {
		body += '--${boundary}\r\nContent-Disposition: form-data; name="${escape_quotes(name)}"\r\n\r\n${fields[name]}\r\n'
	}
	for f in files {
		body += '--${boundary}\r\nContent-Disposition: form-data; name="${escape_quotes(f.field)}"; filename="${escape_quotes(f.name)}"\r\nContent-Type: application/octet-stream\r\n\r\n${f.content}\r\n'
	}
	body += '--${boundary}--\r\n'
	return c.request('POST', target,
		headers: {
			'Content-Type': 'multipart/form-data; boundary=${boundary}'
		}
		body:    body
	)
}

// escape_quotes escapes a multipart field or file name as Go's
// mime/multipart does.
fn escape_quotes(s string) string {
	return s.replace('\\', '\\\\').replace('"', '\\"')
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
	// cookies are the cookies the response set, as sent.
	cookies []cookie.Cookie
	ctx     context.Context = context.background()
	// request is the request as the application handled it, with its
	// session.
	request web.Request
	// client made the request, for reloads.
	client &Client = unsafe { nil }
}

// cookie returns the last cookie the response set under name, its value
// unescaped and, when the route encrypts cookies, decrypted.
pub fn (t TestResponse) cookie(name string) ?cookie.Cookie {
	for i := t.cookies.len - 1; i >= 0; i-- {
		set := t.cookies[i]
		if set.name != name {
			continue
		}
		mut plain := set
		plain.value = cookie.unescape(set.value)
		if encrypter := crypt.from(t.ctx) {
			if value := cookie.decrypt(encrypter, name, plain.value) {
				plain.value = value
			}
		}
		return plain
	}
	return none
}

// assert_cookie fails unless the response sets the cookie to value,
// comparing the decrypted value when it is encrypted.
pub fn (t TestResponse) assert_cookie(name string, value string) TestResponse {
	set := t.cookie(name) or {
		t.fail('the response doesn\'t set the cookie "${name}"')
		return t
	}
	if removes(set) {
		t.fail('the response removes the cookie "${name}", want it set to "${value}"')
	} else if set.value != value {
		t.fail('the cookie "${name}" is "${set.value}", want "${value}"')
	}
	return t
}

// assert_cookie_expired fails unless the response removes the cookie.
pub fn (t TestResponse) assert_cookie_expired(name string) TestResponse {
	set := t.cookie(name) or {
		t.fail('the response doesn\'t mention the cookie "${name}", want it removed')
		return t
	}
	if !removes(set) {
		t.fail('the response sets the cookie "${name}", want it removed')
	}
	return t
}

// assert_cookie_present fails unless the response sets the cookie to any
// value that isn't expired.
pub fn (t TestResponse) assert_cookie_present(name string) TestResponse {
	set := t.cookie(name) or {
		t.fail('the response doesn\'t set the cookie "${name}"')
		return t
	}
	if removes(set) {
		t.fail('the response removes the cookie "${name}", want it set')
	}
	return t
}

// assert_cookie_missing fails if the response sets or removes the cookie.
pub fn (t TestResponse) assert_cookie_missing(name string) TestResponse {
	if _ := t.cookie(name) {
		t.fail('the response sets the cookie "${name}", want it missing')
	}
	return t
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
	got := t.header('Location')
	if to != '' && got != to && path_of(got) != to {
		t.fail('expected a redirect to ${to}, got ${got}')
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

// assert_header_missing fails if the response has the header.
pub fn (t TestResponse) assert_header_missing(name string) TestResponse {
	values := t.res.header.custom_values(name)
	if values.len > 0 {
		t.fail('expected no ${name} header, got "${values.join(', ')}"')
	}
	return t
}

// assert_json fails unless the body is JSON that contains want, as the
// Go port's AssertJSON: an object may have keys want doesn't name, and a
// list items after want's. Key order and number formatting don't count.
pub fn (t TestResponse) assert_json[T](want T) TestResponse {
	return t.assert_json_as(want, false)
}

// assert_exact_json fails unless the body is JSON equal to want, with no
// more keys or items, as the Go port's AssertExactJSON.
pub fn (t TestResponse) assert_exact_json[T](want T) TestResponse {
	return t.assert_json_as(want, true)
}

fn (t TestResponse) assert_json_as[T](want T, exact bool) TestResponse {
	expected := json2.decode[json2.Any](json2.encode(want)) or {
		t.fail('cannot encode the expected value: ${err}')
		return t
	}
	got := json2.decode[json2.Any](t.res.body) or {
		t.fail('the body is not valid JSON: ${err}')
		return t
	}
	diff := json_difference(got, expected, '', exact)
	if diff != '' {
		how := if exact { 'be exactly' } else { 'contain' }
		t.fail('want the JSON body to ${how} ${canonical(expected)}, but ${diff}')
	}
	return t
}

// json_difference returns how got differs from want, or '': as Go's
// difference, keys in sorted order.
fn json_difference(got json2.Any, want json2.Any, path string, exact bool) string {
	if want is map[string]json2.Any {
		if got is map[string]json2.Any {
			mut keys := want.keys()
			keys.sort()
			for key in keys {
				value := got[key] or { return '"${json_join(path, key)}" is missing' }
				diff := json_difference(value, want[key] or { json2.Any(json2.null) }, json_join(path,
					key), exact)
				if diff != '' {
					return diff
				}
			}
			if !exact {
				return ''
			}
			mut own := got.keys()
			own.sort()
			for key in own {
				if key !in want {
					return 'it has "${json_join(path, key)}" too'
				}
			}
			return ''
		}
	} else if want is []json2.Any {
		if got is []json2.Any {
			for i, item in want {
				if i >= got.len {
					return '"${json_join(path, i.str())}" is missing'
				}
				diff := json_difference(got[i], item, json_join(path, i.str()), exact)
				if diff != '' {
					return diff
				}
			}
			if exact && got.len > want.len {
				return '${json_subject(path)} has ${got.len} items, not ${want.len}'
			}
			return ''
		}
	}
	if canonical(got) == canonical(want) {
		return ''
	}
	return '${json_subject(path)} is ${canonical(got)}'
}

fn json_join(path string, key string) string {
	if path == '' {
		return key
	}
	if key == '' {
		return path
	}
	return path + '.' + key
}

fn json_subject(path string) string {
	return if path == '' { 'the JSON' } else { '"${path}"' }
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

// faker returns the client's faker, which context carries for the
// factories that create and its relatives run. It hashes passwords with
// the application's hasher and reads the application's clock, which
// travel moves.
pub fn (c &Client) faker() &factory.Faker {
	return c.faker
}

// create builds and inserts a model with a factory and the client's
// context, and returns it with its id. A failure fails the test:
//
//	user := client.create(factories.user())
//	post := client.create(factory.for_model(factories.post(), 'user', user))
pub fn (c &Client) create[M](f factory.Factory[M]) M {
	return f.create(c.context()) or { panic('creating a ${typeof[M]().name} with a factory: ${err.msg()}') }
}

// create_many builds and inserts count models with a factory, in one
// transaction. A failure fails the test.
pub fn (c &Client) create_many[M](count int, f factory.Factory[M]) []M {
	return f.create_many(c.context(), count) or {
		panic('creating ${count} of ${typeof[M]().name} with a factory: ${err.msg()}')
	}
}

// insert_many inserts count models with a factory, in batches, without
// model hooks or events, as Factory.insert_many does. A failure fails the
// test.
pub fn (c &Client) insert_many[M](count int, f factory.Factory[M]) {
	f.insert_many(c.context(), count) or {
		panic('inserting ${count} of ${typeof[M]().name} with a factory: ${err.msg()}')
	}
}

// make builds a model with a factory, without inserting it, for code such
// as a policy or a validator that takes a model.
pub fn (c &Client) make[M](f factory.Factory[M]) M {
	return f.make(c.context())
}

// assert_model_exists fails the test unless the row of a model exists.
pub fn (c &Client) assert_model_exists[M](m M) &Client {
	if !c.model_exists(m) {
		panic("the row of the ${typeof[M]().name} ${m} doesn't exist")
	}
	return c
}

// assert_model_missing fails the test when the row of a model exists, such
// as after a request deletes it.
pub fn (c &Client) assert_model_missing[M](m M) &Client {
	if c.model_exists(m) {
		panic('the row of the ${typeof[M]().name} ${m} exists, want it missing')
	}
	return c
}

fn (c &Client) model_exists[M](m M) bool {
	model.fresh(c.context(), m) or {
		if db.is_not_found(err) {
			return false
		}
		panic('finding the row of a ${typeof[M]().name}: ${err.msg()}')
	}
	return true
}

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
	if t.res.status >= 300 && t.res.status < 400 && t.request.has_session() {
		mut s := t.request.session()
		for e in s.errors(bag) {
			out[e.field] = e.messages
		}
	}
	return out
}

// assert_invalid fails unless validation failed with an error for each of
// fields, in a 422's JSON or the default bag a redirect flashed.
pub fn (t TestResponse) assert_invalid(fields ...string) TestResponse {
	return t.assert_invalid_in('', ...fields)
}

// assert_invalid_in is assert_invalid for a named bag.
pub fn (t TestResponse) assert_invalid_in(bag string, fields ...string) TestResponse {
	errs := t.validation_errors(bag)
	missing := fields.filter((errs[it] or { []string{} }).len == 0)
	if errs.len == 0 {
		t.fail("validation didn't fail")
	} else if missing.len > 0 {
		t.fail('validation has no error for ${missing}')
	}
	return t
}

// assert_json_path fails unless the JSON value at a dot path (such as
// "data.0.name") equals want.
pub fn (t TestResponse) assert_json_path[T](path string, want T) TestResponse {
	expected := json2.decode[json2.Any](json2.encode(want)) or {
		t.fail('cannot encode the expected value: ${err}')
		return t
	}
	mut got := json2.decode[json2.Any](t.res.body) or {
		t.fail('the body is not valid JSON: ${err}')
		return t
	}
	if path != '' {
		for key in path.split('.') {
			got = match got {
				map[string]json2.Any {
					got[key] or {
						t.fail('the JSON body has nothing at "${path}"')
						return t
					}
				}
				[]json2.Any {
					i := key.int()
					if key != i.str() || i < 0 || i >= got.len {
						t.fail('the JSON body has nothing at "${path}"')
						return t
					}
					got[i]
				}
				else {
					t.fail('the JSON body has nothing at "${path}"')
					return t
				}
			}
		}
	}
	if canonical(got) != canonical(expected) {
		t.fail('want "${path}" to be ${canonical(expected)}, got ${canonical(got)}')
	}
	return t
}

// assert_invalid_message fails unless a message for the field contains
// text, in a 422's JSON or the default bag a redirect flashed.
pub fn (t TestResponse) assert_invalid_message(field string, text string) TestResponse {
	return t.assert_invalid_message_in('', field, text)
}

// assert_invalid_message_in is assert_invalid_message for a named bag.
pub fn (t TestResponse) assert_invalid_message_in(bag string, field string, text string) TestResponse {
	messages := t.validation_errors(bag)[field] or { []string{} }
	if !messages.any(it.contains(text)) {
		t.fail('no error for "${field}" contains "${text}"')
	}
	return t
}

// assert_valid fails when validation reported errors in the default bag,
// or, with fields, for any of them.
pub fn (t TestResponse) assert_valid(fields ...string) TestResponse {
	errs := t.validation_errors('')
	if t.res.status == 422 && errs.len == 0 {
		t.fail('validation failed with a 422 that has no JSON errors')
	}
	if fields.len == 0 && errs.len > 0 {
		t.fail('want validation to pass, got ${errs}')
	}
	for f in fields {
		if (errs[f] or { []string{} }).len > 0 {
			t.fail('want ${f} to be valid, got ${errs[f]}')
		}
	}
	return t
}

// assert_unauthorized fails unless the status is 401.
pub fn (t TestResponse) assert_unauthorized() TestResponse {
	return t.assert_status(401)
}

// assert_forbidden fails unless the status is 403.
pub fn (t TestResponse) assert_forbidden() TestResponse {
	return t.assert_status(403)
}
