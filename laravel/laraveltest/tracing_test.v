// The Go port's tracing_test.go: requests, commands, jobs, background
// work, ticks and scheduled tasks are spans, with the statements, cache
// operations, outgoing requests, emails and texts inside them, and log
// lines are their events.
module laraveltest

import context
import os
import net.http
import sync
import time
import x.json2
import laravel
import laravel.cache
import laravel.config
import laravel.log
import laravel.mail
import laravel.sms
import laravel.mail.resend
import laravel.mail.ses
import laravel.schedule
import laravel.console
import laravel.queue
import laravel.db
import laravel.db.sqlite
import laravel.httpclient
import laravel.httpclienttest
import laravel.routing
import laravel.tracing
import laravel.web

const incoming_trace = '4bf92f3577b34da6a3ce929d0e0e4736'
const incoming_parent = '00f067aa0ba902b7'

// traced_options returns options whose spans exporter keeps as each ends.
// A command continues the trace the process's TRACEPARENT names, so the
// test process's own is removed.
fn traced_options(opts laravel.Options, mut exporter tracing.MemoryExporter) laravel.Options {
	os.unsetenv('TRACEPARENT')
	os.unsetenv('TRACESTATE')
	return laravel.Options{
		...opts
		tracer: tracing.Tracer(tracing.with_syncer(exporter))
	}
}

// Noted is what a test notes down from inside the application.
@[heap]
struct Noted {
mut:
	mu    &sync.Mutex = sync.new_mutex()
	items []string
}

fn (mut n Noted) add(item string) {
	n.mu.lock()
	n.items << item
	n.mu.unlock()
}

fn (mut n Noted) all() []string {
	n.mu.lock()
	defer {
		n.mu.unlock()
	}
	return n.items.clone()
}

fn span_named(spans []tracing.SpanData, name string) tracing.SpanData {
	for span in spans {
		if span.name == name {
			return span
		}
	}
	panic('no span is named "${name}": the spans are ${spans.map(it.name)}')
}

fn has_span(spans []tracing.SpanData, name string) bool {
	return spans.any(it.name == name)
}

fn assert_child(child tracing.SpanData, parent tracing.SpanData) {
	assert child.parent.span_id == parent.context.span_id
		&& child.context.trace_id == parent.context.trace_id, 'the span "${child.name}"\'s parent is ${child.parent.span_id}, want "${parent.name}"\'s span ${parent.context.span_id}'
}

fn sqlite_traced_options(name string) laravel.Options {
	dir := os.join_path(os.temp_dir(), 'laravel_tracing_${name}_${os.getpid()}')
	os.mkdir_all(dir) or {}
	return laravel.Options{
		root:    '/nonexistent-laravel-root'
		env:     {
			'DATABASE_URL': 'sqlite:${dir}/database.sqlite'
		}
		drivers: [sqlite.driver]
	}
}

fn test_a_request_is_a_span_with_the_work_it_does_inside() {
	mut exporter := tracing.new_memory_exporter()
	c := new(traced_options(laravel.Options{
		...sqlite_traced_options('request')
		routes: laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.get('/posts/{post}', fn (mut r web.Request) web.Response {
					ctx, mut span := tracing.start(r, 'LoadPost', tracing.str_attr('post.id',
						r.path_value('post')))
					title := db.select_one[string](ctx, 'select ? as title', 'a secret title') or {
						span.end(none)
						return web.fail(err)
					}
					span.end(none)
					cache.get[string](r, 'post:7') or { return web.fail(err) }
					httpclient.get(r, 'https://api.example.com/posts/7?key=secret') or {
						return web.fail(err)
					}
					return web.text(title)
				})
				route.get('/down', fn (mut _ web.Request) web.Response {
					return web.abort(503)
				})
			}
		}
	}, mut exporter), Setup{})
	mut fake := httpclienttest.new(c.context())
	mut sent := &Noted{}
	fake.respond('api.example.com/*', httpclienttest.answer_func(fn [mut sent] (req &httpclienttest.Request) httpclienttest.Answer {
		sent.add(req.header.get('traceparent'))
		return httpclienttest.json({
			'likes': 3
		})
	}))

	c.with_header('traceparent', '00-${incoming_trace}-${incoming_parent}-01').get('/posts/7').assert_ok().assert_see('a secret title')

	mut spans := exporter.spans()
	request := span_named(spans, 'GET /posts/{post}')
	assert request.kind == .server && request.context.trace_id == incoming_trace
		&& request.parent.span_id == incoming_parent && request.parent.remote, "the request's span doesn't continue the incoming traceparent"
	assert request.attr('http.route').as_string() == '/posts/{post}'
	assert request.attr('http.response.status_code').as_int() == 200 && request.status != .error

	own := span_named(spans, 'LoadPost')
	assert_child(own, request)
	assert own.attr('post.id').as_string() == '7'

	query := span_named(spans, 'SELECT')
	assert_child(query, own)
	assert query.attr('db.query.text').as_string() == 'select ? as title'
	assert query.attr('db.system.name').as_string() == 'sqlite'
	assert !query.has_attr('db.collection.name'), 'a SELECT without a table names one'

	cached := span_named(spans, 'cache.get')
	assert_child(cached, request)
	assert !cached.attr('cache.hit').as_bool() && cached.attr('cache.store').as_string() == 'memory', '${cached.attrs}'

	outgoing := span_named(spans, 'GET')
	assert_child(outgoing, request)
	assert outgoing.kind == .client
		&& outgoing.attr('url.full').as_string() == 'https://api.example.com/posts/7?key=REDACTED'
		&& outgoing.attr('server.port').as_int() == 443, '${outgoing.attrs}'
	assert sent.all() == ['00-${incoming_trace}-${outgoing.context.span_id}-01'], 'the outgoing request sent ${sent.all()}'

	for span in spans {
		for a in span.attrs {
			assert !a.value.text().contains('secret'), 'the span "${span.name}" records ${a.key}=${a.value.text()}'
		}
	}

	exporter.reset()
	c.get('/down').assert_status(503)
	c.get('/missing').assert_not_found()
	spans = exporter.spans()
	down := span_named(spans, 'GET /down')
	assert down.status == .error && !down.parent.is_valid(), "the 503's span isn't a failed span starting its own trace"
	assert down.description == 'Service Unavailable' && down.attr('error.type').as_string() == '503'
	missing := span_named(spans, 'GET')
	assert missing.status != .error, "the 404's span is marked as failed, want only a 5xx to fail it"
}

