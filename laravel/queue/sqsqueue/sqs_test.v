module sqsqueue

import context
import io
import os
import sync
import time
import net.unix
import laravel.cache
import laravel.config
import laravel.jinja
import laravel.log
import laravel.queue
import laravel.queuetest
import laravel.sqstest

// Emulator is the SQS the tests use: the emulator in LARAVEL_TEST_SQS_URL,
// such as ElasticMQ, or a fake of the tests' own.
struct Emulator {
	endpoint string
mut:
	fake ?&sqstest.Server
}

fn emulator() &Emulator {
	endpoint := os.getenv('LARAVEL_TEST_SQS_URL')
	if endpoint != '' {
		return &Emulator{
			endpoint: endpoint.trim_right('/')
		}
	}
	server := sqstest.new_server() or { panic(err) }
	return &Emulator{
		endpoint: server.url
		fake:     server
	}
}

fn (mut e Emulator) close() {
	if mut f := e.fake {
		f.close()
	}
}

fn (e &Emulator) driver(cfg config.SQS, options Options) &Driver {
	return new(config.SQS{
		...cfg
		endpoint:    e.endpoint
		prefix:      e.endpoint + '/000000000000'
		credentials: config.AWSCredentials{
			access_key_id:     'key'
			secret_access_key: 'secret'
		}
	}, options)
}

fn create(mut d Driver, name string) {
	d.create_queue(context.background(), name) or { panic(err) }
}

fn unique_name(prefix string) string {
	return '${prefix}-${time.now().unix_nano()}'
}

fn test_the_driver_keeps_the_driver_contract() {
	mut e := emulator()
	defer {
		e.close()
	}
	d := e.driver(config.SQS{}, Options{})
	// A standard queue keeps order only as best it can.
	queuetest.test_driver(context.background(), queue.Driver(&Creating{
		driver: d
	}), true) or { assert false, err.msg() }
}

// Creating is a driver that creates each queue before its first use,
// since the driver, like Laravel, expects the queues to exist.
@[heap]
struct Creating {
mut:
	driver  &Driver
	mu      &sync.Mutex = sync.new_mutex()
	created map[string]bool
}

fn (mut c Creating) ensure(name string) {
	c.mu.lock()
	defer {
		c.mu.unlock()
	}
	if !c.created[name] {
		create(mut c.driver, name)
		c.created[name] = true
	}
}

fn (mut c Creating) push(ctx context.Context, name string, payload string, after time.Duration) ! {
	c.ensure(name)
	c.driver.push(ctx, name, payload, after)!
}

fn (mut c Creating) push_bulk(ctx context.Context, name string, payloads []string) ! {
	c.ensure(name)
	c.driver.push_bulk(ctx, name, payloads)!
}

fn (mut c Creating) reserve(ctx context.Context, queues []string) !(queue.Reserved, bool) {
	for name in queues {
		c.ensure(name)
	}
	return c.driver.reserve(ctx, queues)
}

fn (mut c Creating) clear(ctx context.Context, name string) !i64 {
	c.ensure(name)
	return c.driver.clear(ctx, name)
}

fn (mut c Creating) sizes(ctx context.Context, name string) !queue.Sizes {
	c.ensure(name)
	return c.driver.sizes(ctx, name)
}

fn test_a_fifo_queue_keeps_groups_in_order_and_refuses_delays() {
	mut e := emulator()
	defer {
		e.close()
	}
	ctx := context.background()
	mut d := e.driver(config.SQS{ suffix: '-testing' }, Options{})
	name := unique_name('orders') + '.fifo'
	create(mut d, name.trim_string_right('.fifo') + '-testing.fifo')

	if _ := d.push(ctx, name, '{}', time.minute) {
		assert false, 'a delayed push succeeded, want an error saying FIFO queues can\'t delay'
	} else {
		assert err.msg().contains("can't delay jobs"), err.msg()
	}
	pushed := ['{"n":1,"group":"customer-7"}', '{"n":2,"group":"customer-7"}',
		'{"n":3,"group":"customer-7","deduplication_id":"same"}',
		'{"n":4,"group":"customer-7","deduplication_id":"same"}']
	for payload in pushed {
		d.push(ctx, name, payload, 0)!
	}
	mut got := []string{}
	for _ in 0 .. 4 {
		mut job, found := d.reserve(ctx, [name])!
		if !found {
			break
		}
		got << job.payload()
		assert job.delete(ctx)!
	}
	assert got == pushed[..3], 'the queue gave ${got}, want the group\'s jobs in order, with the repeated deduplication ID dropped'
}

