// Amazon SQS and Laravel Cloud's managed queues in an application, as the
// Go port's sqsqueue contract tests check them: against the SQS emulator in
// LARAVEL_TEST_SQS_URL, such as ElasticMQ, or a fake of laravel.sqstest.
module laraveltest

import context
import io
import os
import sync
import time
import net.unix
import x.json2
import laravel
import laravel.config
import laravel.crypt
import laravel.db
import laravel.db.sqlite
import laravel.httpclienttest
import laravel.log
import laravel.queue
import laravel.queue.sqsqueue
import laravel.sqstest

// SqsEmulator is the SQS the tests use.
struct SqsEmulator {
	endpoint string
mut:
	fake ?&sqstest.Server
}

fn sqs_emulator() &SqsEmulator {
	endpoint := os.getenv('LARAVEL_TEST_SQS_URL')
	if endpoint != '' {
		return &SqsEmulator{
			endpoint: endpoint.trim_right('/')
		}
	}
	server := sqstest.new_server() or { panic(err) }
	return &SqsEmulator{
		endpoint: server.url
		fake:     server
	}
}

fn (mut e SqsEmulator) close() {
	if mut f := e.fake {
		f.close()
	}
}

fn (e &SqsEmulator) settings() config.SQS {
	return config.SQS{
		endpoint:    e.endpoint
		prefix:      e.endpoint + '/000000000000'
		credentials: config.AWSCredentials{
			access_key_id:     'key'
			secret_access_key: 'secret'
		}
	}
}

// sqs_queue_options are an application whose connection keeps its jobs on
// the emulator, in a queue of its own that exists.
fn sqs_queue_options(e &SqsEmulator, connection string, events string) laravel.Options {
	sqs := e.settings()
	name := 'app-${time.now().unix_nano()}'
	mut d := sqsqueue.new(sqs, sqsqueue.Options{})
	d.create_queue(context.background(), name) or { panic(err) }
	return laravel.Options{
		root:       '/nonexistent-laravel-root'
		drivers:    [sqlite.driver]
		migrations: [
			db.Migration{
				name: '0001_01_01_000002_create_jobs_table'
				run:  queue.create_tables
			},
		]
		env:        {
			'APP_ENV':          'testing'
			'QUEUE_CONNECTION': 'database'
		}
		configure: fn [connection, name, sqs, events] (mut cfg config.Config, mut _ config.Env) {
			mut c := cfg.queue.connections[connection] or { config.QueueConnection{} }
			c.driver = connection
			c.queue = name
			c.sqs = sqs
			if events != '' {
				c.cloud = config.Cloud{
					events: events
				}
			}
			cfg.queue.connections[connection] = c
			cfg.queue.default = connection
		}
		jobs:      [queue.job[SqsNoteJob](), queue.job[CloudFailingJob]()]
	}
}

// SqsNoteJob notes that it ran.
struct SqsNoteJob {
	key  string
	note string
}

struct SqsNotes {
mut:
	mu    sync.Mutex
	notes map[string][]string
}

const sqs_notes = &SqsNotes{}

fn sqs_note(key string, note string) {
	mut n := sqs_notes
	n.mu.lock()
	n.notes[key] << note
	n.mu.unlock()
}

fn sqs_noted(key string) []string {
	mut n := sqs_notes
	n.mu.lock()
	defer {
		n.mu.unlock()
	}
	return (n.notes[key] or { []string{} }).clone()
}

fn (j SqsNoteJob) handle(_ context.Context) ! {
	sqs_note(j.key, j.note)
}

// InvoiceServiceDown is an error with a cause.
struct InvoiceServiceDown {
	Error
	cause IError
}

fn (e InvoiceServiceDown) msg() string {
	return 'the invoice service is down: ' + e.cause.msg()
}

fn (e InvoiceServiceDown) unwrap() IError {
	return e.cause
}

// CloudFailingJob fails on its one try.
struct CloudFailingJob {
	key string
}

fn (j CloudFailingJob) job_options() queue.Options {
	return queue.Options{
		tries: 1
	}
}

fn (j CloudFailingJob) handle(_ context.Context) ! {
	sqs_note(j.key, 'ran')
	return InvoiceServiceDown{
		cause: error('i/o timeout')
	}
}

fn (j CloudFailingJob) failed(_ context.Context, _ IError) ! {
	sqs_note(j.key, 'failed')
}