// ReportCommand starts a span of its own and returns its error.
struct ReportCommand {
	name string
	err  ?IError
	long bool
	work fn (ctx context.Context) ! = unsafe { nil }
}

fn (c ReportCommand) name() string {
	return c.name
}

fn (c ReportCommand) description() string {
	return ''
}

fn (c ReportCommand) long_running() bool {
	return c.long
}

fn (c ReportCommand) run(ctx context.Context, mut _ console.Console) ! {
	if c.work != unsafe { nil } {
		return c.work(ctx)
	}
	if c.long {
		for _ in 0 .. 2 {
			_, mut span := tracing.start(ctx, 'feeds:refresh')
			span.end(none)
		}
		return
	}
	_, mut span := tracing.start(ctx, 'Summarize')
	span.end(none)
	if err := c.err {
		return err
	}
}

fn test_a_command_is_a_span_unless_it_is_long_running() {
	mut exporter := tracing.new_memory_exporter()
	c := new(traced_options(laravel.Options{
		root:     '/nonexistent-laravel-root'
		commands: [
			console.Command(ReportCommand{
				name: 'reports:generate'
			}),
			ReportCommand{
				name: 'reports:fail'
				err:  error("the report's data is missing")
			},
			ReportCommand{
				name: 'reports:exit'
				err:  console.exit(3)
			},
			ReportCommand{
				name: 'feeds:watch'
				long: true
			},
		]
	}, mut exporter), Setup{})

	c.command('reports:generate').assert_successful()
	c.command('reports:fail').assert_failed()
	c.command('reports:exit').assert_exit_code(3)
	c.command('feeds:watch').assert_successful()

	spans := exporter.spans()
	for name, want in {
		'reports:generate': 0
		'reports:fail':     1
		'reports:exit':     3
	} {
		span := span_named(spans, name)
		assert span.attr('process.exit.code').as_int() == want
			&& (span.status == .error) == (want != 0), "${name}'s span has exit code ${span.attr('process.exit.code').as_int()} and status ${span.status}"
	}
	summaries := spans.filter(it.name == 'Summarize')
	assert summaries.len == 3
		&& summaries[0].parent.span_id == span_named(spans, 'reports:generate').context.span_id, "want one Summarize span inside each command's span"
	assert span_named(spans, 'reports:fail').has_event("the report's data is missing"), "the failed command's span doesn't record its reported error"

	mut refreshes := []string{}
	for span in spans {
		assert span.name != 'feeds:watch', 'the long-running command has a span, want none'
		if span.name == 'feeds:refresh' {
			assert !span.parent.is_valid(), "a refresh's parent is ${span.parent.span_id}, want it to start a trace"
			refreshes << span.context.trace_id
		}
	}
	assert refreshes.len == 2 && refreshes[0] != refreshes[1], 'the refreshes are in traces ${refreshes}, want two traces of their own'
}

fn test_background_work_is_a_span_inside_its_caller() {
	mut exporter := tracing.new_memory_exporter()
	c := new(traced_options(laravel.Options{
		root:     '/nonexistent-laravel-root'
		commands: [
			console.Command(ReportCommand{
				name: 'reports:mail'
				work: fn (ctx context.Context) ! {
					laravel.background(ctx, fn (_ context.Context) ! {
						return error('the mail server is down')
					})
				}
			}),
		]
	}, mut exporter), Setup{})

	c.command('reports:mail').assert_successful()

	spans := exporter.spans()
	background := span_named(spans, 'background')
	assert_child(background, span_named(spans, 'reports:mail'))
	assert background.status == .error && background.description == 'the mail server is down', background.description
	assert background.has_event('the mail server is down'), "the background span's events are ${background.events.map(it.name)}, want the reported error"
}

// TracedJob fails when fail is set.
struct TracedJob {
	fail bool
}

fn (j TracedJob) job_name() string {
	return 'reports.build'
}

fn (j TracedJob) handle(_ context.Context) ! {
	if j.fail {
		return error("the report couldn't be built")
	}
}

fn test_a_job_continues_the_trace_that_dispatched_it() {
	mut exporter := tracing.new_memory_exporter()
	c := new(traced_options(laravel.Options{
		root:       '/nonexistent-laravel-root'
		drivers:    [sqlite.driver]
		env:        {
			'QUEUE_CONNECTION': 'database'
		}
		migrations: [
			db.Migration{
				name: '0001_01_01_000002_create_jobs_table'
				run:  queue.create_tables
			},
		]
		jobs:       [queue.job[TracedJob]()]
		routes: laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.post('/reports', fn (mut r web.Request) web.Response {
					queue.chain(queue.step(TracedJob{}), queue.step(TracedJob{ fail: true })).dispatch(r) or {
						return web.fail(err)
					}
					return web.no_content()
				})
			}
		}
	}, mut exporter), refresh_database: true)
	exporter.reset()

	c.post('/reports', {}).assert_no_content()
	c.command('queue:work --stop-when-empty').assert_successful()

	spans := exporter.spans()
	request := span_named(spans, 'POST /reports')
	insert := span_named(spans, 'INSERT jobs')
	assert_child(insert, request)
	assert insert.attr('db.system.name').as_string() == 'sqlite'
	assert insert.attr('db.operation.name').as_string() == 'INSERT'
	assert insert.attr('db.collection.name').as_string() == 'jobs'

	mut jobs := []tracing.SpanData{}
	for span in spans {
		if span.name == 'reports.build' {
			jobs << span
		} else {
			assert span.name in ['INSERT jobs', 'POST /reports'], 'the worker sent a span "${span.name}", want only the jobs\' spans and the chain\'s insert'
		}
	}
	assert jobs.len == 2, 'got ${jobs.len} job spans, want one for each job in the chain'
	assert_child(jobs[0], request)
	assert_child(jobs[1], jobs[0])
	assert jobs[0].kind == .consumer && jobs[0].attr('messaging.system').as_string() == 'database'
		&& jobs[0].attr('messaging.destination.name').as_string() == 'default'
		&& jobs[0].status != .error, '${jobs[0].attrs}'
	assert jobs[1].status == .error && jobs[1].description == "the report couldn't be built", jobs[1].description
	assert jobs[1].has_event("the report couldn't be built"), "the failing job's span events are ${jobs[1].events.map(it.name)}"
}