fn test_a_large_payload_overflows_into_the_cache() {
	mut e := emulator()
	defer {
		e.close()
	}
	ctx := context.background()
	store := cache.new(cache.new_memory_store(), '')
	name := unique_name('exports')
	large := '{"data":"' + 'x'.repeat(max_message) + '"}'

	mut without := e.driver(config.SQS{}, Options{
		cache: store
	})
	create(mut without, name)
	if _ := without.push(ctx, name, large, 0) {
		assert false, 'a push without overflow succeeded'
	} else {
		assert err.msg().contains('SQS_OVERFLOW_ENABLED'), err.msg()
	}

	mut d := e.driver(config.SQS{ overflow: true }, Options{
		cache: store
	})
	d.push(ctx, name, large, 0)!
	job, found := d.reserve(ctx, [name])!
	assert found
	assert job.payload() == large, 'reserve returned a payload of ${job.payload().len} bytes, want the ${large.len} pushed'
}

fn test_a_delay_longer_than_sqs_allows_is_sent_in_hops() {
	mut e := emulator()
	defer {
		e.close()
	}
	ctx := context.background()
	mut d := e.driver(config.SQS{}, Options{})

	m := d.message(ctx, 'https://sqs.test/1/emails', Envelope{ payload: '{}' }, 40 * time.minute,
		'')!
	sent := read(m.body)
	want := time.now().add(40 * time.minute).unix()
	assert m.delay_seconds == 900 && sent.available_at >= want - 2 && sent.available_at <= want + 2, 'the message waits ${m.delay_seconds}s and is available at ${sent.available_at}, want 900s and about ${want}'

	// A message whose hop ends before its delay goes back for the rest.
	name := unique_name('hops')
	create(mut d, name)
	early := Envelope{
		payload:      '{"job":"later"}'
		available_at: time.now().add(2 * time.second).unix()
	}.json()
	url := d.url(ctx, name)!
	d.call(ctx, 'SendMessage', obj({
		'QueueUrl':    s(url)
		'MessageBody': s(early)
	}))!
	_, before := d.reserve(ctx, [name])!
	assert !before, 'reserve returned a job before the delay ended'
	deadline := time.now().add(5 * time.second)
	for time.now() < deadline {
		job, found := d.reserve(ctx, [name])!
		if found {
			assert job.payload() == '{"job":"later"}'
			return
		}
		time.sleep(100 * time.millisecond)
	}
	assert false, "the job didn't come back once its delay ended"
}

fn test_a_release_hides_a_message_at_most_twelve_hours_after_it_was_received() {
	mut d := new(config.SQS{}, Options{
		logger: log.discard()
	})
	held := 9500 * time.millisecond
	for c in [[time.Duration(0), held, 0], [1500 * time.millisecond, held, 2],
		[13 * time.hour, held, 12 * 60 * 60 - 11], [time.minute, 13 * time.hour, 0]] {
		got := d.released_for(context.background(), c[0], c[1])
		assert got == i64(c[2]), 'released_for(${c[0]}, ${c[1]}) = ${got}, want ${i64(c[2])}'
	}
}

fn test_a_body_that_isnt_an_envelope_is_a_payload() {
	for body, want in {
		'{"payload":"{\\"job\\":\\"a\\"}","group":"g"}': Envelope{
			payload: '{"job":"a"}'
			group:   'g'
		}
		'{"job":"a"}':                                   Envelope{
			payload: '{"job":"a"}'
		}
		'not json':                                      Envelope{
			payload: 'not json'
		}
	} {
		got := read(body)
		assert got.payload == want.payload && got.group == want.group, 'read(${body}) = ${got.payload} in group ${got.group}, want ${want.payload} in group ${want.group}'
	}
}

