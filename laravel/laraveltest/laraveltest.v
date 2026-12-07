// Module laraveltest sends requests to an application in-process and makes
// assertions about the responses. Each client builds its own application,
// so tests never share state.
module laraveltest

import context
import os
import io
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
import laravel.config
import laravel.lottery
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
	// queue names the default queue connection in place of sync, so
	// dispatched jobs wait until a worker runs them; it replaces the
	// default configure sets.
	queue string
	// lottery decides the application's lottery draws, such as the one
	// that prunes expired sessions: lottery.always_win.
	lottery ?lottery.Results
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
	// reported records the errors the application reports.
	reported &Reports = unsafe { nil }
	// stay keeps the client from following redirects.
	stay bool
	// failures, when set, keeps the assertions' failures instead of
	// failing the test, for the tests of the assertions themselves.
	failures &AssertionFailures = unsafe { nil }
	// ip is the address requests come from, or '' for 127.0.0.1.
	ip string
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
	// The client records every error the application reports, in a
	// request or outside one, as the Go port's laraveltest does.
	reported := &Reports{}
	hook := configured_opts.errors.report
	mut errors := configured_opts.errors
	errors = web.Errors{
		...errors
		report: fn [reported, hook] (ctx context.Context, err IError) {
			mut r := reported
			r.add(err)
			if hook != unsafe { nil } {
				hook(ctx, err)
			}
		}
	}
	queue_name := setup.queue
	configure := configured_opts.configure
	mut app := laravel.new(laravel.Options{
		...configured_opts
		env:       env
		testing:   true
		errors:    errors
		lottery:   setup.lottery
		configure: fn [configure, queue_name] (mut cfg config.Config, mut env config.Env) {
			if configure != unsafe { nil } {
				configure(mut cfg, mut env)
			}
			// A queue the test names replaces the default the application
			// configures.
			if queue_name != '' {
				cfg.queue.default = queue_name
			}
		}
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
		reported:  reported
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
	mut ctx := factory.with_faker(foundation.with_unit(feature.fresh(cache.with_memos(c.app.context()))),
		c.faker)
	// A client's contexts change it as they change its requests', as
	// acting_as's user and on_connection's connection.
	for change in c.contexts {
		ctx = change(ctx)
	}
	return ctx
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

// request sends a request to the application and returns its response.
// Unless the client was made with without_redirects, it follows redirects
// to the same host, up to 10, as the Go port's test client does, and
// returns the last response with the ones before it in its redirects: a
// 301, 302 or 303 is followed with a GET (a HEAD stays a HEAD) without the
// body, and a 307 or 308 only for a GET or HEAD.
pub fn (c &Client) request(method string, target string, opts RequestOptions) TestResponse {
	mut res := c.send_one(method, target, opts)
	mut current_method := method.to_upper()
	mut current_opts := opts
	mut hops := 0
	for !c.stay {
		next_method, next_target := res.redirect_to(current_method) or { break }
		if hops == max_redirects {
			res.fail('the client followed ${max_redirects} redirects without reaching a page')
			break
		}
		hops++
		mut headers := current_opts.headers.clone()
		for key in headers.keys() {
			if key.to_lower() in ['content-type', 'content-length', 'cookie'] {
				headers.delete(key)
			}
		}
		current_opts = RequestOptions{
			headers: headers
			ip:      current_opts.ip
		}
		mut followed := c.send_one(next_method, next_target, current_opts)
		mut chain := res.redirects.clone()
		chain << TestResponse{
			...res
			redirects: []TestResponse{}
		}
		followed = TestResponse{
			...followed
			redirects: chain
		}
		res = followed
		current_method = next_method
	}
	return res
}

// max_redirects is the most redirects a client follows for one request.
const max_redirects = 10

// send_one sends one request, without following a redirect.
fn (c &Client) send_one(method string, target_in string, opts RequestOptions) TestResponse {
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
	r.ip = if opts.ip != '' {
		opts.ip
	} else if c.ip != '' {
		c.ip
	} else {
		'127.0.0.1'
	}
	mut captured := &web.Captured{}
	r.captured = captured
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
	ctx := r.ctx
	// A streamed body is made as the server would send it, before the
	// request finishes. One that fails part way panics, as the Go port's
	// test client does with the server's abort.
	if res.is_stream() {
		mut sink := &BufferSink{
			discard: method.to_upper() == 'HEAD'
		}
		res.send_stream(mut r, mut sink) or {
			r.finish()
			captured.answer()
			panic('${method} ${target}: ${err.msg()}, and the connection was cut')
		}
		res.body = sink.out.bytestr()
	}
	r.finish()
	captured.answer()
	// The length the server sends, as the Go port's test client sees it.
	if res.status >= 200 && res.status != 204 && res.status != 304 {
		length := if res.is_stream() { res.stream_length() } else { i64(res.body.len) }
		if length >= 0 {
			res.header.set_custom('Content-Length', length.str()) or {}
		}
	}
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
	sent_host := if host != '' { host } else { r.header.get(.host) or { c.app_host() } }
	return TestResponse{
		res:      res
		method:   method
		target:   target
		cookies:  set
		ctx:      ctx
		request:  r
		client:   c
		url:      '${if scheme != '' { scheme } else { r.scheme }}://${sent_host}${target}'
		referer:  r.header.get(.referer) or { '' }
		reported: captured.reported()
	}
}

// BufferSink keeps a streamed body for a test.
struct BufferSink {
	discard bool
mut:
	out []u8
}

fn (s &BufferSink) hung_up() bool {
	return false
}

fn (s &BufferSink) stopping() bool {
	return false
}

fn (mut s BufferSink) send(data []u8) bool {
	if !s.discard {
		s.out << data
	}
	return true
}

// app_host is the host of APP_URL, where a request without a Host header
// starts its URLs.
fn (c &Client) app_host() string {
	if isnil(c.app) || isnil(c.app.app) {
		return 'localhost'
	}
	url := c.app.app.config.app.url
	return url.all_after('://').all_before('/')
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
//
// Words are split on spaces, and quotes group them. answer scripts a
// prompt's answer, and signal sends a trapped signal.
pub fn (c &Client) command(line string, options ...CommandOption) CommandResult {
	words := split_line(line) or { panic('the command line ${line}: ${err.msg()}') }
	return c.command_args(words, ...options)
}

// CommandOption sets how command and command_args run a command, such as
// a prompt's answer or a signal.
pub type CommandOption = fn (mut run CommandRun)

// CommandRun answers a command's prompts from the test's script.
@[heap]
pub struct CommandRun {
mut:
	answers []ScriptedAnswer
	signals []os.Signal
	// client fails the test for a question asked out of the script's
	// order.
	client &Client = unsafe { nil }
}

struct ScriptedAnswer {
	question string
	answer   string
}

// answer scripts the answer to a prompt. Give the answers in the order the
// command asks; the test fails when a prompt asks another question, or an
// answer is left unused:
//
//	client.command('user:create', laraveltest.answer("What is the user's name?", 'Taylor')).assert_successful()
//
// Without answers, every prompt takes its default.
pub fn answer(question string, answer string) CommandOption {
	return fn [question, answer] (mut run CommandRun) {
		run.answers << ScriptedAnswer{question, answer}
	}
}

// signal sends sig to a command that traps it, through its console's
// signals. The test fails when the command ends without reading it.
// Signals the command doesn't trap don't cancel its context in tests.
pub fn signal(sig os.Signal) CommandOption {
	return fn [sig] (mut run CommandRun) {
		run.signals << sig
	}
}

// answer returns the next scripted answer, which the console asks for in
// place of reading the terminal.
pub fn (mut r CommandRun) answer(question string) !string {
	if r.answers.len == 0 {
		r.client.fail('the command asked "${question}", which the test doesn\'t answer')
		return error('the prompt `${question}` has no answer in the test')
	}
	next := r.answers[0]
	if next.question != question {
		r.client.fail('the command asked "${question}", but the test\'s next answer is to "${next.question}"')
		return error('the prompt `${question}` isn\'t the one the test answers next')
	}
	r.answers.delete(0)
	return next.answer
}

// read reads nothing: the console asks answer for each answer instead.
pub fn (r &CommandRun) read(mut buf []u8) !int {
	return io.Eof{}
}

// command_args runs a console command from its words: the name, then its
// arguments and options.
pub fn (c &Client) command_args(words []string, options ...CommandOption) CommandResult {
	mut run := &CommandRun{
		client: c
	}
	for option in options {
		option(mut run)
	}
	mut app := c.app
	mut con := console.parse([])
	con.capture()
	if run.answers.len > 0 {
		con.input = io.Reader(run)
	}
	signals := chan os.Signal{cap: run.signals.len + 1}
	for sig in run.signals {
		signals <- sig
	}
	if run.signals.len > 0 {
		con.signals = signals
	}
	mut code := 0
	mut failure := ?IError(none)
	app.call_with(mut con, words) or {
		// The error ends the command as it ends the process: Laravel
		// prints it, or an exit's error when there is one, and exits with
		// status 1 or the exit's code.
		code = laravel.exit_code(err)
		if printed := laravel.printed_error(err) {
			con.error(printed.msg())
		}
		failure = err
	}
	for left in run.answers {
		c.fail('the command didn\'t ask "${left.question}", which the test answers')
	}
	for _ in 0 .. signals.len {
		sig := <-signals
		c.fail("the command didn't receive the signal ${console.signal_name(sig)}, which the test sends")
	}
	return CommandResult{
		code:   code
		stdout: con.output()
		stderr: con.error_output()
		err:    failure
		client: c
	}
}

// CommandResult is what a command printed and how it ended.
pub struct CommandResult {
	// client ran the command, for its recording of failures.
	client &Client = unsafe { nil }
pub:
	// err is how the command failed, or none when it succeeded.
	err  ?IError
	code int
	// stdout holds the command's results: its lines and tables.
	stdout string
	// stderr holds the command's messages: what it did, and what failed.
	stderr string
}

// fail fails the test with msg and what the command printed.
fn (r CommandResult) fail(msg string) {
	text := '${msg}\nstdout:\n${r.stdout}\nstderr:\n${r.stderr}'
	if !isnil(r.client) {
		r.client.fail(text)
		return
	}
	panic(text)
}

pub fn (r CommandResult) assert_successful() CommandResult {
	return r.assert_exit_code(0)
}

pub fn (r CommandResult) assert_failed() CommandResult {
	if r.code == 0 {
		r.fail('the command succeeded, want it to fail')
	}
	return r
}

pub fn (r CommandResult) assert_exit_code(code int) CommandResult {
	if r.code != code {
		r.fail('the command exited with status ${r.code}, want ${code}')
	}
	return r
}

// assert_output_contains checks the command's results on standard output.
pub fn (r CommandResult) assert_output_contains(text string) CommandResult {
	if !r.stdout.contains(text) {
		mut hint := ''
		if r.stderr.contains(text) {
			hint = '\nthe text is in its messages, on standard error: check them with assert_error_output_contains'
		}
		r.fail('the command\'s output doesn\'t contain "${text}"${hint}')
	}
	return r
}

pub fn (r CommandResult) assert_output_missing(text string) CommandResult {
	if r.stdout.contains(text) {
		r.fail('the command\'s output contains "${text}"')
	}
	return r
}

// assert_error_output checks that the command's messages on standard error
// are exactly text.
pub fn (r CommandResult) assert_error_output(text string) CommandResult {
	if r.stderr != text {
		r.fail('the command\'s messages are not "${text}"')
	}
	return r
}

// assert_error_output_contains checks the command's messages on standard
// error, such as "2 migrations ran." or what failed.
pub fn (r CommandResult) assert_error_output_contains(text string) CommandResult {
	if !r.stderr.contains(text) {
		mut hint := ''
		if r.stdout.contains(text) {
			hint = '\nthe text is in its output, on standard output: check it with assert_output_contains'
		}
		r.fail('the command\'s messages don\'t contain "${text}"${hint}')
	}
	return r
}

pub fn (r CommandResult) assert_error_output_missing(text string) CommandResult {
	if r.stderr.contains(text) {
		r.fail('the command\'s messages contain "${text}"')
	}
	return r
}

pub fn (r CommandResult) assert_no_output() CommandResult {
	if r.stdout != '' || r.stderr != '' {
		r.fail('the command printed output, want none')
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
	// redirects are the responses the client followed to reach this one,
	// in order, starting with the response to the request the test sent.
	redirects []TestResponse
	// reported are the errors the request reported, in order, such as a
	// server error or one passed to web.report.
	reported []IError
	// url is the URL the request was sent to, and referer the page it
	// said it came from.
	url     string
	referer string
}

// cookie returns the last cookie the response, or a redirect followed to
// reach it, set under name, its value
// unescaped and, when the route encrypts cookies, decrypted.
pub fn (t TestResponse) cookie(name string) ?cookie.Cookie {
	chain := t.chain()
	for i := chain.len - 1; i >= 0; i-- {
		if set := chain[i].own_cookie(name) {
			return set
		}
	}
	return none
}

// own_cookie is the last cookie this response, without the redirects
// before it, set under name.
fn (t TestResponse) own_cookie(name string) ?cookie.Cookie {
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

pub fn (t TestResponse) status() int {
	return t.res.status
}

pub fn (t TestResponse) body() string {
	return t.res.body
}

pub fn (t TestResponse) header(name string) string {
	return t.res.header.get_custom(name) or { '' }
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