// Collector is an OTLP endpoint that keeps the export requests it's sent.
@[heap]
struct Collector {
mut:
	mu       &sync.Mutex = sync.new_mutex()
	problems []string
	bodies   [][]u8
}

fn (mut c Collector) handle(req http.Request) http.Response {
	c.mu.lock()
	if req.url != '/v1/traces' || req.header.get_custom('x-api-key') or { '' } != 'secret' {
		c.problems << 'the exporter sent ${req.method} ${req.url} with x-api-key ${req.header.get_custom('x-api-key') or {
			''
		}}'
	}
	c.bodies << req.data.bytes()
	c.mu.unlock()
	return http.new_response(body: '')
}

// PbField is one field of a protobuf message.
struct PbField {
	field  int
	varint u64
	data   []u8
}

// pb_fields reads a protobuf message's fields: varints and
// length-delimited ones, which are all an OTLP export's are but fixed64
// times, kept as their bytes.
fn pb_fields(b []u8) []PbField {
	mut out := []PbField{}
	mut i := 0
	for i < b.len {
		tag, n := pb_varint(b, i)
		i += n
		field := int(tag >> 3)
		match tag & 7 {
			0 {
				v, m := pb_varint(b, i)
				i += m
				out << PbField{
					field:  field
					varint: v
				}
			}
			1 {
				out << PbField{
					field: field
					data:  b[i..i + 8]
				}
				i += 8
			}
			2 {
				size, m := pb_varint(b, i)
				i += m
				out << PbField{
					field: field
					data:  b[i..i + int(size)]
				}
				i += int(size)
			}
			5 {
				out << PbField{
					field: field
					data:  b[i..i + 4]
				}
				i += 4
			}
			else {
				panic('unexpected wire type ${tag & 7}')
			}
		}
	}
	return out
}

fn pb_varint(b []u8, at int) (u64, int) {
	mut v := u64(0)
	mut shift := u32(0)
	mut i := at
	for {
		c := b[i]
		v |= u64(c & 0x7f) << shift
		i++
		if c & 0x80 == 0 {
			break
		}
		shift += 7
	}
	return v, i - at
}

fn pb_children(b []u8, field int) [][]u8 {
	return pb_fields(b).filter(it.field == field).map(it.data)
}

fn test_the_otlp_exporter_sends_sampled_spans_when_the_app_closes() {
	mut collector := &Collector{}
	port := 41000 + os.getpid() % 20000
	mut server := &http.Server{
		addr:    '127.0.0.1:${port}'
		handler: collector
	}
	spawn fn [mut server] () {
		server.listen_and_serve()
	}()
	server.wait_till_running() or { panic(err) }
	defer {
		server.close()
	}
	os.unsetenv('TRACEPARENT')
	mut c := new(laravel.Options{
		root:   '/nonexistent-laravel-root'
		env:    {
			'APP_NAME':                          'Storefront'
			'OTEL_SDK_DISABLED':                 'false'
			'OTEL_EXPORTER_OTLP_ENDPOINT':       'http://127.0.0.1:${port}/'
			'OTEL_EXPORTER_OTLP_TRACES_HEADERS': 'x-api-key=secret'
			'OTEL_RESOURCE_ATTRIBUTES':          'deployment.environment.name=production'
			'OTEL_TRACES_SAMPLER':               'parentbased_traceidratio'
			'OTEL_TRACES_SAMPLER_ARG':           '0'
		}
		routes: laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.get('/', fn (mut _ web.Request) web.Response {
					return web.text('home')
				})
			}
		}
	}, Setup{})
	c.get('/').assert_ok()
	c.with_header('traceparent', '00-${incoming_trace}-${incoming_parent}-01').get('/').assert_ok()
	// Closing the application exports the spans that wait.
	c.close()

	collector.mu.lock()
	defer {
		collector.mu.unlock()
	}
	assert collector.problems.len == 0, collector.problems.str()
	mut traces := []string{}
	mut resource := map[string]string{}
	for body in collector.bodies {
		for rs in pb_children(body, 1) {
			for res in pb_children(rs, 1) {
				for kv in pb_children(res, 1) {
					key := pb_children(kv, 1)[0].bytestr()
					values := pb_children(pb_children(kv, 2)[0], 1)
					resource[key] = if values.len > 0 { values[0].bytestr() } else { '' }
				}
			}
			for scope in pb_children(rs, 2) {
				for span in pb_children(scope, 2) {
					traces << pb_children(span, 1)[0].hex()
				}
			}
		}
	}
	assert traces == [incoming_trace], 'exported spans in traces ${traces}, want only the span that continued a sampled trace'
	assert resource['service.name'] == 'Storefront'
		&& resource['deployment.environment.name'] == 'production', '${resource}'
}

fn test_an_application_without_an_exporter_starts_no_spans() {
	mut seen := &Noted{}
	c := new(laravel.Options{
		root:   '/nonexistent-laravel-root'
		routes: laravel.Routes{
			web: fn [mut seen] (mut route routing.Router, _ &config.Config) {
				route.get('/', fn [mut seen] (mut r web.Request) web.Response {
					seen.add(tracing.span_context_of(r).is_valid().str())
					_, mut span := tracing.start(r, 'LoadPost')
					seen.add(span.span_context().is_valid().str())
					span.end(none)
					return web.text('home')
				})
			}
		}
	}, Setup{})

	c.with_header('traceparent', '00-${incoming_trace}-${incoming_parent}-01').get('/').assert_ok()

	assert seen.all() == ['false', 'false'], "the request's context or tracing.start holds a span, want none"
}