fn test_an_envelope_is_written_in_the_go_ports_field_order() {
	assert Envelope{
		payload:      '{}'
		cached:       true
		group:        'g'
		available_at: 7
	}.json() == '{"payload":"{}","cached":true,"group":"g","available_at":7}'
	assert Envelope{
		payload: 'x'
	}.json() == '{"payload":"x"}'
}

fn test_the_driver_signs_its_requests_for_sqs() {
	mut server := sqstest.new_server()!
	defer {
		server.close()
	}
	mut d := new(config.SQS{
		endpoint:    server.url
		region:      'eu-west-1'
		credentials: config.AWSCredentials{
			access_key_id:     'AKIDEXAMPLE'
			secret_access_key: 'secret'
		}
	}, Options{})
	if _ := d.url(context.background(), 'missing') {
		assert false, 'url found a queue that was never created'
	} else {
		assert err.msg() == "sqsqueue: the SQS queue missing doesn't exist", err.msg()
	}
	requests := server.requests()
	assert requests.len == 1 && requests[0].action == 'GetQueueUrl'
	assert requests[0].credential.starts_with('AKIDEXAMPLE/') && requests[0].credential.ends_with('/eu-west-1/sqs/aws4_request'), requests[0].credential
}

fn test_a_url_is_the_prefix_and_the_name_with_its_suffix() {
	mut d := new(config.SQS{
		prefix: 'https://sqs.us-east-1.amazonaws.com/123456789012/'
		suffix: '-production'
	}, Options{})
	ctx := context.background()
	assert d.url(ctx, 'emails')! == 'https://sqs.us-east-1.amazonaws.com/123456789012/emails-production'
	assert d.url(ctx, 'orders.fifo')! == 'https://sqs.us-east-1.amazonaws.com/123456789012/orders-production.fifo'
	assert d.url(ctx, 'https://sqs.test/1/other')! == 'https://sqs.test/1/other'
}

// Agent serves Laravel Cloud's agent on a Unix socket, handing out the
// messages in next and recording each result.
@[heap]
struct FakeAgent {
mut:
	mu       &sync.Mutex = sync.new_mutex()
	next     []string
	results  []string
	listener &unix.StreamListener = unsafe { nil }
	dir      string
}

fn temp_socket_path(name string) string {
	dir := os.join_path(os.temp_dir(), 'sqs-${time.now().unix_nano()}')
	os.mkdir_all(dir) or { panic(err) }
	return os.join_path(dir, name)
}

fn (mut a FakeAgent) serve() string {
	socket := temp_socket_path('agent.sock')
	a.dir = os.dir(socket)
	a.listener = unix.listen_stream(socket) or { panic(err) }
	spawn a.accept()
	return socket
}

fn (mut a FakeAgent) close() {
	a.listener.close() or {}
	os.rmdir_all(a.dir) or {}
}

fn (mut a FakeAgent) accept() {
	for {
		mut conn := a.listener.accept() or { return }
		request := read_request(mut conn)
		a.mu.lock()
		mut status, mut body := '200 OK', ''
		if request.starts_with('GET /next') {
			if a.next.len == 0 {
				status = '204 No Content'
			} else {
				body = a.next[0]
				a.next.delete(0)
			}
		} else if request.starts_with('POST /result') {
			a.results << request.all_after('\r\n\r\n')
		}
		a.mu.unlock()
		conn.write_string('HTTP/1.1 ${status}\r\nContent-Length: ${body.len}\r\nConnection: close\r\n\r\n${body}') or {}
		conn.close() or {}
	}
}

