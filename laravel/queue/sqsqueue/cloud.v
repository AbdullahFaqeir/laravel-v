module sqsqueue

import context
import net
import net.unix
import time
import laravel.cloud
import laravel.config
import laravel.crypt
import laravel.httpclient
import laravel.jinja
import laravel.log
import laravel.queue

// CloudDriver keeps a Laravel Cloud application's managed queues: SQS
// queues, whose jobs Cloud's agent may hand out itself, and whose events,
// such as a job starting or failing, go to Cloud's socket for its
// dashboard.
@[heap]
pub struct CloudDriver {
mut:
	sqs    &Driver
	agent  ?&Agent
	events &Events
}

// new_cloud returns a driver of the managed queues sqs and cloud describe.
pub fn new_cloud(sqs config.SQS, c config.Cloud, options Options) &CloudDriver {
	mut d := &CloudDriver{
		sqs:    new(sqs, options)
		events: new_events(c.events, options)
	}
	if c.agent != '' {
		d.agent = &Agent{
			socket: c.agent
		}
	}
	return d
}

pub fn (mut d CloudDriver) push(ctx context.Context, name string, payload string, after time.Duration) ! {
	d.sqs.push(ctx, name, payload, after)!
	d.queued(ctx, name)
}

pub fn (mut d CloudDriver) push_bulk(ctx context.Context, name string, payloads []string) ! {
	d.sqs.push_bulk(ctx, name, payloads)!
	for _ in payloads {
		d.queued(ctx, name)
	}
}

pub fn (mut d CloudDriver) sizes(ctx context.Context, name string) !queue.Sizes {
	return d.sqs.sizes(ctx, name)
}

pub fn (mut d CloudDriver) clear(ctx context.Context, name string) !i64 {
	return d.sqs.clear(ctx, name)
}

pub fn (mut d CloudDriver) reserve(ctx context.Context, queues []string) !(queue.Reserved, bool) {
	mut j := &CloudJob{
		driver:     d
		started:    time.now()
		started_at: timestamp()
	}
	if mut agent := d.agent {
		if queues.len == 1 {
			handed, found := d.next(ctx, mut agent, queues[0])!
			if !found {
				return queue.no_job()
			}
			j.agent = handed
			j.queue_name = handed.queue_name
		} else {
			received, found := d.sqs.reserve(ctx, queues)!
			if !found {
				return queue.no_job()
			}
			j.sqs = received as &Job
			j.queue_name = received.queue()
		}
	} else {
		received, found := d.sqs.reserve(ctx, queues)!
		if !found {
			return queue.no_job()
		}
		j.sqs = received as &Job
		j.queue_name = received.queue()
	}
	d.events.emit(ctx, event({
		'_cloud_event': s('queue')
		'timestamp':    s(j.started_at)
		'type':         s('started')
		'queue':        s(j.queue_name)
	}))
	return queue.Reserved(j), true
}

fn (mut d CloudDriver) queued(ctx context.Context, name string) {
	d.events.emit(ctx, event({
		'_cloud_event': s('queue')
		'timestamp':    s(timestamp())
		'type':         s('queued')
		'queue':        s(name)
	}))
}

fn (mut d CloudDriver) next(ctx context.Context, mut agent Agent, name string) !(&AgentJob, bool) {
	for {
		m, found := agent.next(ctx)!
		if !found {
			return &AgentJob{}, false
		}
		o := d.sqs.open(ctx, m.body, m.received)!
		early := o.early or {
			return &AgentJob{
				message:     m
				queue_name:  name
				payload_of:  o.payload
				attempts_of: o.attempts
				received:    time.now()
			}, true
		}
		url := if m.url != '' { m.url } else { d.sqs.url(ctx, name)! }
		hop := context.background()
		d.sqs.send(hop, url, early, o.wait, '')!
		agent.report(hop, m, 'processed', none)!
	}
	return &AgentJob{}, false
}