// Discard is a writer that drops what it's written.
struct Discard {}

fn (d Discard) write(buf []u8) !int {
	return buf.len
}

// Kept is a writer that keeps what it's written.
@[heap]
struct Kept {
mut:
	mu  &sync.Mutex = sync.new_mutex()
	buf []u8
}

fn (mut k Kept) write(buf []u8) !int {
	k.mu.lock()
	k.buf << buf
	k.mu.unlock()
	return buf.len
}

fn (mut k Kept) text() string {
	k.mu.lock()
	defer {
		k.mu.unlock()
	}
	return k.buf.bytestr()
}

fn reporting_routes(message string) laravel.Routes {
	return laravel.Routes{
		web: fn [message] (mut route routing.Router, _ &config.Config) {
			route.get('/orders', fn [message] (mut r web.Request) web.Response {
				web.report(r, error(message))
				return web.no_content()
			})
		}
	}
}

fn log_base(name string) string {
	base := os.join_path(os.temp_dir(), 'laravel_tracing_${name}_${os.getpid()}')
	os.rmdir_all(base) or {}
	os.mkdir_all(base) or { panic(err) }
	return base
}

fn events_named(span tracing.SpanData, name string) int {
	return span.events.filter(it.name == name).len
}

fn test_json_channels_record_span_events_once() {
	// JSON alone.
	mut exporter := tracing.new_memory_exporter()
	mut c := new(traced_options(laravel.Options{
		root:   log_base('json_once')
		env:    {
			'LOG_CHANNEL':       'daily'
			'LOG_DAILY_LEVEL':   'info'
			'LOG_DAILY_FORMAT':  'json'
		}
		routes: reporting_routes('order failed')
	}, mut exporter), Setup{})
	c.get('/orders').assert_no_content()
	request := span_named(exporter.spans(), 'GET /orders')
	assert events_named(request, 'order failed') == 1, '${request.events.map(it.name)}'
	c.close()

	// Text and JSON channels, with log_handler wrapping web.log_handler.
	mut kept := &Kept{}
	mut mixed := tracing.new_memory_exporter()
	mut m := new(traced_options(laravel.Options{
		root:        log_base('json_mixed')
		env:         {
			'LOG_CHANNEL':       'stderr,daily'
			'LOG_STDERR_LEVEL':  'error'
			'LOG_STDERR_FORMAT': 'text'
			'LOG_DAILY_LEVEL':   'info'
			'LOG_DAILY_FORMAT':  'json'
		}
		log_handler: fn [mut kept] (next log.Handler, _ &config.Env) log.Handler {
			extra := log.new_text_handler(kept, level: log.level_error)
			return log.Handler(log.new_multi_handler(next, web.log_handler(extra)))
		}
		routes:      reporting_routes('payment failed')
	}, mut mixed), Setup{})
	m.get('/orders').assert_no_content()
	assert kept.text().contains('payment failed'), 'the extra handler never received the error record'
	paid := span_named(mixed.spans(), 'GET /orders')
	assert events_named(paid, 'payment failed') == 1, '${paid.events.map(it.name)}'
	m.close()

	// Attributes added with with and with_group are on the events.
	mut own := tracing.new_memory_exporter()
	mut provider := tracing.with_syncer(own)
	ctx, mut span := provider.start(context.background(), 'charge', .internal, time.now(),
		[])
	logger := log.new(web.log_handler(log.new_text_handler(Discard{}, log.HandlerOptions{}))).with(log.attr('service',
		'shop')).with_group('billing').with(log.attr('currency', 'usd'))
	logger.info(ctx, 'charged', log.attr('cents', 500))
	span.end(none)
	charge := span_named(own.spans(), 'charge')
	assert charge.events.len == 1
	mut attrs := map[string]string{}
	for a in charge.events[0].attrs {
		attrs[a.key] = a.value.text()
	}
	for key, want in {
		'level':            'INFO'
		'service':          'shop'
		'billing.currency': 'usd'
		'billing.cents':    '500'
	} {
		assert attrs[key] == want, 'the span event attribute ${key} is ${attrs[key]}, want ${want}: ${attrs}'
	}
}

fn daily_entry(base string) map[string]json2.Any {
	written := os.read_file(os.join_path(base, 'storage', 'logs', 'laravel-${time.now().ymmdd()}.log')) or {
		panic(err)
	}
	return (json2.decode[json2.Any](written.trim_space()) or {
		panic('invalid JSON ${written}: ${err}')
	}).as_map()
}

fn test_json_log_lines_include_trace_and_span_ids_when_tracing_is_active() {
	base := log_base('json_ids')
	json_env := {
		'LOG_CHANNEL':      'daily'
		'LOG_DAILY_LEVEL':  'info'
		'LOG_DAILY_FORMAT': 'json'
	}
	mut exporter := tracing.new_memory_exporter()
	mut c := new(traced_options(laravel.Options{
		root:   base
		env:    json_env
		routes: reporting_routes('traced failure')
	}, mut exporter), Setup{})
	c.with_header('traceparent', '00-${incoming_trace}-${incoming_parent}-01').get('/orders').assert_no_content()
	request := span_named(exporter.spans(), 'GET /orders')
	c.close()
	entry := daily_entry(base)
	assert entry['trace_id'] or { '' }.str() == incoming_trace
		&& entry['span_id'] or { '' }.str() == request.context.span_id, '${entry}'

	// Without tracing, JSON lines have neither.
	untraced_base := log_base('json_no_ids')
	mut u := new(laravel.Options{
		root:   untraced_base
		env:    json_env
		routes: reporting_routes('untraced failure')
	}, Setup{})
	u.get('/orders').assert_no_content()
	u.close()
	plain := daily_entry(untraced_base)
	assert 'trace_id' !in plain && 'span_id' !in plain, '${plain}'
}

