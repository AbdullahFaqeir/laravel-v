// Module sqsqueue is a queue driver that keeps jobs on Amazon SQS, and
// Laravel Cloud's managed queues on it, as the Go port's sqsqueue: it
// sends SQS's JSON protocol signed with Signature Version 4, keeps a
// payload too large for a message in the cache, and hops a delay longer
// than SQS allows.
module sqsqueue

import context
import crypto.rand
import sync
import time
import laravel.aws
import laravel.cache
import laravel.config
import laravel.httpclient
import laravel.jinja
import laravel.log
import laravel.queue

// max_delay is the longest SQS delays a message.
pub const max_delay = 15 * time.minute

// max_visibility is the longest a received message stays hidden.
pub const max_visibility = 12 * time.hour

// max_message is the most a message's body holds: 1 MiB.
pub const max_message = 1024 * 1024

// max_batch is how many messages one SendMessageBatch sends.
const max_batch = 10

const overflow_prefix = 'laravel:sqs-payloads:'
const overflow_ttl = 14 * 24 * time.hour

// Options are what a driver uses besides its settings.
@[params]
pub struct Options {
pub:
	// cache keeps payloads too large for a message, when overflow is on.
	cache  &cache.Cache = unsafe { nil }
	logger &log.Logger  = unsafe { nil }
	// client sends the requests; a client of its own by default.
	client ?httpclient.Client
}

// Driver keeps jobs on SQS.
@[heap]
pub struct Driver {
	cfg      config.SQS
	endpoint string
	region   fn () string = unsafe { nil }
	options  Options
mut:
	credentials aws.Provider
	client      httpclient.Client
	mu          &sync.Mutex = sync.new_mutex()
	urls        map[string]string
	logger      &log.Logger = unsafe { nil }
}

// new returns a driver of the queues cfg describes. It signs with cfg's
// keys, or with the credentials the AWS SDKs find.
pub fn new(cfg config.SQS, options Options) &Driver {
	return &Driver{
		cfg:         cfg
		endpoint:    cfg.endpoint.trim_right('/')
		region:      aws.region(cfg.region, cfg.endpoint)
		credentials: aws.credentials_for(cfg.credentials)
		options:     options
		client:      options.client or { httpclient.new() }
		logger:      if isnil(options.logger) { log.default_logger() } else { options.logger }
	}
}

pub fn (mut d Driver) push(ctx context.Context, name string, payload string, after time.Duration) ! {
	url := d.url(ctx, name)!
	e, dedup := grouped(payload)
	d.send(ctx, url, e, after, dedup)!
}

pub fn (mut d Driver) push_bulk(ctx context.Context, name string, payloads []string) ! {
	url := d.url(ctx, name)!
	mut messages := []Message{}
	for payload in payloads {
		e, dedup := grouped(payload)
		messages << d.message(ctx, url, e, 0, dedup)!
	}
	mut start := 0
	for start < messages.len {
		mut entries := []jinja.Value{}
		mut size := 0
		for start < messages.len && entries.len < max_batch
			&& (entries.len == 0 || size + messages[start].body.len <= max_message) {
			m := messages[start]
			start++
			size += m.body.len
			mut fields := {
				'Id': s(entries.len.str())
			}
			m.fields(mut fields)
			entries << obj(fields)
		}
		sent := d.call(ctx, 'SendMessageBatch', obj({
			'QueueUrl': s(url)
			'Entries':  jinja.from_seq(entries)
		})) or { return failure('send jobs to', url, err) }
		failed := items(item(sent, 'Failed'))
		if failed.len > 0 {
			return error('sqsqueue: SQS refused ${failed.len} of the jobs sent to the queue ${url}: ${text(item(failed[0],
				'Code'))} ${text(item(failed[0], 'Message'))}')
		}
	}
}

pub fn (mut d Driver) reserve(ctx context.Context, queues []string) !(queue.Reserved, bool) {
	for name in queues {
		job, found := d.receive(ctx, name)!
		if found {
			return queue.Reserved(job), true
		}
	}
	return queue.no_job()
}