// CloudJob is a job a managed queue gave out, from SQS or from the agent.
@[heap]
struct CloudJob {
mut:
	driver     &CloudDriver = unsafe { nil }
	sqs        ?&Job
	agent      ?&AgentJob
	queue_name string
	started    time.Time
	started_at string
}

fn (j &CloudJob) queue() string {
	return j.queue_name
}

fn (j &CloudJob) payload() string {
	if s := j.sqs {
		return s.payload_of
	}
	if a := j.agent {
		return a.payload_of
	}
	return ''
}

fn (j &CloudJob) attempts() int {
	if s := j.sqs {
		return s.attempts_of
	}
	if a := j.agent {
		return a.attempts_of
	}
	return 0
}

fn (mut j CloudJob) renew(ctx context.Context) !bool {
	if mut s := j.sqs {
		return s.renew(ctx)
	}
	return true
}

fn (mut j CloudJob) delete(ctx context.Context) !bool {
	held := j.delete_message(ctx)!
	if held {
		j.finished(ctx, 'processed', timestamp())
	}
	return held
}

fn (mut j CloudJob) release(ctx context.Context, after time.Duration) !bool {
	mut held := true
	if mut s := j.sqs {
		held = s.release(ctx, after)!
	} else if a := j.agent {
		secs := j.driver.sqs.released_for(ctx, after, time.now() - a.received)
		mut agent := j.driver.agent or { return error('sqsqueue: the job came from an agent the driver lacks') }
		agent.report(ctx, a.message, 'released', secs)!
	}
	if held {
		j.finished(ctx, 'released', timestamp())
	}
	return held
}

// fail removes a job that failed for good, and sends Cloud its failure,
// which Cloud keeps for its dashboard and for queue:retry.
fn (mut j CloudJob) fail(ctx context.Context, err IError) !bool {
	held := j.delete_message(ctx)!
	if !held {
		return false
	}
	failed_at := timestamp()
	stored := jinja.from_json(j.payload()) or { jinja.none_value }
	// A V error doesn't record where it was made, so the preview names only
	// its type and message, and the description adds each cause.
	preview := error_type(err) + ': ' + err.msg()
	mut described := preview
	mut cause := cause_of(err)
	for {
		c := cause or { break }
		described += '\nCaused by: ' + c.msg()
		cause = cause_of(c)
	}
	j.driver.events.emit(ctx, event({
		'_cloud_event':      s('failed_job')
		'id':                s(queue.new_id())
		'queue':             s(j.queue_name)
		'started_at':        s(j.started_at)
		'attempts':          jinja.from_i64(j.attempts())
		'payload':           s(j.payload())
		'exception_preview': s(truncate(preview, 1001))
		'job_name':          s(text(item(stored, 'job')))
		'exception':         s(described)
	}))
	j.finished(ctx, 'failed', failed_at)
	return true
}

fn (mut j CloudJob) delete_message(ctx context.Context) !bool {
	if mut s := j.sqs {
		return s.delete(ctx)
	}
	a := j.agent or { return false }
	mut agent := j.driver.agent or { return error('sqsqueue: the job came from an agent the driver lacks') }
	agent.report(ctx, a.message, 'processed', none)!
	return true
}

fn (mut j CloudJob) finished(ctx context.Context, kind string, at string) {
	j.driver.events.emit(ctx, event({
		'_cloud_event': s('queue')
		'timestamp':    s(at)
		'type':         s(kind)
		'queue':        s(j.queue_name)
		'duration_ms':  jinja.from_i64((time.now() - j.started).milliseconds())
	}))
}

// Unwrapper is an error with a cause, as notification.ChannelError's
// error from its channel.
pub interface Unwrapper {
	unwrap() IError
}

fn cause_of(err IError) ?IError {
	if err is Unwrapper {
		return err.unwrap()
	}
	return none
}

// error_type names an error's type for Cloud, such as queue.TimeoutError.
fn error_type(err IError) string {
	return err.type_name().trim_left('&')
}

fn truncate(line string, n int) string {
	runes := line.runes()
	if runes.len > n {
		return runes[..n].string()
	}
	return line
}