fn test_a_custom_handler_wrapped_with_web_log_handler_includes_trace_and_span_ids() {
	mut kept := &Kept{}
	mut exporter := tracing.new_memory_exporter()
	c := new(traced_options(laravel.Options{
		root:   '/nonexistent-laravel-root'
		logger: log.new(web.log_handler(log.new_json_handler(kept, log.HandlerOptions{})))
		routes: reporting_routes('custom traced failure')
	}, mut exporter), Setup{})
	c.with_header('traceparent', '00-${incoming_trace}-${incoming_parent}-01').get('/orders').assert_no_content()
	request := span_named(exporter.spans(), 'GET /orders')
	lines := kept.text().trim_space().split('\n').filter(it.contains('custom traced failure'))
	assert lines.len == 1, kept.text()
	entry := (json2.decode[json2.Any](lines[0]) or { panic(err) }).as_map()
	assert entry['trace_id'] or { '' }.str() == incoming_trace
		&& entry['span_id'] or { '' }.str() == request.context.span_id, '${entry}'
}

// TracedMail is a plain email.
struct TracedMail {}

fn (m TracedMail) build() mail.Message {
	return mail.Message{
		subject: 'Hello'
		text:    'Hi there'
	}
}

fn test_package_log_levels_filter_span_events() {
	mut exporter := tracing.new_memory_exporter()
	c := new(traced_options(laravel.Options{
		...sqlite_traced_options('levels')
		root:   log_base('levels')
		env:    {
			'APP_ENV':          'production'
			'DATABASE_URL':     'sqlite:${log_base('levels_db')}/database.sqlite'
			'LOG_LEVEL':        'info,sms=debug'
			'LOG_CHANNEL':      'daily'
			'LOG_DAILY_FORMAT': 'json'
		}
		routes: laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.get('/orders', fn (mut r web.Request) web.Response {
					db.select_one[int](r, 'select 1') or { return web.fail(err) }
					sms.to('+15555550199').send(r, 'hello') or { return web.fail(err) }
					return web.no_content()
				})
			}
		}
	}, mut exporter), Setup{})
	// In production, a request needs its Host.
	c.with_header('Host', 'localhost').get('/orders').assert_no_content()

	spans := exporter.spans()
	request := span_named(spans, 'GET /orders')
	for event in request.events {
		assert event.name != 'query' && !event.name.starts_with('GET /orders'), 'the request span recorded the suppressed debug event ${event.name}: ${request.events.map(it.name)}'
	}
	assert span_named(spans, 'sms.send').has_event('SMS sent'), 'sms=debug enables the SMS sent event'
}

fn test_cache_mail_and_sms_logs_attach_to_their_spans() {
	mut exporter := tracing.new_memory_exporter()
	c := new(traced_options(laravel.Options{
		root:   log_base('attach')
		env:    {
			'LOG_LEVEL':        'debug'
			'LOG_CHANNEL':      'daily'
			'LOG_DAILY_FORMAT': 'json'
		}
		routes: laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.get('/notify', fn (mut r web.Request) web.Response {
					cache.put(r, 'k', 'v', time.minute) or { return web.fail(err) }
					cache.get[string](r, 'k') or { return web.fail(err) }
					cache.forget(r, 'k') or { return web.fail(err) }
					mail.to(mail.addr('user@example.com')).send(r, TracedMail{}) or {
						return web.fail(err)
					}
					sms.to('+15555550199').send(r, 'hi') or { return web.fail(err) }
					return web.no_content()
				})
			}
		}
	}, mut exporter), Setup{})
	c.get('/notify').assert_no_content()

	spans := exporter.spans()
	for name, want in {
		'cache.put':    'cache written'
		'cache.get':    'cache hit'
		'cache.remove': 'cache forgotten'
		'mail.send':    'mail sent'
		'sms.send':     'SMS sent'
	} {
		span := span_named(spans, name)
		assert span.has_event(want), '${name} span events are ${span.events.map(it.name)}, want ${want}'
	}
}

fn test_health_checks_and_the_reload_stream_are_not_spans() {
	mut exporter := tracing.new_memory_exporter()
	c := new(traced_options(laravel.Options{
		root:   '/nonexistent-laravel-root'
		env:    {
			'APP_DEBUG': 'true'
		}
		routes: laravel.Routes{
			health: '/up'
			web:    fn (mut route routing.Router, _ &config.Config) {
				route.get('/orders', fn (mut _ web.Request) web.Response {
					return web.no_content()
				})
			}
		}
	}, mut exporter), Setup{})

	c.get('/up').assert_ok()
	c.head('/up').assert_ok()
	c.get('/_laravel/reload').assert_ok()
	c.get('/orders').assert_no_content()

	names := exporter.spans().map(it.name)
	assert names == ['GET /orders'], 'the spans are ${names}, want only GET /orders'
}

fn test_the_app_context_and_ticks_carry_the_tracer() {
	mut exporter := tracing.new_memory_exporter()
	c := new(traced_options(laravel.Options{
		root:  '/nonexistent-laravel-root'
		ticks: [
			laravel.Tick{
				name:  'flush-counts'
				every: time.hour
				run:   fn (ctx context.Context) ! {
					_, mut span := tracing.start(ctx, 'flush-counts.run')
					span.end(none)
				}
			},
		]
	}, mut exporter), Setup{})

	_, mut direct := tracing.start(c.context(), 'direct.work')
	direct.end(none)
	c.app.run_tick('flush-counts', laravel.Host{ kind: .server })!

	spans := exporter.spans()
	span_named(spans, 'direct.work')
	assert_child(span_named(spans, 'flush-counts.run'), span_named(spans, 'flush-counts'))
}