fn read_request(mut conn unix.StreamConn) string {
	mut got := []u8{}
	mut buf := []u8{len: 4096}
	for {
		n := conn.read(mut buf) or { break }
		if n <= 0 {
			break
		}
		got << buf[..n]
		sofar := got.bytestr()
		end := sofar.index('\r\n\r\n') or { continue }
		length := sofar[..end].to_lower().all_after('content-length:').all_before('\r\n').trim_space().int()
		if sofar.len - end - 4 >= length {
			break
		}
	}
	return got.bytestr()
}

// Lines listens on a Unix socket for Laravel Cloud's events.
@[heap]
struct Lines {
mut:
	mu       &sync.Mutex = sync.new_mutex()
	got      []jinja.Value
	listener &unix.StreamListener = unsafe { nil }
	dir      string
}

fn cloud_events() (string, &Lines) {
	socket := temp_socket_path('events.sock')
	mut l := &Lines{
		dir:      os.dir(socket)
		listener: unix.listen_stream(socket) or { panic(err) }
	}
	spawn l.accept()
	return 'unix://' + socket, l
}

fn (mut l Lines) accept() {
	for {
		mut conn := l.listener.accept() or { return }
		spawn l.read(mut conn)
	}
}

fn (mut l Lines) read(mut conn unix.StreamConn) {
	mut r := io.new_buffered_reader(reader: conn)
	for {
		line := r.read_line() or { return }
		event := jinja.from_json(line) or { return }
		l.mu.lock()
		l.got << event
		l.mu.unlock()
	}
}

fn (mut l Lines) received() []jinja.Value {
	time.sleep(100 * time.millisecond)
	l.mu.lock()
	defer {
		l.mu.unlock()
	}
	return l.got.clone()
}

fn (mut l Lines) close() {
	l.listener.close() or {}
	os.rmdir_all(l.dir) or {}
}

struct Wrapped {
	Error
	context string
	cause   IError
}

fn (w Wrapped) msg() string {
	return w.context + ': ' + w.cause.msg()
}

fn (w Wrapped) unwrap() IError {
	return w.cause
}

fn test_the_cloud_agent_hands_out_jobs_and_takes_their_results() {
	mut agent := &FakeAgent{
		next: [
			'{"messageId":"m-1","receiptHandle":"r-1","body":"{\\"job\\":\\"app.SendInvoice\\"}","attributes":{"ApproximateReceiveCount":"2"}}',
			'{"messageId":"m-2","receiptHandle":"r-2","body":"{\\"job\\":\\"app.SendInvoice\\"}","attributes":{"ApproximateReceiveCount":1}}',
		]
	}
	socket := agent.serve()
	defer {
		agent.close()
	}
	address, mut events := cloud_events()
	defer {
		events.close()
	}
	ctx := context.background()
	mut d := new_cloud(config.SQS{}, config.Cloud{
		agent:  socket
		events: address
	}, Options{
		logger: log.discard()
	})

	mut first, found := d.reserve(ctx, ['emails'])!
	assert found && first.attempts() == 2 && first.queue() == 'emails', "reserve returned ${found}, want the agent's first job on its second attempt"
	assert first.release(ctx, 1500 * time.millisecond)!
	mut second, _ := d.reserve(ctx, ['emails'])!
	if mut second is queue.Failer {
		assert second.fail(ctx, Wrapped{
			context: 'sending the invoice'
			cause:   error('the mail server refused')
		})!
	} else {
		assert false, 'a Cloud job is not a Failer'
	}
	_, more := d.reserve(ctx, ['emails'])!
	assert !more, 'reserve found a job on an agent with no jobs'

	agent.mu.lock()
	results := agent.results.clone()
	agent.mu.unlock()
	assert results == ['{"delay":2,"messageId":"m-1","receiptHandle":"r-1","status":"released"}',
		'{"messageId":"m-2","receiptHandle":"r-2","status":"processed"}'], 'the agent received ${results}'

	mut kinds := []string{}
	mut failed := jinja.none_value
	for event in events.received() {
		kinds << '${text(item(event, '_cloud_event'))}:${text(item(event, 'type'))}'
		if text(item(event, '_cloud_event')) == 'failed_job' {
			failed = event
		}
	}
	assert kinds == ['queue:started', 'queue:released', 'queue:started', 'failed_job:',
		'queue:failed'], 'the events were ${kinds}'
	assert text(item(failed, 'job_name')) == 'app.SendInvoice'
	assert text(item(failed, 'queue')) == 'emails'
	assert text(item(failed, 'exception')).contains('Caused by: the mail server refused'), text(item(failed,
		'exception'))
	assert text(item(failed, 'exception_preview')) == 'Wrapped: sending the invoice: the mail server refused'
}