// timestamp is now in UTC, as Cloud's events carry it.
fn timestamp() string {
	t := time.utc()
	return '${t.year:04d}-${t.month:02d}-${t.day:02d} ${t.hour:02d}:${t.minute:02d}:${t.second:02d}.${t.nanosecond / 1000:06d}'
}

// AgentJob is a job Cloud's agent handed out.
@[heap]
struct AgentJob {
mut:
	message     AgentMessage
	queue_name  string
	payload_of  string
	attempts_of int
	received    time.Time
}

// AgentMessage is a message the agent handed out.
struct AgentMessage {
	id       string
	receipt  string
	url      string
	body     string
	received int
}

const agent_next_timeout = 65 * time.second
const agent_result_timeout = 10 * time.second

// Agent is Cloud's agent, which a worker asks for its next job and tells
// how each ended, over HTTP on a Unix socket.
@[heap]
pub struct Agent {
	socket string
}

fn unreachable(message string) IError {
	return error('sqsqueue: ' + message)
}

// next asks the agent for a job, trying three times, and returns false
// when it has none.
fn (mut a Agent) next(ctx context.Context) !(AgentMessage, bool) {
	mut status := 0
	mut body := ''
	mut failed := ?IError(none)
	for wait in [time.Duration(0), 0, 500 * time.millisecond] {
		if wait > 0 {
			time.sleep(wait)
		}
		mut c := ctx
		if c.err() !is none {
			return context.cause(ctx)
		}
		got_status, got_body := a.request(ctx, 'GET', '/next', '', agent_next_timeout) or {
			failed = err
			continue
		}
		status = got_status
		body = got_body
		failed = none
		if status / 100 == 2 {
			break
		}
	}
	if e := failed {
		return unreachable('the Laravel Cloud agent runtime socket is unreachable: ${e.msg()}')
	}
	if status == 204 {
		return AgentMessage{}, false
	}
	if status != 200 {
		return unreachable('the Laravel Cloud agent returned HTTP ${status} from GET /next')
	}
	if !body.trim_space().starts_with('{') {
		return unreachable("the Laravel Cloud agent returned a body that isn't an object from GET /next")
	}
	m := jinja.from_json(body) or {
		return unreachable("the Laravel Cloud agent returned a body that isn't an object from GET /next")
	}
	id := text(item(m, 'messageId'))
	if id == '' {
		return AgentMessage{}, false
	}
	count := text(item(item(m, 'attributes'), 'ApproximateReceiveCount')).int()
	return AgentMessage{
		id:       id
		receipt:  text(item(m, 'receiptHandle'))
		url:      text(item(m, 'queueUrl'))
		body:     text(item(m, 'body'))
		received: if count > 1 { count } else { 1 }
	}, true
}

// report tells the agent how a job ended, trying three times.
fn (mut a Agent) report(ctx context.Context, m AgentMessage, status string, delay ?i64) ! {
	mut outcome := {
		'messageId': s(m.id)
		'status':    s(status)
	}
	if m.receipt != '' {
		outcome['receiptHandle'] = s(m.receipt)
	}
	if d := delay {
		outcome['delay'] = jinja.from_i64(d)
	}
	body := jinja.marshal(obj(outcome), jinja.MarshalOptions{})!
	mut code := 0
	mut last := ?IError(none)
	for attempt := 1; true; attempt++ {
		got, _ := a.request(ctx, 'POST', '/result', body, agent_result_timeout) or {
			last = err
			if attempt == 3 {
				break
			}
			time.sleep(100 * time.millisecond)
			continue
		}
		code = got
		last = none
		break
	}
	if e := last {
		return unreachable('the Laravel Cloud agent runtime socket is unreachable: ${e.msg()}')
	}
	if code / 100 != 2 {
		return unreachable('the Laravel Cloud agent returned HTTP ${code} from POST /result')
	}
}