fn test_database_spans_include_table_names() {
	mut exporter := tracing.new_memory_exporter()
	c := new(traced_options(laravel.Options{
		...sqlite_traced_options('tables')
		routes: laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.get('/orders', fn (mut r web.Request) web.Response {
					db.exec(r, 'drop table if exists "orders"') or { return web.fail(err) }
					db.exec(r, 'create table "orders" ("id" integer primary key, "status" text)') or {
						return web.fail(err)
					}
					db.exec(r, 'insert into "orders" ("id", "status") values (?, ?)', 1,
						'pending') or { return web.fail(err) }
					db.select_one[string](r, 'select "status" from "orders" where "id" = ?',
						1) or { return web.fail(err) }
					db.exec(r, 'update "orders" set "status" = ? where "id" = ?', 'paid',
						1) or { return web.fail(err) }
					db.exec(r, 'delete from "orders" where "id" = ?', 1) or { return web.fail(err) }
					return web.no_content()
				})
			}
		}
	}, mut exporter), Setup{})

	c.get('/orders').assert_no_content()

	spans := exporter.spans()
	for op in ['CREATE', 'INSERT', 'SELECT', 'UPDATE', 'DELETE'] {
		span := span_named(spans, '${op} orders')
		assert span.attr('db.operation.name').as_string() == op
		assert span.attr('db.collection.name').as_string() == 'orders'
	}
}

// Statements and transactions are spans inside a command's. The Go
// port's spans of rows last until the rows close; V reads a statement's
// rows before it returns, so its span ends then.
fn test_database_spans_cover_queries_and_transactions() {
	mut exporter := tracing.new_memory_exporter()
	mut read := &Noted{}
	c := new(traced_options(laravel.Options{
		...sqlite_traced_options('transactions')
		commands: [
			console.Command(ReportCommand{
				name: 'orders:scan'
				work: fn [mut read] (ctx context.Context) ! {
					for n in db.select[int](ctx, 'select 1 union all select 2')! {
						read.add(n.str())
					}
					if _ := db.select_one[int](ctx, 'select * from missing_table') {
						return error('a missing table was read')
					} else {
						read.add(if err is db.QueryError || err is db.DriverError {
							'database error'
						} else {
							err.msg()
						})
					}
					none_found := db.select[int](ctx, 'select 1 from sqlite_master where 1 = 0')!
					read.add('${none_found.len} rows')
					mut tx := db.begin(ctx)!
					tx.commit()!
					mut rolled := db.begin(ctx)!
					rolled.rollback()!
				}
			}),
		]
	}, mut exporter), Setup{})

	c.command('orders:scan').assert_successful()

	assert read.all() == ['1', '2', 'database error', '0 rows']
	spans := exporter.spans()
	command := span_named(spans, 'orders:scan')
	names := spans.filter(it.parent.span_id == command.context.span_id).map(it.name)
	assert names == ['SELECT', 'SELECT missing_table', 'SELECT sqlite_master', 'BEGIN', 'COMMIT',
		'BEGIN', 'ROLLBACK'], "the command's spans are ${names}"
	assert span_named(spans, 'SELECT missing_table').status == .error
}

fn test_scheduled_tasks_and_command_env_propagation() {
	mut exporter := tracing.new_memory_exporter()
	c := new(traced_options(laravel.Options{
		root:     '/nonexistent-laravel-root'
		commands: [console.Command(ReportCommand{
			name: 'reports:generate'
		})]
		schedule: fn (mut s schedule.Schedule) {
			s.command('reports:generate').every_minute()
			s.call('cleanup', fn (_ context.Context) ! {
				return error('cleanup failed')
			}).every_minute()
			s.call('skipped-task', fn (_ context.Context) ! {}).every_minute().when(fn (_ context.Context) !bool {
				return false
			})
		}
	}, mut exporter), Setup{})

	c.command('schedule:run').assert_failed()

	spans := exporter.spans()
	run := span_named(spans, 'schedule:run')
	tasks := spans.filter(it.name == 'reports:generate' && it.parent.span_id == run.context.span_id)
	assert tasks.len == 1, 'want the reports:generate task under schedule:run: ${spans.map(it.name)}'
	commands := spans.filter(it.name == 'reports:generate'
		&& it.parent.span_id == tasks[0].context.span_id)
	assert commands.len == 1, 'want the reports:generate command under its task'
	assert commands[0].context.trace_id == run.context.trace_id

	cleanup := span_named(spans, 'cleanup')
	assert_child(cleanup, run)
	assert cleanup.status == .error && cleanup.description == 'cleanup failed', cleanup.description
	assert !has_span(spans, 'skipped-task'), 'a skipped task has a span'

	// A command started at the top continues the process's TRACEPARENT.
	exporter.reset()
	os.setenv('TRACEPARENT', '00-${incoming_trace}-${incoming_parent}-01', true)
	defer {
		os.unsetenv('TRACEPARENT')
	}
	c.command('reports:generate').assert_successful()
	from_env := span_named(exporter.spans(), 'reports:generate')
	assert from_env.context.trace_id == incoming_trace && from_env.parent.span_id == incoming_parent
		&& from_env.parent.remote, "the command didn't continue TRACEPARENT"
}

// FailingCacheStore can't reach its backend.
struct FailingCacheStore {}

fn (mut s FailingCacheStore) get(_ context.Context, _ string) !([]u8, bool) {
	return error('cache backend unreachable')
}

fn (mut s FailingCacheStore) put(_ context.Context, _ string, _ []u8, _ time.Duration) ! {
	return error('cache backend unreachable')
}

fn (mut s FailingCacheStore) compare_and_swap(_ context.Context, _ string, _ ?[]u8, _ []u8, _ time.Duration) !bool {
	return error('cache backend unreachable')
}

fn (mut s FailingCacheStore) increment(_ context.Context, _ string, _ i64) !(i64, bool) {
	return error('cache backend unreachable')
}

fn (mut s FailingCacheStore) forget(_ context.Context, _ string) ! {
	return error('cache backend unreachable')
}

fn (mut s FailingCacheStore) flush(_ context.Context) ! {
	return error('cache backend unreachable')
}

fn (mut s FailingCacheStore) acquire_lock(_ context.Context, _ string, _ string, _ time.Duration) !bool {
	return error('cache backend unreachable')
}

