// The Go port's tracing_policy_test.go: what spans may export. No span
// holds a value planted in the work it traces; each kind of span has its
// kind, attributes and, for a failure, its error.type and status
// description; and log lines become events by where they came from.
module laraveltest

import context
import os
import net
import sync
import time
import x.json2
import laravel
import laravel.cache
import laravel.config
import laravel.console
import laravel.db
import laravel.db.mysql
import laravel.db.postgres
import laravel.db.sqlite
import laravel.httpclient
import laravel.httpclienttest
import laravel.log
import laravel.mail
import laravel.mail.resend
import laravel.mail.ses
import laravel.queue
import laravel.redis
import laravel.routing
import laravel.schedule
import laravel.sms
import laravel.tracing
import laravel.web

// The markers are values that the leak test plants in each traced path,
// and that no exported span may hold.
const marker_email = 'leak-recipient@example.com'
const marker_phone = '+15550007311'
const marker_subject = 'leak-subject-7311'
const marker_body = 'leak-body-7311'
const marker_bound = 'leak-bound-7311'
const marker_literal = 'leak-literal-7311'
const marker_redis = 'leak-redis-7311'
const marker_response = 'leak-response-7311'
const marker_query = 'leak-query-7311'
const marker_json = 'leak-json-7311'
const markers = [marker_email, marker_phone, marker_subject, marker_body, marker_bound,
	marker_literal, marker_redis, marker_response, marker_query, marker_json]

// LeakMail is an email whose recipient, subject and body are markers.
struct LeakMail {}

fn (m LeakMail) build() mail.Message {
	return mail.Message{
		subject: marker_subject
		html:    '<p>${marker_body}</p>'
		text:    marker_body
	}
}

// PolicyMail is a plain email.
struct PolicyMail {}

fn (m PolicyMail) build() mail.Message {
	return mail.Message{
		subject: 'Hello'
		text:    'Hi there'
	}
}

fn policy_options(opts laravel.Options, mut exporter tracing.MemoryExporter) laravel.Options {
	os.unsetenv('TRACEPARENT')
	os.unsetenv('TRACESTATE')
	return laravel.Options{
		...opts
		tracer: tracing.Tracer(tracing.with_syncer(exporter))
	}
}

fn policy_span(spans []tracing.SpanData, name string) tracing.SpanData {
	for span in spans {
		if span.name == name {
			return span
		}
	}
	panic('no span is named "${name}": the spans are ${spans.map(it.name)}')
}

// echo_providers answers every request to Resend's, SES's and Telnyx's
// APIs with a 422 that repeats the request's body, as providers do with
// the address or number they refuse.
fn echo_providers(c &Client) &httpclienttest.Fake {
	mut fake := httpclienttest.new(c.context())
	echo := httpclienttest.answer_func(fn (req &httpclienttest.Request) httpclienttest.Answer {
		echoed := json2.encode('rejected ' + req.body.bytestr())
		body := if req.url.contains('/v2/messages') {
			'{"errors":[{"code":"10002","title":"Invalid phone number","detail":${echoed}}]}'
		} else {
			'{"message":${echoed}}'
		}
		return httpclienttest.text(body).with_status(422).with_header('Content-Type', 'application/json')
	})
	fake.respond('api.resend.com/*', echo)
	fake.respond('email.us-east-1.amazonaws.com/*', echo)
	fake.respond('api.telnyx.com/*', echo)
	return fake
}

fn provider_config(mut cfg config.Config) {
	cfg.sms.from = '+15550000000'
	cfg.sms.telnyx.key = 'telnyx-key'
}

fn provider_mailers() map[string]mail.Transport {
	return {
		'resend': mail.Transport(&resend.Transport{
			key: 're_key'
		})
		'ses':    ses.new(config.SES{
			region:      'us-east-1'
			credentials: config.AWSCredentials{
				access_key_id:     'ak'
				secret_access_key: 'sk'
			}
		})
	}
}