fn test_the_worker_runs_the_jobs_on_an_sqs_queue() {
	mut e := sqs_emulator()
	defer {
		e.close()
	}
	client := new(sqs_queue_options(e, 'sqs', ''), refresh_database: true)
	q := queue.from(client.context())
	name := (client.app.app.config.queue.connections['sqs'] or { config.QueueConnection{} }).queue

	key := 'sqs-worker-${time.now().unix_nano()}'
	q.bulk(client.context(), [SqsNoteJob{key, 'a'}, SqsNoteJob{key, 'b'}])!
	q.delay(time.hour).dispatch(client.context(), SqsNoteJob{key, 'later'})!

	client.command('queue:work --stop-when-empty').assert_successful().assert_error_output_contains('Processing jobs from `sqs:${name}`.')
	mut got := sqs_noted(key)
	got.sort()
	assert got == ['a', 'b'], 'the worker ran ${got}, want a and b, and not the delayed job'
}

// SqsEvents collects the lines a Unix socket receives.
@[heap]
struct SqsEvents {
mut:
	mu       sync.Mutex
	lines    []string
	listener &unix.StreamListener = unsafe { nil }
}

fn (mut s SqsEvents) accept() {
	for {
		mut conn := s.listener.accept() or { return }
		spawn s.read(mut conn)
	}
}

fn (mut s SqsEvents) read(mut conn unix.StreamConn) {
	mut r := io.new_buffered_reader(reader: conn)
	for {
		line := r.read_line() or { return }
		s.mu.lock()
		s.lines << line
		s.mu.unlock()
	}
}

fn (mut s SqsEvents) received(count int) []map[string]json2.Any {
	deadline := time.now().add(2 * time.second)
	for {
		s.mu.lock()
		lines := s.lines.clone()
		s.mu.unlock()
		if lines.len >= count || time.now() >= deadline {
			return lines.map(json2.decode[json2.Any](it) or { json2.Any('') }.as_map())
		}
		time.sleep(20 * time.millisecond)
	}
	return []
}

fn test_laravel_cloud_keeps_the_jobs_that_fail_for_good() {
	mut e := sqs_emulator()
	defer {
		e.close()
	}
	dir := os.join_path(os.temp_dir(), 'sqs-${time.now().unix_nano()}')
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	socket := os.join_path(dir, 'events.sock')
	mut events := &SqsEvents{
		listener: unix.listen_stream(socket)!
	}
	defer {
		events.listener.close() or {}
	}
	spawn events.accept()
	// The application keeps failed jobs, so the test sees that a job
	// Laravel Cloud kept doesn't go to its table too.
	client := new(laravel.Options{
		...sqs_queue_options(e, 'cloud', 'unix://' + socket)
		logger: log.discard()
	}, refresh_database: true)

	key := 'cloud-failing-${time.now().unix_nano()}'
	queue.dispatch(client.context(), CloudFailingJob{key})!
	client.command('queue:work --stop-when-empty').assert_successful()

	assert sqs_noted(key) == ['ran', 'failed'], 'noted ${sqs_noted(key)}, want one run and the failed method'
	client.assert_database_count('failed_jobs', 0)
	received := events.received(4)
	mut kinds := []string{}
	mut failed := map[string]json2.Any{}
	for event in received {
		kind := (event['_cloud_event'] or { json2.Any('') }).str()
		kinds << '${kind}:${(event['type'] or { json2.Any('') }).str()}'
		if kind == 'failed_job' {
			failed = event.clone()
		}
	}
	assert kinds == ['queue:queued', 'queue:started', 'failed_job:', 'queue:failed'], 'Laravel Cloud received ${kinds}'
	preview := 'InvoiceServiceDown: the invoice service is down: i/o timeout'
	assert (failed['exception_preview'] or { json2.Any('') }).str() == preview
	assert (failed['exception'] or { json2.Any('') }).str() == preview + '\nCaused by: i/o timeout'
	assert (failed['job_name'] or { json2.Any('') }).str().ends_with('CloudFailingJob')
	assert 'exception_id' !in failed
}