// request sends one HTTP/1.1 request on the agent's socket and returns its
// status and body.
fn (mut a Agent) request(ctx context.Context, method string, path string, body string, timeout time.Duration) !(int, string) {
	mut conn := unix.connect_stream(a.socket)!
	defer {
		conn.close() or {}
	}
	mut head := '${method} ${path} HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n'
	if method == 'POST' {
		head += 'Content-Type: application/json\r\nContent-Length: ${body.len}\r\n'
	}
	conn.write_string(head + '\r\n' + body)!
	deadline := time.now().add(timeout)
	mut response := []u8{}
	mut buf := []u8{len: 16 * 1024}
	for {
		mut c := ctx
		if c.err() !is none {
			return context.cause(ctx)
		}
		if time.now() >= deadline {
			return error('i/o timeout')
		}
		conn.set_read_timeout(50 * time.millisecond)
		n := conn.read(mut buf) or {
			if err.code() == net.err_timed_out_code {
				continue
			}
			break
		}
		if n <= 0 {
			break
		}
		response << buf[..n]
		if complete(response) {
			break
		}
	}
	return parse_response(response.bytestr())
}

// complete reports whether a response has its whole body, by its
// Content-Length.
fn complete(response []u8) bool {
	answer := response.bytestr()
	end := answer.index('\r\n\r\n') or { return false }
	head := answer[..end].to_lower()
	length_at := head.index('content-length:') or { return false }
	length := head[length_at + 'content-length:'.len..].all_before('\r\n').trim_space().int()
	return answer.len - end - 4 >= length
}

fn parse_response(response string) !(int, string) {
	end := response.index('\r\n\r\n') or { return error('the agent sent no response') }
	head := response[..end]
	status := head.all_before('\r\n').split(' ')
	if status.len < 2 || !status[0].starts_with('HTTP/') {
		return error('the agent sent a malformed response')
	}
	mut body := response[end + 4..]
	if head.to_lower().contains('transfer-encoding: chunked') {
		body = dechunk(body)
	}
	return status[1].int(), body
}

fn dechunk(chunked string) string {
	mut out := []u8{}
	mut rest := chunked
	for {
		size_line := rest.all_before('\r\n')
		size := ('0x' + size_line.all_before(';').trim_space()).int()
		if size <= 0 || rest.len < size_line.len + 2 + size {
			break
		}
		start := size_line.len + 2
		out << rest[start..start + size].bytes()
		rest = rest[start + size..].trim_string_left('\r\n')
	}
	return out.bytestr()
}

// Events sends a managed queue's events to Cloud's socket.
@[heap]
struct Events {
mut:
	socket &cloud.Socket = unsafe { nil }
	logger &log.Logger   = unsafe { nil }
}

fn new_events(address string, options Options) &Events {
	return &Events{
		socket: cloud.new_socket(address)
		logger: if isnil(options.logger) { log.default_logger() } else { options.logger }
	}
}

fn event(fields map[string]jinja.Value) jinja.Value {
	return obj(fields)
}

fn (mut e Events) emit(ctx context.Context, ev jinja.Value) {
	mut line := (jinja.marshal(ev, jinja.MarshalOptions{}) or {
		e.dropped(ctx, ev, err)
		return
	}).bytes()
	line << `\n`
	e.socket.send(line) or { e.dropped(ctx, ev, err) }
}

fn (mut e Events) dropped(ctx context.Context, ev jinja.Value, err IError) {
	if text(item(ev, '_cloud_event')) != 'failed_job' {
		e.logger.debug(ctx, "a Laravel Cloud queue event couldn't be sent", log.attr('socket',
			e.socket.address()), log.attr('error', err.msg()))
		return
	}
	mut job := text(item(ev, 'job_name'))
	if job == '' {
		job = text(item(ev, 'id'))
	}
	e.logger.error(ctx, "a Laravel Cloud queue event couldn't be sent", log.attr('socket',
		e.socket.address()), log.attr('error', err.msg()), log.attr('job', job), log.attr('queue',
		text(item(ev, 'queue'))))
}

fn (mut e Events) close() {
	e.socket.close()
}