// exported_text is everything a span exports as text: its name, status,
// attributes, events and resource.
fn exported_text(span tracing.SpanData) string {
	mut b := []string{}
	b << 'name=${span.name} status=${span.description}'
	for a in span.attrs {
		b << '  ${a.key}=${a.value.text()}'
	}
	for event in span.events {
		b << '  event ${event.name}'
		for a in event.attrs {
			b << '    ${a.key}=${a.value.text()}'
		}
	}
	for a in span.resource {
		b << '  resource ${a.key}=${a.value.text()}'
	}
	return b.join('\n')
}

// ChargeError is the application's error that wraps another.
struct ChargeError {
	Error
	cause IError
}

fn (e ChargeError) msg() string {
	return 'charge: ${e.cause.msg()}'
}

fn (e ChargeError) unwrap() IError {
	return e.cause
}

// The SQLite variant of the Go port's TestExportedSpansHoldNoPlantedValues,
// with Redis when LARAVEL_TEST_REDIS_URL is set. V's JSON encoder writes
// what it can't encode rather than failing, so there's no JSON route.
fn test_exported_spans_hold_no_planted_values() {
	redis_url := os.getenv('LARAVEL_TEST_REDIS_URL')
	dir := os.join_path(os.temp_dir(), 'laravel_leaks_${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir) or { panic(err) }
	queue_name := 'leaks-${time.now().unix_nano()}'
	mut exporter := tracing.new_memory_exporter()
	c := new(policy_options(laravel.Options{
		root:       dir
		env:        {
			'APP_DEBUG':        'true'
			'LOG_LEVEL':        'debug'
			'LOG_CHANNEL':      'daily'
			'DATABASE_URL':     'sqlite:${dir}/database.sqlite'
			'QUEUE_CONNECTION': 'database'
		}
		configure:  fn [redis_url, queue_name] (mut cfg config.Config, mut _ config.Env) {
			provider_config(mut cfg)
			if redis_url != '' {
				cfg.redis.connections['default'] = config.RedisConnection{
					url: redis_url
					db:  9
				}
			}
		}
		drivers:    [sqlite.driver]
		migrations: [
			db.Migration{
				name: '0001_01_01_000002_create_jobs_table'
				run:  queue.create_tables
			},
			db.Migration{
				name: '2026_01_01_000000_create_leaks_table'
				run:  fn (ctx context.Context) ! {
					db.exec(ctx, 'create table apptest_leaks (n integer)')!
				}
			},
		]
		jobs:       [queue.job[PolicyCountJob]()]
		mailers:    provider_mailers()
		routes:     laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.get('/mail', fn (mut r web.Request) web.Response {
					for mailer in ['log', 'resend', 'ses'] {
						if _ := mail.use(mailer).to(mail.addr(marker_email)).send(r, LeakMail{}) {
							if mailer != 'log' {
								return web.fail(error('the ${mailer} mailer sent'))
							}
						} else {
							if mailer == 'log' {
								return web.fail(err)
							}
						}
					}
					sms.use('log').to(marker_phone).send(r, marker_body) or { return web.fail(err) }
					if _ := sms.use('telnyx').to(marker_phone).send(r, marker_body) {
						return web.fail(error('Telnyx accepted a message it rejected'))
					}
					return web.no_content()
				})
				route.get('/sql', fn (mut r web.Request) web.Response {
					db.select[int](r, 'select 1 as n from apptest_leaks where n <> ?', marker_bound) or {
						return web.fail(err)
					}
					db.select[string](r, "select '${marker_literal}' as v") or { return web.fail(err) }
					if _ := db.exec(r, 'insert into apptest_leaks (missing) values (?)', marker_bound) {
						return web.fail(error('the failing statement succeeded'))
					}
					db.select[int](r, 'select cast(? as signed) + 0 from apptest_leaks', marker_bound) or {}
					return web.no_content()
				})
				route.get('/redis', fn (mut r web.Request) web.Response {
					mut client := redis.from(r)
					client.set(r, 'leaks', marker_redis, 0) or { return web.fail(err) }
					if _ := client.do(r, 'BREWCOFFEE', marker_redis) {
						return web.fail(error('Redis ran an unknown command'))
					}
					return web.no_content()
				})
				route.get('/http', fn (mut r web.Request) web.Response {
					if _ := httpclient.ensure_successful().get(r, 'https://upstream.example.com/report?token=${marker_query}') {
						return web.fail(error('the failing request succeeded'))
					}
					return web.no_content()
				})
				route.get('/charge', fn (mut r web.Request) web.Response {
					db.exec(r, 'insert into apptest_leaks (missing) values (?)', marker_bound) or {
						return web.fail(ChargeError{
							cause: err
						})
					}
					return web.no_content()
				})
				route.get('/count', fn (mut r web.Request) web.Response {
					queue.dispatch(r, PolicyCountJob{
						counts: {
							marker_json: 3
						}
					}) or { return web.fail(err) }
					return web.no_content()
				})
			}
		}
	}, mut exporter), refresh_database: true)
	mut fake := echo_providers(c)
	fake.respond('upstream.example.com/*', httpclienttest.text('upstream failed for ${marker_response}').with_status(500))

	c.get('/mail').assert_no_content()
	c.get('/sql').assert_no_content()
	if redis_url != '' {
		c.get('/redis').assert_no_content()
	}
	c.get('/http').assert_no_content()
	c.get('/charge').assert_status(500)
	c.get('/count').assert_no_content()
	corrupt_count_job(c)
	c.command('queue:work --stop-when-empty').assert_successful()

	spans := exporter.spans()
	mut names := ['GET /mail', 'mail.send', 'sms.send', 'POST', 'GET /sql', 'SELECT apptest_leaks',
		'SELECT', 'GET /http', 'GET', 'GET /charge', 'reports.count']
	if redis_url != '' {
		names << ['GET /redis', 'SET', 'BREWCOFFEE']
	}
	for name in names {
		policy_span(spans, name)
	}
	// The job that can't be read back fails as JSON, without the key its
	// decoder's error names.
	count := policy_span(spans, 'reports.count')
	assert count.status == .error && count.attr('error.type').text() == 'json', exported_text(count)
	for span in spans {
		exported := exported_text(span)
		for marker in markers {
			assert !exported.contains(marker), 'the span "${span.name}" exports ${marker}:\n${exported}'
		}
	}
}