pub fn (mut d Driver) clear(ctx context.Context, name string) !i64 {
	sizes := d.sizes(ctx, name)!
	url := d.url(ctx, name)!
	d.call(ctx, 'PurgeQueue', obj({
		'QueueUrl': s(url)
	})) or { return failure('purge', url, err) }
	return sizes.total()
}

pub fn (mut d Driver) sizes(ctx context.Context, name string) !queue.Sizes {
	url := d.url(ctx, name)!
	got := d.call(ctx, 'GetQueueAttributes', obj({
		'QueueUrl':       s(url)
		'AttributeNames': jinja.from_seq([s('ApproximateNumberOfMessages'),
			s('ApproximateNumberOfMessagesDelayed'), s('ApproximateNumberOfMessagesNotVisible')])
	})) or { return failure('count the jobs on', url, err) }
	attributes := item(got, 'Attributes')
	count := fn [attributes] (name string) i64 {
		return text(item(attributes, name)).i64()
	}
	return queue.Sizes{
		pending:  count('ApproximateNumberOfMessages')
		delayed:  count('ApproximateNumberOfMessagesDelayed')
		reserved: count('ApproximateNumberOfMessagesNotVisible')
	}
}

// create_queue creates a queue, for tests against an emulator; a name
// ending in .fifo makes a FIFO queue.
pub fn (mut d Driver) create_queue(ctx context.Context, name string) ! {
	mut fields := {
		'QueueName': s(name)
	}
	if name.ends_with('.fifo') {
		fields['Attributes'] = obj({
			'FifoQueue': s('true')
		})
	}
	d.call(ctx, 'CreateQueue', obj(fields))!
}

// url is a queue's URL: a URL as it is, the prefix and the name with its
// suffix, or the one GetQueueUrl gives, kept for next time.
pub fn (mut d Driver) url(ctx context.Context, name string) !string {
	if name.starts_with('https://') || name.starts_with('http://') {
		return name
	}
	mut full := name + d.cfg.suffix
	if name.ends_with('.fifo') {
		full = name.trim_string_right('.fifo') + d.cfg.suffix + '.fifo'
	}
	prefix := d.cfg.prefix.trim_right('/')
	if prefix != '' {
		return prefix + '/' + full
	}
	d.mu.lock()
	if found := d.urls[full] {
		d.mu.unlock()
		return found
	}
	d.mu.unlock()
	got := d.call(ctx, 'GetQueueUrl', obj({
		'QueueName': s(full)
	})) or { return failure('find the URL of', full, err) }
	url := text(item(got, 'QueueUrl'))
	d.mu.lock()
	d.urls[full] = url
	d.mu.unlock()
	return url
}

fn (mut d Driver) send(ctx context.Context, url string, e Envelope, after time.Duration, dedup string) ! {
	m := d.message(ctx, url, e, after, dedup)!
	mut fields := {
		'QueueUrl': s(url)
	}
	m.fields(mut fields)
	d.call(ctx, 'SendMessage', obj(fields)) or {
		return failure('send a job to', url, err)
	}
}

// Message is a message ready to send.
pub struct Message {
pub:
	body          string
	delay_seconds i64
	group         string
	dedup         string
}

fn (m Message) fields(mut fields map[string]jinja.Value) {
	fields['MessageBody'] = s(m.body)
	if m.delay_seconds > 0 {
		fields['DelaySeconds'] = jinja.from_i64(m.delay_seconds)
	}
	if m.group != '' {
		fields['MessageGroupId'] = s(m.group)
	}
	if m.dedup != '' {
		fields['MessageDeduplicationId'] = s(m.dedup)
	}
}