fn (mut s FailingCacheStore) release_lock(_ context.Context, _ string, _ string) !bool {
	return error('cache backend unreachable')
}

fn (mut s FailingCacheStore) lock_owner(_ context.Context, _ string) !string {
	return error('cache backend unreachable')
}

fn test_the_cache_key_drops_its_prefix_and_an_error_has_no_hit() {
	mut exporter := tracing.new_memory_exporter()
	c := new(traced_options(laravel.Options{
		root:   '/nonexistent-laravel-root'
		env:    {
			'CACHE_PREFIX': 'app_prefix_'
		}
		routes: laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.get('/ok', fn (mut r web.Request) web.Response {
					cache.put(r, 'orders:1', 'paid', time.minute) or {}
					cache.get[string](r, 'orders:1') or {}
					return web.no_content()
				})
				route.get('/err', fn (mut r web.Request) web.Response {
					broken := cache.new(&FailingCacheStore{}, 'app_prefix_')
					broken.get[string](r, 'orders:2') or {}
					return web.no_content()
				})
			}
		}
	}, mut exporter), Setup{})

	c.get('/ok').assert_no_content()
	got := span_named(exporter.spans(), 'cache.get')
	assert got.attr('cache.key').as_string() == 'orders:1', 'the key keeps its prefix'
	assert got.attr('cache.hit').as_bool()

	exporter.reset()
	c.get('/err').assert_no_content()
	failed := span_named(exporter.spans(), 'cache.get')
	assert failed.status == .error
	assert !failed.has_attr('cache.hit'), 'a failed get records cache.hit'
}

fn test_http_client_retries_streaming_and_method_normalization() {
	mut exporter := tracing.new_memory_exporter()
	logger := log.new(web.log_handler(log.new_text_handler(Discard{}, log.HandlerOptions{})))
	c := new(traced_options(laravel.Options{
		root:   '/nonexistent-laravel-root'
		env:    {
			'APP_DEBUG': 'true'
		}
		logger: logger
		routes: laravel.Routes{
			web: fn [logger] (mut route routing.Router, _ &config.Config) {
				route.get('/retry', fn (mut r web.Request) web.Response {
					httpclient.retry(3, time.millisecond).get(r, 'https://api.example.com/flaky') or {
						return web.fail(err)
					}
					return web.no_content()
				})
				route.get('/stream', fn (mut r web.Request) web.Response {
					mut s := httpclient.stream(r, 'GET', 'https://api.example.com/events') or {
						return web.fail(err)
					}
					mut body := []u8{}
					mut buf := []u8{len: 64}
					for {
						n := s.body.read(mut buf) or { break }
						if n <= 0 {
							break
						}
						body << buf[..n]
					}
					s.body.close()
					return web.text(body.bytestr())
				})
				route.get('/bg', fn [logger] (mut r web.Request) web.Response {
					laravel.background(r, fn [logger] (ctx context.Context) ! {
						logger.info(ctx, 'background finished')
					})
					return web.no_content()
				})
			}
		}
	}, mut exporter), Setup{})
	mut attempts := &Noted{}
	mut fake := httpclienttest.new(c.context())
	fake.respond('api.example.com/flaky', httpclienttest.answer_func(fn [mut attempts] (_ &httpclienttest.Request) httpclienttest.Answer {
		attempts.add('try')
		if attempts.all().len < 3 {
			return httpclienttest.status(502)
		}
		return httpclienttest.text('ok')
	}))
	fake.respond('api.example.com/events', httpclienttest.text('chunk1\nchunk2'))

	c.get('/retry').assert_no_content()
	resends := exporter.spans().filter(it.name == 'GET').map(it.attr('http.request.resend_count').as_int())
	assert resends == [i64(0), 1, 2], "the attempts' resend counts are ${resends}, want a span for each of the three attempts"

	exporter.reset()
	c.get('/stream').assert_ok().assert_see('chunk1')
	assert span_named(exporter.spans(), 'GET').attr('http.response.status_code').as_int() == 200

	// A method that isn't standard is _OTHER, with the one sent beside it.
	exporter.reset()
	c.request('PURGE', '/missing', RequestOptions{})
	purge := span_named(exporter.spans(), 'HTTP')
	assert purge.attr('http.request.method').as_string() == '_OTHER'
		&& purge.attr('http.request.method_original').as_string() == 'PURGE', '${purge.attrs}'

	// Background work has a span, so what it logs after the response is
	// one of its events.
	exporter.reset()
	c.get('/bg').assert_no_content()
	deadline := time.now().add(time.second)
	for time.now() < deadline && !has_span(exporter.spans(), 'background') {
		time.sleep(5 * time.millisecond)
	}
	spans := exporter.spans()
	bg := span_named(spans, 'background')
	assert_child(bg, span_named(spans, 'GET /bg'))
	assert bg.has_event('background finished'), '${bg.events.map(it.name)}'
}

fn provider_options(mut exporter tracing.MemoryExporter, commands []console.Command) laravel.Options {
	return traced_options(laravel.Options{
		root:      '/nonexistent-laravel-root'
		configure: fn (mut cfg config.Config, mut _ config.Env) {
			cfg.sms.sender = 'telnyx'
			cfg.sms.from = '+15555550100'
			cfg.sms.telnyx.key = 'telnyx-key'
			cfg.mail.from_address = 'noreply@example.com'
		}
		mailers:   {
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
		commands:  commands
		routes:    laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.post('/notify', fn (mut r web.Request) web.Response {
					mail.use('resend').to(mail.addr('a@example.com')).send(r, TracedMail{}) or {
						return web.fail(err)
					}
					mail.use('ses').to(mail.addr('a@example.com')).send(r, TracedMail{}) or {
						return web.fail(err)
					}
					sms.to('+15555550199').send(r, 'hi') or { return web.fail(err) }
					return web.no_content()
				})
			}
		}
	}, mut exporter)
}