// PolicyCountJob holds counts by word.
struct PolicyCountJob {
	counts map[string]int
}

fn (j PolicyCountJob) job_name() string {
	return 'reports.count'
}

fn (j PolicyCountJob) handle(_ context.Context) ! {}

// corrupt_count_job makes the queued count job's count a word, which a
// PolicyCountJob can't read back, as the Go port's wordCount: the
// decoder's error quotes it, beside the map's key, the marker.
fn corrupt_count_job(c &Client) {
	rows := db.select[QueuedPayload](c.context(), 'select id, payload from jobs') or { panic(err) }
	for row in rows {
		db.exec(c.context(), 'update jobs set payload = ? where id = ?', row.payload.replace('"${marker_json}":3',
			'"${marker_json}":"three"'), row.id) or { panic(err) }
	}
}

struct QueuedPayload {
	id      i64
	payload string
}

// The Go port's TestLogLinesExportByTheirSource, without its library
// line: V tells the framework's lines by their logger's package, and a
// line from any other logger is the application's.
fn test_log_lines_export_by_their_source() {
	mut exporter := tracing.new_memory_exporter()
	mut provider := tracing.with_syncer(exporter)
	ctx, mut span := provider.start(context.background(), 'work', .internal, time.now(),
		[])
	logger := log.new(web.log_handler(log.new_text_handler(PolicyDiscard{}, log.HandlerOptions{})))
	query_err := db.QueryError{
		stmt:    'select $1::int'
		message: 'invalid input syntax for type integer: ${marker_bound}'
		code:    '22P02'
	}
	logger.info(ctx, 'app line', log.attr('to', marker_email))
	logger.in_package('laravel/db').info(ctx, 'framework line', log.attr('to', marker_email),
		log.err('cause', query_err), log.err('error', query_err), log.int_attr('attempt',
		2))
	span.end(none)

	mut events := map[string]map[string]string{}
	for event in policy_span(exporter.spans(), 'work').events {
		mut attrs := map[string]string{}
		for a in event.attrs {
			attrs[a.key] = a.value.text()
		}
		events[event.name] = attrs
	}
	want := {
		'app line':       {
			'level': 'INFO'
			'to':    marker_email
		}
		'framework line': {
			'level':   'INFO'
			'cause':   'database error 22P02'
			'error':   'database error 22P02'
			'attempt': '2'
		}
	}
	assert events == want, "the span's events are ${events}"
}