// message is the message of an envelope: a FIFO queue's in a group with a
// deduplication ID and without a delay, one too large overflowing into the
// cache, and one delayed past max_delay carrying when it's available.
pub fn (mut d Driver) message(ctx context.Context, url string, envelope Envelope, after time.Duration, dedup string) !Message {
	fifo := url.ends_with('.fifo')
	secs := seconds(after)
	if fifo && secs > 0 {
		return error("sqsqueue: the SQS FIFO queue ${url} can't delay jobs, since a delayed job would hold up every job behind it in its group: dispatch delayed jobs to a standard queue")
	}
	mut e := Envelope{
		...envelope
		available_at: 0
	}
	if secs > seconds(max_delay) {
		e = Envelope{
			...e
			available_at: time.now().unix() + secs
		}
	}
	mut body := e.json()
	if body.len > max_message || d.cfg.overflow_always {
		body = d.overflow(ctx, e, body.len)!
	}
	mut m := Message{
		body:          body
		delay_seconds: if secs < seconds(max_delay) { secs } else { seconds(max_delay) }
		group:         e.group
	}
	if fifo {
		m = Message{
			...m
			group: if m.group != '' { m.group } else { url.all_after_last('/') }
			dedup: if dedup != '' { dedup } else { random_text() }
		}
	}
	return m
}

fn (mut d Driver) overflow(ctx context.Context, e Envelope, size int) !string {
	if e.cached {
		return e.json()
	}
	if !d.cfg.overflow && !d.cfg.overflow_always {
		return error('sqsqueue: the job is ${size} bytes, more than an SQS message holds: set SQS_OVERFLOW_ENABLED=true to keep large payloads in the cache')
	}
	if isnil(d.options.cache) {
		return error('sqsqueue: the job is too large for SQS, and the driver has no cache to keep it in')
	}
	key := overflow_prefix + random_text()
	d.options.cache.put(ctx, key, e.payload, overflow_ttl)!
	return Envelope{
		...e
		payload: key
		cached:  true
	}.json()
}

// Opened is a received message's payload, or the envelope of one that came
// back before its delay ended, with how long it has left.
struct Opened {
	payload  string
	attempts int
	early    ?Envelope
	wait     time.Duration
}

fn (mut d Driver) open(ctx context.Context, body string, received int) !Opened {
	e := read(body)
	now := time.now().unix()
	if e.available_at > now {
		return Opened{
			early: e
			wait:  (e.available_at - now) * time.second
		}
	}
	mut payload := e.payload
	if e.cached {
		if isnil(d.options.cache) {
			return error("sqsqueue: the job's payload is in the cache, and the driver has no cache")
		}
		cached, found := d.options.cache.get[string](ctx, payload)!
		if !found {
			d.logger.warn(ctx, "a queued job's payload is missing from the cache", log.attr('key',
				payload))
		}
		payload = cached
	}
	return Opened{
		payload:  payload
		attempts: if received > 1 { received } else { 1 }
	}
}

fn (mut d Driver) receive(ctx context.Context, name string) !(&Job, bool) {
	url := d.url(ctx, name)!
	for {
		got := d.call(ctx, 'ReceiveMessage', obj({
			'QueueUrl':                    s(url)
			'MaxNumberOfMessages':         jinja.from_i64(1)
			'VisibilityTimeout':           jinja.from_i64(i64(queue.lease / time.second))
			'MessageSystemAttributeNames': jinja.from_seq([s('ApproximateReceiveCount')])
			'AttributeNames':              jinja.from_seq([s('ApproximateReceiveCount')])
		})) or { return failure('receive a job from', url, err) }
		messages := items(item(got, 'Messages'))
		if messages.len == 0 {
			return &Job{}, false
		}
		m := messages[0]
		received := text(item(item(m, 'Attributes'), 'ApproximateReceiveCount')).int()
		receipt := text(item(m, 'ReceiptHandle'))
		o := d.open(ctx, text(item(m, 'Body')), received)!
		early := o.early or {
			return &Job{
				driver:      d
				url:         url
				receipt:     receipt
				queue_name:  name
				payload_of:  o.payload
				attempts_of: o.attempts
				received:    time.now()
			}, true
		}
		// A delay longer than SQS allows hops: the message goes back for
		// what's left of it.
		hop := context.background()
		d.send(hop, url, early, o.wait, '')!
		d.remove(hop, url, receipt)!
	}
	return &Job{}, false
}

fn (mut d Driver) hide(ctx context.Context, url string, receipt string, secs i64) !bool {
	d.call(ctx, 'ChangeMessageVisibility', obj({
		'QueueUrl':          s(url)
		'ReceiptHandle':     s(receipt)
		'VisibilityTimeout': jinja.from_i64(secs)
	})) or {
		if lost(err) {
			return false
		}
		return failure("change a job's visibility on", url, err)
	}
	return true
}