struct Logged {
mut:
	lines string
}

fn (mut l Logged) write(buf []u8) !int {
	l.lines += buf.bytestr()
	return buf.len
}

fn test_a_failed_job_event_that_cant_be_sent_is_an_error_naming_the_job() {
	mut logged := &Logged{}
	logger := log.new(log.new_text_handler(logged, log.HandlerOptions{
		level: log.level_debug
	}))
	mut e := new_events('unix:///nonexistent/cloud-events.sock', Options{
		logger: logger
	})
	ctx := context.background()
	e.emit(ctx, obj({
		'_cloud_event': s('queue')
		'type':         s('processed')
		'queue':        s('emails')
	}))
	e.emit(ctx, obj({
		'_cloud_event': s('failed_job')
		'queue':        s('emails')
		'job_name':     s('app.SendInvoice')
	}))
	lines := logged.lines.trim_space().split('\n')
	assert lines.len == 2 && lines[0].contains('level=DEBUG') && lines[1].contains('level=ERROR')
		&& lines[1].contains('job=app.SendInvoice') && lines[1].contains('queue=emails'), 'logged ${lines}'
}

fn test_cloud_failed_job_pages_are_read_by_version() {
	page := read_page('1', '{"data":[{"id":7,"connection":"cloud","queue":"default","payload":"{}"}],"links":{"self":"https://cloud.test/a","next":"https://cloud.test/b"}}')!
	assert page.data.len == 1 && page.data[0].id == '7' && page.next == 'https://cloud.test/b'
	single := read_page('', '{"id":"a1","connection":"cloud","queue":"emails","payload":"{}"}')!
	assert single.data.len == 1 && single.data[0].id == 'a1' && single.next == ''
	if _ := read_page('2', '{}') {
		assert false, 'read_page read version 2'
	} else {
		assert err.msg() == 'sqsqueue: unsupported payload version: 2'
	}
}

fn test_cloud_events_reconnect_once_after_the_peer_disconnects() {
	socket := temp_socket_path('events.sock')
	defer {
		os.rmdir_all(os.dir(socket)) or {}
	}
	mut listener := unix.listen_stream(socket)!
	defer {
		listener.close() or {}
	}
	received := chan string{cap: 4}
	closed_first := chan bool{cap: 1}
	spawn fn [mut listener, received, closed_first] () {
		mut first := listener.accept() or { return }
		mut r := io.new_buffered_reader(reader: first)
		if line := r.read_line() {
			received <- line
		}
		first.close() or {}
		closed_first <- true
		mut second := listener.accept() or { return }
		mut r2 := io.new_buffered_reader(reader: second)
		if line := r2.read_line() {
			received <- line
		}
		second.close() or {}
	}()

	mut e := new_events('unix://' + socket, Options{
		logger: log.discard()
	})
	ctx := context.background()
	e.emit(ctx, obj({
		'_cloud_event': s('queue')
		'type':         s('queued')
	}))
	select {
		line := <-received {
			assert line.contains('"type":"queued"'), line
		}
		5 * time.second {
			assert false, 'timed out waiting for the first event'
		}
	}
	_ := <-closed_first
	e.emit(ctx, obj({
		'_cloud_event': s('queue')
		'type':         s('processed')
	}))
	select {
		line := <-received {
			assert line.contains('"type":"processed"'), line
		}
		5 * time.second {
			assert false, 'timed out waiting for the retried second event'
		}
	}
}