// PolicyDiscard drops what it's written.
struct PolicyDiscard {}

fn (d PolicyDiscard) write(buf []u8) !int {
	return buf.len
}

// PolicyCommand runs its work.
struct PolicyCommand {
	name string
	work fn (ctx context.Context) ! = unsafe { nil }
}

fn (c PolicyCommand) name() string {
	return c.name
}

fn (c PolicyCommand) description() string {
	return ''
}

fn (c PolicyCommand) run(ctx context.Context, mut _ console.Console) ! {
	return c.work(ctx)
}

// PolicyJob fails when fail is set.
struct PolicyJob {
	fail bool
}

fn (j PolicyJob) job_name() string {
	return 'reports.build'
}

fn (j PolicyJob) handle(_ context.Context) ! {
	if j.fail {
		return error("the report couldn't be built")
	}
}

// ConformanceRow is one kind of span: how to make it, and what it must
// export.
struct ConformanceRow {
	name string
	// needs names the environment variable the row needs, if any.
	needs   string
	options fn () laravel.Options = unsafe { nil }
	// run makes the span.
	run fn (c &Client) = unsafe { nil }
	// span names the span, and index picks one of several with its name.
	span  string
	index int
	kind  tracing.Kind = .internal
	// attrs are attributes the span must export.
	attrs map[string]string
	// failed is set for a span that fails, with its error.type and status
	// description.
	failed      bool
	error_type  string
	description string
}

fn on_route(method string, path string, handler web.Handler) fn () laravel.Options {
	return fn [method, path, handler] () laravel.Options {
		return laravel.Options{
			root:   '/nonexistent-laravel-root'
			routes: laravel.Routes{
				web: fn [method, path, handler] (mut route routing.Router, _ &config.Config) {
					if method == 'ANY' {
						route.any(path, handler)
					} else {
						route.get(path, handler)
					}
				}
			}
		}
	}
}

fn on_command(name string, work fn (ctx context.Context) !) fn () laravel.Options {
	return fn [name, work] () laravel.Options {
		return laravel.Options{
			root:     '/nonexistent-laravel-root'
			commands: [console.Command(PolicyCommand{
				name: name
				work: work
			})]
		}
	}
}

fn on_schedule(define fn (mut s schedule.Schedule)) fn () laravel.Options {
	return fn [define] () laravel.Options {
		// A shell task runs in the application's directory.
		return laravel.Options{
			root:     os.temp_dir()
			schedule: define
		}
	}
}

fn on_database(url string, handler web.Handler) fn () laravel.Options {
	return fn [url, handler] () laravel.Options {
		return laravel.Options{
			...on_route('GET', '/query', handler)()
			env:     {
				'DATABASE_URL': url
			}
			drivers: [sqlite.driver, postgres.driver, mysql.driver]
		}
	}
}

fn on_provider(send fn (mut r web.Request) !) fn () laravel.Options {
	return fn [send] () laravel.Options {
		return laravel.Options{
			...on_route('GET', '/send', fn [send] (mut r web.Request) web.Response {
				send(mut r) or {}
				return web.no_content()
			})()
			configure: fn (mut cfg config.Config, mut _ config.Env) {
				provider_config(mut cfg)
			}
			mailers:   provider_mailers()
		}
	}
}

fn getting(path string) fn (c &Client) {
	return fn [path] (c &Client) {
		c.get(path)
	}
}

fn running(name string) fn (c &Client) {
	return fn [name] (c &Client) {
		c.command(name)
	}
}

fn failing_query(mut r web.Request) web.Response {
	db.exec(r, 'select * from apptest_missing') or { return web.fail(err) }
	return web.no_content()
}