fn (mut d Driver) remove(ctx context.Context, url string, receipt string) !bool {
	d.call(ctx, 'DeleteMessage', obj({
		'QueueUrl':      s(url)
		'ReceiptHandle': s(receipt)
	})) or {
		if lost(err) {
			return false
		}
		return failure('delete a job from', url, err)
	}
	return true
}

// released_for is how long a released job hides: its delay, but no longer
// than SQS hides a message, max_visibility after it was received.
pub fn (mut d Driver) released_for(ctx context.Context, after time.Duration, held time.Duration) i64 {
	mut left := seconds(max_visibility) - seconds(held) - 1
	if left < 0 {
		left = 0
	}
	secs := seconds(after)
	if secs > left {
		d.logger.warn(ctx, "SQS hides a released job for at most 12 hours after it was received, so it's available sooner than its delay",
			log.attr('seconds', secs))
	}
	return if secs < left { secs } else { left }
}

// Job is a received message.
@[heap]
pub struct Job {
mut:
	driver      &Driver = unsafe { nil }
	url         string
	receipt     string
	queue_name  string
	payload_of  string
	attempts_of int
	received    time.Time
}

fn (j &Job) queue() string {
	return j.queue_name
}

fn (j &Job) payload() string {
	return j.payload_of
}

fn (j &Job) attempts() int {
	return j.attempts_of
}

fn (mut j Job) renew(ctx context.Context) !bool {
	return j.driver.hide(ctx, j.url, j.receipt, i64(queue.lease / time.second))
}

fn (mut j Job) delete(ctx context.Context) !bool {
	return j.driver.remove(ctx, j.url, j.receipt)
}

fn (mut j Job) release(ctx context.Context, after time.Duration) !bool {
	return j.driver.hide(ctx, j.url, j.receipt, j.driver.released_for(ctx, after, time.now() - j.received))
}

// Envelope is a message's body: the job's payload, or the cache key that
// holds it, its FIFO group, and when a delay longer than SQS allows ends.
pub struct Envelope {
pub:
	payload      string
	cached       bool
	group        string
	available_at i64
}

// json writes the envelope in the Go port's field order.
pub fn (e Envelope) json() string {
	mut m := jinja.new_value_map()
	m.insert(s('payload'), s(e.payload))
	if e.cached {
		m.insert(s('cached'), jinja.from_bool(true))
	}
	if e.group != '' {
		m.insert(s('group'), s(e.group))
	}
	if e.available_at != 0 {
		m.insert(s('available_at'), jinja.from_i64(e.available_at))
	}
	return jinja.marshal(jinja.from_map(m), jinja.MarshalOptions{}) or { '{}' }
}

// grouped is a payload's envelope with the FIFO group the job names, and
// its deduplication ID.
fn grouped(payload string) (Envelope, string) {
	mut group := ''
	mut dedup := ''
	if v := jinja.from_json(payload) {
		group = text(item(v, 'group'))
		dedup = text(item(v, 'deduplication_id'))
	}
	return Envelope{
		payload: payload
		group:   group
	}, dedup
}

// read is a received body's envelope; a body that isn't one is a payload,
// as a job another application sent.
pub fn read(body string) Envelope {
	v := jinja.from_json(body) or { return Envelope{
		payload: body
	} }
	if v.kind() != .map {
		return Envelope{
			payload: body
		}
	}
	payload := item(v, 'payload')
	if payload.kind() != .string {
		return Envelope{
			payload: body
		}
	}
	cached := item(v, 'cached')
	available := item(v, 'available_at')
	return Envelope{
		payload:      payload.as_str() or { '' }
		cached:       cached.kind() == .bool && cached.is_true()
		group:        text(item(v, 'group'))
		available_at: available.as_i64() or { 0 }
	}
}

// seconds rounds a duration up to whole seconds, at least zero.
pub fn seconds(d time.Duration) i64 {
	if d <= 0 {
		return 0
	}
	return i64((d + time.second - 1) / time.second)
}