fn test_provider_message_ids_are_recorded_on_mail_and_sms_spans() {
	mut exporter := tracing.new_memory_exporter()
	c := new(provider_options(mut exporter, []), Setup{})
	mut fake := httpclienttest.new(c.context())
	fake.respond('api.resend.com/emails', httpclienttest.json({
		'id': 're_msg_123'
	}))
	fake.respond('email.us-east-1.amazonaws.com/*', httpclienttest.json({
		'MessageId': 'ses_msg_456'
	}))
	fake.respond('api.telnyx.com/*', httpclienttest.json({
		'data': {
			'id': 'telnyx_msg_789'
		}
	}))

	c.post('/notify', {}).assert_no_content()

	spans := exporter.spans()
	ids := spans.filter(it.name == 'mail.send').map(it.attr('mail.provider.message_id').as_string())
	assert ids == ['re_msg_123', 'ses_msg_456'], 'the mail.provider.message_id values are ${ids}'
	assert span_named(spans, 'sms.send').attr('sms.provider.message_id').as_string() == 'telnyx_msg_789'
}

fn test_mail_sends_are_spans_with_their_http_request_inside() {
	mut exporter := tracing.new_memory_exporter()
	c := new(provider_options(mut exporter, [
		console.Command(ReportCommand{
			name: 'mail:send'
			work: fn (ctx context.Context) ! {
				mail.use('resend').to(mail.addr('a@example.com')).send(ctx, TracedMail{})!
				if _ := mail.use('ses').to(mail.addr('a@example.com')).send(ctx, TracedMail{}) {
					return error('SES accepted an email it rejected')
				}
			}
		}),
	]), Setup{})
	mut fake := httpclienttest.new(c.context())
	fake.respond('api.resend.com/emails', httpclienttest.json({
		'id': 're_msg_123'
	}))
	fake.respond('email.us-east-1.amazonaws.com/*', httpclienttest.json({
		'message': 'Email address is not verified.'
	}).with_status(400))

	c.command('mail:send').assert_successful()

	spans := exporter.spans()
	sends := spans.filter(it.name == 'mail.send')
	assert sends.len == 2, 'got ${sends.len} mail.send spans, want 2'
	for i, want in [
		['https://api.resend.com/emails', '200'],
		['https://email.us-east-1.amazonaws.com/v2/email/outbound-emails', '400'],
	] {
		posts := spans.filter(it.parent.span_id == sends[i].context.span_id)
		assert posts.len == 1, "${want[0]}'s mail.send span has no child, want its POST request"
		post := posts[0]
		assert post.name == 'POST' && post.kind == .client
			&& post.attr('url.full').as_string() == want[0]
			&& post.attr('http.response.status_code').as_int().str() == want[1], '${post.name} ${post.attrs}'
	}
	assert sends[1].status == .error, "the rejected SES send's span isn't failed"
}

fn test_a_query_and_its_debug_line_attach_to_its_span() {
	mut exporter := tracing.new_memory_exporter()
	c := new(traced_options(laravel.Options{
		...sqlite_traced_options('query_debug')
		root:   log_base('query_debug')
		env:    {
			'DATABASE_URL':     'sqlite:${log_base('query_debug_db')}/database.sqlite'
			'LOG_LEVEL':        'debug'
			'LOG_CHANNEL':      'daily'
			'LOG_DAILY_FORMAT': 'json'
		}
		routes: laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.get('/check', fn (mut r web.Request) web.Response {
					db.select_one[int](r, 'select 1') or {}
					db.select_one[int](r, 'select * from missing_table') or {}
					return web.no_content()
				})
			}
		}
	}, mut exporter), Setup{})

	c.get('/check').assert_no_content()

	spans := exporter.spans()
	assert span_named(spans, 'SELECT').has_event('query'), 'the query line is not an event of its span'
	assert span_named(spans, 'SELECT missing_table').status == .error
}

fn test_a_redis_job_names_redis_as_its_messaging_system() {
	url := os.getenv('LARAVEL_TEST_REDIS_URL')
	if url == '' {
		eprintln('skipped: LARAVEL_TEST_REDIS_URL is not set')
		return
	}
	queue_name := 'tracing-${time.now().unix_nano()}'
	mut exporter := tracing.new_memory_exporter()
	c := new(traced_options(laravel.Options{
		root:      '/nonexistent-laravel-root'
		configure: fn [url, queue_name] (mut cfg config.Config, mut _ config.Env) {
			cfg.redis.connections['default'] = config.RedisConnection{
				url: url
				db:  9
			}
			cfg.queue.default = 'redis'
			mut conn := cfg.queue.connections['redis'] or { config.QueueConnection{} }
			conn.queue = queue_name
			cfg.queue.connections['redis'] = conn
		}
		jobs:      [queue.job[TracedJob]()]
		routes:    laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.post('/reports', fn (mut r web.Request) web.Response {
					queue.dispatch(r, TracedJob{}) or { return web.fail(err) }
					return web.no_content()
				})
			}
		}
	}, mut exporter), Setup{})

	c.post('/reports', {}).assert_no_content()
	c.command('queue:work redis --stop-when-empty').assert_successful()

	job := span_named(exporter.spans(), 'reports.build')
	assert job.attr('messaging.system').as_string() == 'redis'
}

fn test_tracing_start_takes_typed_attributes() {
	mut exporter := tracing.new_memory_exporter()
	c := new(traced_options(laravel.Options{
		root:   '/nonexistent-laravel-root'
		routes: laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.get('/work', fn (mut r web.Request) web.Response {
					_, mut span := tracing.start(r, 'CustomWork', tracing.int_attr('post.id',
						42), tracing.bool_attr('cached', true), tracing.strings_attr('tags',
						['v', 'laravel']), tracing.str_attr('env', 'test'))
					span.end(none)
					return web.text('ok')
				})
			}
		}
	}, mut exporter), Setup{})

	c.get('/work').assert_ok()

	span := span_named(exporter.spans(), 'CustomWork')
	assert span.attr('post.id').as_int() == 42 && span.attr('cached').as_bool()
		&& span.attr('env').as_string() == 'test'
	tags := span.attr('tags')
	assert tags is []string && tags == ['v', 'laravel'], '${tags}'
}