fn retried(mut r web.Request) web.Response {
	httpclient.retry(2, time.millisecond).get(r, 'https://api.example.com/flaky') or {}
	return web.no_content()
}

fn retrying(c &Client) {
	mut attempts := &PolicyCount{}
	mut fake := httpclienttest.new(c.context())
	fake.respond('api.example.com/flaky', httpclienttest.answer_func(fn [mut attempts] (_ &httpclienttest.Request) httpclienttest.Answer {
		if attempts.next() == 1 {
			return httpclienttest.status(503)
		}
		return httpclienttest.text('ok')
	}))
	c.get('/retry')
}

// PolicyCount counts.
@[heap]
struct PolicyCount {
mut:
	mu &sync.Mutex = sync.new_mutex()
	n  int
}

fn (mut p PolicyCount) next() int {
	p.mu.lock()
	defer {
		p.mu.unlock()
	}
	p.n++
	return p.n
}

// A port that accepts connections and never answers, for timeouts.
fn silent_port() (int, &net.TcpListener) {
	mut listener := net.listen_tcp(.ip, '127.0.0.1:0') or { panic(err) }
	addr := listener.addr() or { panic(err) }
	return addr.port() or { panic(err) }, listener
}

fn conformance() []ConformanceRow {
	slow_port, _ := silent_port()
	return [
		ConformanceRow{
			name:        'a server span for a 5xx response without an error'
			options:     on_route('GET', '/unavailable', fn (mut _ web.Request) web.Response {
				return web.abort(503)
			})
			run:         getting('/unavailable')
			span:        'GET /unavailable'
			kind:        .server
			attrs:       {
				'http.request.method':       'GET'
				'http.route':                '/unavailable'
				'http.response.status_code': '503'
			}
			failed:      true
			error_type:  '503'
			description: 'Service Unavailable'
		},
		ConformanceRow{
			name:        'a server span for an app error'
			options:     on_route('GET', '/checkout', fn (mut _ web.Request) web.Response {
				return web.fail(error('the payment gateway timed out'))
			})
			run:         getting('/checkout')
			span:        'GET /checkout'
			kind:        .server
			attrs:       {
				'http.response.status_code': '500'
			}
			failed:      true
			error_type:  '_OTHER'
			description: 'the payment gateway timed out'
		},
		ConformanceRow{
			name:    'a server span for an unknown method'
			options: on_route('ANY', '/coffee', fn (mut r web.Request) web.Response {
				return web.text(r.method)
			})
			run:     fn (c &Client) {
				c.request('BREW', '/coffee', RequestOptions{})
			}
			span:    'HTTP /coffee'
			kind:    .server
			attrs:   {
				'http.request.method':          '_OTHER'
				'http.request.method_original': 'BREW'
				'http.response.status_code':    '200'
			}
		},
		ConformanceRow{
			name:        'a client span for a 4xx response'
			options:     on_route('GET', '/lookup', fn (mut r web.Request) web.Response {
				httpclient.ensure_successful().get(r, 'https://api.example.com/missing?key=value') or {}
				return web.no_content()
			})
			run:         fn (c &Client) {
				mut fake := httpclienttest.new(c.context())
				fake.respond('api.example.com/missing*', httpclienttest.status(404))
				c.get('/lookup')
			}
			span:        'GET'
			kind:        .client
			attrs:       {
				'http.request.method':       'GET'
				'http.response.status_code': '404'
				'url.full':                  'https://api.example.com/missing?key=REDACTED'
				'server.address':            'api.example.com'
			}
			failed:      true
			error_type:  '404'
			description: 'HTTP 404'
		},
		ConformanceRow{
			name:        'the failed first attempt of a retried request'
			options:     on_route('GET', '/retry', retried)
			run:         retrying
			span:        'GET'
			kind:        .client
			attrs:       {
				'http.response.status_code': '503'
			}
			failed:      true
			error_type:  '503'
			description: 'HTTP 503'
		},
		ConformanceRow{
			name:    'the successful second attempt of a retried request'
			options: on_route('GET', '/retry', retried)
			run:     retrying
			span:    'GET'
			index:   1
			kind:    .client
			attrs:   {
				'http.response.status_code': '200'
				'http.request.resend_count': '1'
			}
		},
		ConformanceRow{
			name:        'a client span for a refused connection'
			options:     on_route('GET', '/refused', fn (mut r web.Request) web.Response {
				httpclient.get(r, 'http://127.0.0.1:1/') or {}
				return web.no_content()
			})
			run:         getting('/refused')
			span:        'GET'
			kind:        .client
			failed:      true
			error_type:  'connection_refused'
			description: 'connection_refused'
		},
		ConformanceRow{
			name:        'a client span for a timeout'
			options:     on_route('GET', '/slow', fn [slow_port] (mut r web.Request) web.Response {
				httpclient.timeout(20 * time.millisecond).get(r, 'http://127.0.0.1:${slow_port}/') or {}
				return web.no_content()
			})
			run:         getting('/slow')
			span:        'GET'
			kind:        .client
			failed:      true
			error_type:  'timeout'
			description: 'timeout'
		},
		ConformanceRow{
			name:        'a failed query on SQLite'
			options:     on_database('sqlite::memory:', failing_query)
			run:         getting('/query')
			span:        'SELECT apptest_missing'
			kind:        .client
			attrs:       {
				'db.system.name':    'sqlite'
				'db.operation.name': 'SELECT'
			}
			failed:      true
			error_type:  '_OTHER'
			description: 'database error'
		},
		ConformanceRow{
			name:        'a failed query on PostgreSQL'
			needs:       'LARAVEL_TEST_POSTGRES_URL'
			options:     on_database(os.getenv('LARAVEL_TEST_POSTGRES_URL'), failing_query)
			run:         getting('/query')
			span:        'SELECT apptest_missing'
			kind:        .client
			attrs:       {
				'db.system.name':          'postgresql'
				'db.response.status_code': '42P01'
			}
			failed:      true
			error_type:  '42P01'
			description: 'database error 42P01'
		},
		ConformanceRow{
			name:        'a failed query on MySQL'
			needs:       'LARAVEL_TEST_MYSQL_URL'
			options:     on_database(os.getenv('LARAVEL_TEST_MYSQL_URL'), failing_query)
			run:         getting('/query')
			span:        'SELECT apptest_missing'
			kind:        .client
			attrs:       {
				'db.system.name':          'mysql'
				'db.response.status_code': '1146'
			}
			failed:      true
			error_type:  '1146'
			description: 'database error 1146'
		},
		ConformanceRow{
			name:        'a server span for an app error wrapping a failed query'
			needs:       'LARAVEL_TEST_POSTGRES_URL'
			options:     on_database(os.getenv('LARAVEL_TEST_POSTGRES_URL'), fn (mut r web.Request) web.Response {
				db.exec(r, 'select * from apptest_missing') or {
					return web.fail(ChargeError{
						cause: err
					})
				}
				return web.no_content()
			})
			run:         getting('/query')
			span:        'GET /query'
			kind:        .server
			failed:      true
			error_type:  '42P01'
			description: 'database error 42P01'
		},
		ConformanceRow{
			name:        'a failed Redis command'
			needs:       'LARAVEL_TEST_REDIS_URL'
			options:     fn () laravel.Options {
				return laravel.Options{
					...on_route('GET', '/redis', fn (mut r web.Request) web.Response {
						mut client := redis.from(r)
						client.do(r, 'BREWCOFFEE') or {}
						return web.no_content()
					})()
					configure: fn (mut cfg config.Config, mut _ config.Env) {
						cfg.redis.connections['default'] = config.RedisConnection{
							url: os.getenv('LARAVEL_TEST_REDIS_URL')
							db:  9
						}
					}
				}
			}
			run:         getting('/redis')
			span:        'BREWCOFFEE'
			kind:        .client
			attrs:       {
				'db.system.name':    'redis'
				'db.operation.name': 'BREWCOFFEE'
			}
			failed:      true
			error_type:  'ERR'
			description: 'redis error ERR'
		},
		ConformanceRow{
			name:        "a cache read whose value doesn't decode"
			options:     on_route('GET', '/cache', fn (mut r web.Request) web.Response {
				cache.put(r, 'visits', 'many', time.minute) or {}
				cache.get[int](r, 'visits') or {}
				return web.no_content()
			})
			run:         getting('/cache')
			span:        'cache.get'
			kind:        .client
			attrs:       {
				'cache.key': 'visits'
			}
			failed:      true
			error_type:  'decode'
			description: 'cache decode failed'
		},
		ConformanceRow{
			name:        'an email that Resend rejects'
			options:     on_provider(fn (mut r web.Request) ! {
				mail.use('resend').to(mail.addr('a@example.com')).send(r, PolicyMail{})!
			})
			run:         fn (c &Client) {
				echo_providers(c)
				c.get('/send')
			}
			span:        'mail.send'
			kind:        .client
			attrs:       {
				'mail.transport': 'resend'
			}
			failed:      true
			error_type:  '422'
			description: 'Resend rejected the email with HTTP 422'
		},
		ConformanceRow{
			name:        'an email that SES rejects'
			options:     on_provider(fn (mut r web.Request) ! {
				mail.use('ses').to(mail.addr('a@example.com')).send(r, PolicyMail{})!
			})
			run:         fn (c &Client) {
				echo_providers(c)
				c.get('/send')
			}
			span:        'mail.send'
			kind:        .client
			attrs:       {
				'mail.transport': 'ses'
			}
			failed:      true
			error_type:  '422'
			description: 'SES rejected the email with HTTP 422'
		},
		ConformanceRow{
			name:        'an SMS that Telnyx rejects'
			options:     on_provider(fn (mut r web.Request) ! {
				sms.use('telnyx').to('+15550000001').send(r, 'hi')!
			})
			run:         fn (c &Client) {
				echo_providers(c)
				c.get('/send')
			}
			span:        'sms.send'
			kind:        .client
			attrs:       {
				'sms.driver': 'telnyx'
			}
			failed:      true
			error_type:  '422'
			description: 'Telnyx rejected the message with HTTP 422'
		},
		ConformanceRow{
			name:        'a failed job'
			options:     fn () laravel.Options {
				return laravel.Options{
					...on_route('GET', '/job', fn (mut r web.Request) web.Response {
						queue.dispatch_sync(r, PolicyJob{ fail: true }) or {}
						return web.no_content()
					})()
					jobs: [queue.job[PolicyJob]()]
				}
			}
			run:         getting('/job')
			span:        'reports.build'
			kind:        .consumer
			attrs:       {
				'messaging.system':         'sync'
				'messaging.operation.name': 'process'
				'messaging.operation.type': 'process'
			}
			failed:      true
			error_type:  '_OTHER'
			description: "the report couldn't be built"
		},
		ConformanceRow{
			name:        'a command that exits with a status'
			options:     on_command('reports:check', fn (_ context.Context) ! {
				return console.exit(3)
			})
			run:         running('reports:check')
			span:        'reports:check'
			attrs:       {
				'process.exit.code': '3'
			}
			failed:      true
			error_type:  '3'
			description: 'exited with code 3'
		},
		ConformanceRow{
			name:        'a scheduled shell task that exits with a status'
			options:     on_schedule(fn (mut s schedule.Schedule) {
				s.shell('exit 3').every_minute()
			})
			run:         running('schedule:run')
			span:        'exit 3'
			failed:      true
			error_type:  '3'
			description: 'exited with code 3'
		},
		ConformanceRow{
			name:        'a scheduled shell task that a signal ends'
			options:     on_schedule(fn (mut s schedule.Schedule) {
				s.shell('kill -9 $$').every_minute()
			})
			run:         running('schedule:run')
			span:        'kill -9 $$'
			failed:      true
			error_type:  'signal'
			description: 'the process exited with a signal'
		},
		ConformanceRow{
			name:        "a request that's never sent"
			options:     on_route('GET', '/invalid', fn (mut r web.Request) web.Response {
				httpclient.get(r, 'ftp://files.example.com/export?token=${marker_query}') or {
					return web.fail(err)
				}
				return web.no_content()
			})
			run:         getting('/invalid')
			span:        'GET /invalid'
			kind:        .server
			failed:      true
			error_type:  'invalid'
			description: 'the HTTP request is invalid'
		},
		ConformanceRow{
			name:        'a request that no fake answers'
			options:     on_route('GET', '/stray', fn (mut r web.Request) web.Response {
				httpclient.get(r, 'https://api.example.com/stray') or {}
				return web.no_content()
			})
			run:         fn (c &Client) {
				mut fake := httpclienttest.new(c.context())
				fake.prevent_stray_requests()
				c.get('/stray')
			}
			span:        'GET'
			kind:        .client
			failed:      true
			error_type:  'stray'
			description: 'no fake answers the HTTP request'
		},
		ConformanceRow{
			name:        'a command that fails'
			options:     on_command('reports:import', fn (_ context.Context) ! {
				return error('the import failed')
			})
			run:         running('reports:import')
			span:        'reports:import'
			attrs:       {
				'process.exit.code': '1'
			}
			failed:      true
			error_type:  '_OTHER'
			description: 'the import failed'
		},
		ConformanceRow{
			name:        'background work that fails'
			options:     on_command('reports:mail', fn (ctx context.Context) ! {
				laravel.background(ctx, fn (_ context.Context) ! {
					return error('the mail server is down')
				})
			})
			run:         running('reports:mail')
			span:        'background'
			failed:      true
			error_type:  '_OTHER'
			description: 'the mail server is down'
		},
	]
}