// ApiError is SQS's answer to a request it refused.
pub struct ApiError {
	Error
pub:
	status  int
	code    string
	message string
}

pub fn (e ApiError) msg() string {
	return '${e.code} (HTTP ${e.status}): ${e.message}'
}

// call sends an action of SQS's JSON protocol and returns its answer.
fn (mut d Driver) call(ctx context.Context, action string, input jinja.Value) !jinja.Value {
	body := jinja.marshal(input, jinja.MarshalOptions{})!
	region := d.region()
	endpoint := if d.endpoint != '' { d.endpoint } else { 'https://sqs.${region}.amazonaws.com' }
	credentials := d.credentials.retrieve(ctx) or {
		return error("sqsqueue: couldn't sign the request: ${err.msg()}")
	}
	signer := aws.Signer{
		credentials: d.credentials
		region:      region
		service:     'sqs'
	}
	hash := aws.payload_hash(body.bytes())
	res := d.client.header('X-Amz-Target', 'AmazonSQS.' + action).body(body.bytes(), 'application/x-amz-json-1.0').before_sending(fn [signer, credentials, hash] (mut req httpclient.Request) ! {
		signer.sign_with(credentials, mut req, hash)
	}).post(ctx, endpoint + '/')!
	answer := res.body.bytestr()
	if res.status / 100 != 2 {
		failed := jinja.from_json(answer) or { jinja.none_value }
		mut code := text(item(failed, '__type'))
		if code == '' {
			code = res.header.get('X-Amzn-Query-Error').all_before(';')
		}
		mut message := text(item(failed, 'message'))
		if message == '' {
			message = text(item(failed, 'Message'))
		}
		if message == '' {
			message = answer.trim_space()
		}
		return ApiError{
			status:  res.status
			code:    code.all_after_last('#')
			message: message
		}
	}
	if answer.trim_space() == '' {
		return jinja.none_value
	}
	return jinja.from_json(answer)
}

// lost reports whether a request failed because the worker's receipt no
// longer holds the message.
fn lost(err IError) bool {
	if err is ApiError {
		match err.code {
			'ReceiptHandleIsInvalid', 'MessageNotInflight', 'AWS.SimpleQueueService.MessageNotInflight' {
				return true
			}
			'InvalidParameterValue' {
				return err.message.contains('ReceiptHandle')
			}
			else {}
		}
	}
	return false
}

fn failure(action string, name string, err IError) IError {
	if err is ApiError {
		if err.code in ['QueueDoesNotExist', 'AWS.SimpleQueueService.NonExistentQueue'] {
			return error("sqsqueue: the SQS queue ${name} doesn't exist")
		}
	}
	return error("sqsqueue: couldn't ${action} the SQS queue ${name}: ${err.msg()}")
}

// random_text is 26 random base32 characters, as Go's rand.Text.
fn random_text() string {
	alphabet := 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567'
	bytes := rand.bytes(26) or { []u8{len: 26} }
	return bytes.map(alphabet[it % 32]).bytestr()
}

fn s(value string) jinja.Value {
	return jinja.from_str(value)
}

// obj is a JSON object of fields, whose keys Go's encoder writes sorted.
fn obj(fields map[string]jinja.Value) jinja.Value {
	mut keys := fields.keys()
	keys.sort()
	mut m := jinja.new_value_map()
	for key in keys {
		m.insert(s(key), fields[key] or { jinja.none_value })
	}
	return jinja.from_map(m)
}

fn item(v jinja.Value, key string) jinja.Value {
	if v.kind() != .map {
		return jinja.none_value
	}
	return v.get_item(s(key)) or { jinja.none_value }
}

fn items(v jinja.Value) []jinja.Value {
	if v.kind() != .seq {
		return []
	}
	mut out := []jinja.Value{}
	n := v.len() or { 0 }
	for i in 0 .. n {
		out << v.get_item(jinja.from_i64(i)) or { continue }
	}
	return out
}

fn text(v jinja.Value) string {
	if v.kind() == .number {
		return (v.as_i64() or { 0 }).str()
	}
	return v.as_str() or { '' }
}


// messaging_system names the backend for the job's span.
fn (j &Job) messaging_system() string {
	return 'aws_sqs'
}