// is_cloud_url reports whether queue:retry was given Laravel Cloud's URL
// of failed jobs, in place of a failed job's ID.
pub fn is_cloud_url(id string) bool {
	return id.starts_with('https://')
}

// cloud_failed_jobs reads the failed jobs Laravel Cloud kept at url, page
// by page, decrypting each with the application's key.
pub fn cloud_failed_jobs(ctx context.Context, url string, encrypter &crypt.Encrypter, client ?httpclient.Client) ![]queue.FailedJob {
	c := client or { httpclient.timeout(10 * time.second) }
	cipher := encrypter.cipher().str().to_upper()
	mut jobs := []queue.FailedJob{}
	mut next := url
	for next != '' {
		version, body := fetch(ctx, c, next, cipher)!
		decrypted := encrypter.decrypt_string(body) or {
			return error("sqsqueue: Laravel Cloud's failed jobs couldn't be decrypted: ${err.msg()}")
		}
		page := read_page(version, decrypted)!
		for record in page.data {
			jobs << queue.FailedJob{
				id:         record.id
				connection: record.connection
				queue:      record.queue
				payload:    record.payload
			}
		}
		next = page.next
	}
	return jobs
}

// CloudPage is a page of the failed jobs Cloud kept.
pub struct CloudPage {
pub:
	data []CloudRecord
	next string
}

// CloudRecord is one failed job Cloud kept.
pub struct CloudRecord {
pub:
	id         string
	connection string
	queue      string
	payload    string
}

// read_page reads a page in its payload version: 1, a page, or none, one
// job.
pub fn read_page(version string, body string) !CloudPage {
	if version !in ['1', ''] {
		return error('sqsqueue: unsupported payload version: ${version}')
	}
	v := jinja.from_json(body) or {
		return error("sqsqueue: Laravel Cloud's failed jobs couldn't be read: ${err.msg()}")
	}
	if version == '' {
		return CloudPage{
			data: [record_of(v)]
		}
	}
	return CloudPage{
		data: items(item(v, 'data')).map(record_of(it))
		next: text(item(item(v, 'links'), 'next'))
	}
}

// record_of reads a job, whose ID is a number or a string, as its JSON.
fn record_of(v jinja.Value) CloudRecord {
	id := item(v, 'id')
	return CloudRecord{
		id:         jinja.marshal(id, jinja.MarshalOptions{}) or { '' }.trim('"')
		connection: text(item(v, 'connection'))
		queue:      text(item(v, 'queue'))
		payload:    text(item(v, 'payload'))
	}
}

// fetch gets a page, trying ten times with a backoff, unless Cloud
// refuses.
fn fetch(ctx context.Context, client httpclient.Client, url string, cipher string) !(string, string) {
	for attempt := 1; true; attempt++ {
		mut status := 0
		mut failed := ''
		if res := client.header('Cloud-Payload-Version', '1').header('Cloud-Encryption-Cipher',
			cipher).get(ctx, url)
		{
			if res.status / 100 == 2 {
				return res.header.get('Cloud-Payload-Version'), res.body.bytestr()
			}
			status = res.status
			failed = 'HTTP ${status}'
		} else {
			failed = err.msg()
		}
		mut c := ctx
		if status == 403 || attempt == 10 || c.err() !is none {
			return error("sqsqueue: Laravel Cloud's failed jobs couldn't be fetched from ${url}: ${failed}")
		}
		time.sleep((500 * time.millisecond) * (1 << (attempt - 1)))
	}
	return error('unreachable')
}

// retried tells Cloud that a failed job it kept was retried.
pub fn retried(ctx context.Context, c config.Cloud, logger &log.Logger, job queue.FailedJob) {
	mut e := new_events(c.events, Options{
		logger: logger
	})
	defer {
		e.close()
	}
	e.emit(ctx, event({
		'_cloud_event': s('failed_job')
		'id':           s(job.id)
		'queue':        s(job.queue)
		'retried_at':   s(timestamp())
	}))
}


// messaging_system names the backend for the job's span.
fn (j &CloudJob) messaging_system() string {
	return 'aws_sqs'
}