// The Go port's TestSpansConformToTheExportPolicy: each kind of span's
// kind, attributes and, for a failure, its error.type and description.
fn test_spans_conform_to_the_export_policy() {
	mut problems := []string{}
	for row in conformance() {
		if row.needs != '' && os.getenv(row.needs) == '' {
			eprintln('skipped ${row.name}: ${row.needs} is not set')
			continue
		}
		mut exporter := tracing.new_memory_exporter()
		mut c := new(policy_options(row.options(), mut exporter), Setup{})
		row.run(c)
		named := exporter.spans().filter(it.name == row.span)
		if named.len <= row.index {
			problems << '${row.name}: no span ${row.span} (number ${row.index + 1}) among ${exporter.spans().map(it.name)}'
			c.close()
			continue
		}
		span := named[row.index]
		if span.kind != row.kind {
			problems << '${row.name}: the span is ${span.kind}, want ${row.kind}'
		}
		for key, want in row.attrs {
			got := span.attr(key).text()
			if got != want {
				problems << '${row.name}: ${key} is "${got}", want "${want}"'
			}
		}
		error_type := if span.has_attr('error.type') { span.attr('error.type').text() } else { '' }
		if row.failed && (span.status != .error || span.description != row.description
			|| error_type != row.error_type) {
			problems << '${row.name}: the span failed with ${span.status} "${span.description}" and error.type "${error_type}", want "${row.error_type}" and "${row.description}"'
		} else if !row.failed && (span.status == .error || error_type != '') {
			problems << '${row.name}: the span failed with "${span.description}" and error.type "${error_type}", want it to succeed'
		}
		c.close()
	}
	assert problems.len == 0, problems.join('\n')
}

// The Go port's TestOnlyTelemetryEndMarksSpansAsFailed: no framework code
// but the SDK's end sets a span's status or error.type, so every failure
// goes through the summary that chooses what it exports.
fn test_only_ending_a_span_marks_it_as_failed() {
	root := os.dir(os.dir(@FILE))
	mut problems := []string{}
	for path in os.walk_ext(root, '.v') {
		if path.ends_with('_test.v') || path.contains('/laraveltest/') || path.contains('/testdata/')
			|| path.ends_with(os.join_path('tracing', 'sdk.v')) {
			continue
		}
		source := os.read_file(path) or { continue }
		for forbidden in ['.status = .error', "'error.type'"] {
			if source.contains(forbidden) {
				problems << '${path} has ${forbidden}: end a failed span with its error, whose summary chooses its error.type and description'
			}
		}
	}
	assert problems.len == 0, problems.join('\n')
}