fn test_queue_retry_puts_back_the_failed_jobs_laravel_cloud_kept() {
	mut e := sqs_emulator()
	defer {
		e.close()
	}
	dir := os.join_path(os.temp_dir(), 'sqs-${time.now().unix_nano()}')
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	socket := os.join_path(dir, 'events.sock')
	mut events := &SqsEvents{
		listener: unix.listen_stream(socket)!
	}
	defer {
		events.listener.close() or {}
	}
	spawn events.accept()
	mut options := sqs_queue_options(e, 'cloud', 'unix://' + socket)
	options = laravel.Options{
		...options
		env:    {
			'APP_ENV':          'testing'
			'QUEUE_CONNECTION': 'database'
			'APP_KEY':          'base64:AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE='
		}
		logger: log.discard()
	}
	client := new(options, refresh_database: true)
	ctx := client.context()
	name := (client.app.app.config.queue.connections['cloud'] or { config.QueueConnection{} }).queue
	encrypter := crypt.from(ctx)!
	key := 'cloud-retry-${time.now().unix_nano()}'
	// The payload is one the application wrote, taken off its queue.
	queue.dispatch(ctx, SqsNoteJob{key, 'again'})!
	mut d := sqsqueue.new(e.settings(), sqsqueue.Options{})
	mut taken, found := d.reserve(ctx, [name])!
	assert found
	payload := taken.payload()
	assert taken.delete(ctx)!
	first := json2.encode(json2.Any({
		'data':  json2.Any([
			json2.Any({
				'id':         json2.Any(7)
				'connection': json2.Any('cloud')
				'queue':      json2.Any(name)
				'payload':    json2.Any(payload)
			}),
		])
		'links': json2.Any({
			'next': json2.Any('https://cloud.test/failed?page=2')
		})
	}))
	mut fake := httpclienttest.new(ctx)
	fake.respond('cloud.test/none', httpclienttest.status(403)).respond('cloud.test/failed?page=2', httpclienttest.text(encrypter.encrypt_string('{"data":[],"links":{"next":null}}')).with_header('Cloud-Payload-Version',
		'1')).respond('cloud.test/failed', httpclienttest.text(encrypter.encrypt_string(first)).with_header('Cloud-Payload-Version',
		'1'))

	client.command('queue:retry https://cloud.test/failed').assert_successful().assert_error_output_contains('Failed job `7` retried.')
	sent := fake.sent()
	assert sent.len == 2
	assert sent[0].has_header('Cloud-Encryption-Cipher', 'AES-256-CBC')
	assert sent[0].has_header('Cloud-Payload-Version', '1')

	client.command('queue:work --stop-when-empty').assert_successful()
	assert sqs_noted(key) == ['again']
	// Cloud hears of the job queued, of its retry, and of the worker's run.
	received := events.received(5)
	// The retry's event comes on a connection of its own, so the order
	// between connections isn't kept.
	mut kinds := received.map('${(it['_cloud_event'] or { json2.Any('') }).str()}:${(it['id'] or { json2.Any('') }).str()}${(it['type'] or { json2.Any('') }).str()}')
	kinds.sort()
	assert kinds == ['failed_job:7', 'queue:processed', 'queue:queued', 'queue:queued',
		'queue:started'], 'Laravel Cloud received ${kinds}'
	retried := received.filter((it['_cloud_event'] or { json2.Any('') }).str() == 'failed_job')[0]
	assert (retried['queue'] or { json2.Any('') }).str() == name
	assert (retried['retried_at'] or { json2.Any('') }).str().len == 26

	client.command('queue:retry https://cloud.test/none').assert_failed().assert_error_output_contains("sqsqueue: Laravel Cloud's failed jobs couldn't be fetched from https://cloud.test/none: HTTP 403")
}

fn test_queue_retry_of_a_cloud_url_needs_the_cloud_connection() {
	client := new(laravel.Options{
		root: '/nonexistent-laravel-root'
		env:  {
			'APP_ENV': 'testing'
		}
	})
	client.command('queue:retry https://cloud.test/failed').assert_failed().assert_error_output_contains('no failed job has the ID `https://cloud.test/failed`')
}

fn test_an_overflow_store_that_isnt_a_cache_store_is_a_problem() {
	try_new(laravel.Options{
		root: '/nonexistent-laravel-root'
		env:  {
			'APP_ENV':            'testing'
			'SQS_OVERFLOW_STORE': 'nowhere'
		}
	}, Setup{}) or {
		assert err.msg().contains("laravel: the sqs queue connection's overflow_store can't be used: "), err.msg()
		return
	}
	assert false, 'the application started with an overflow store that is no cache store'
}
