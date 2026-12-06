// Module sqstest runs a fake Amazon SQS for tests, as an emulator such as
// ElasticMQ would: it answers SQS's JSON protocol over HTTP, keeps
// standard and FIFO queues in memory, and hides, delays, deduplicates and
// counts their messages as SQS does.
//
//	mut server := sqstest.new_server()!
//	defer { server.close() }
//	cfg := config.SQS{endpoint: server.url, prefix: server.url + '/000000000000'}
module sqstest

import crypto.md5
import crypto.rand
import sync
import time
import laravel.httptest
import laravel.jinja

// account is the account ID in the queues' URLs, as ElasticMQ's.
pub const account = '000000000000'

// max_message is the most a message's body, or a batch's bodies, hold.
pub const max_message = 1024 * 1024

const dedup_window = 5 * time.minute

// Server is a running fake SQS; url is its endpoint.
@[heap]
pub struct Server {
pub:
	url string
mut:
	http  &httptest.Server = unsafe { nil }
	state &State           = unsafe { nil }
}

// State is what the server keeps.
@[heap]
struct State {
mut:
	url      string
	mu       &sync.Mutex = sync.new_mutex()
	queues   map[string]&Queue
	requests []Request
	ids      int
}

// Request is a request the server answered: its action, and the
// credential its Authorization header names.
pub struct Request {
pub:
	action     string
	credential string
}

@[heap]
struct Queue {
	name string
	fifo bool
mut:
	messages []&Message
	// dedups are the deduplication IDs a FIFO queue saw, with when.
	dedups map[string]time.Time
}

@[heap]
struct Message {
	id    string
	body  string
	group string
mut:
	visible_at time.Time
	receipt    string
	received   int
	inflight   bool
}

// new_server starts a fake SQS on a free port of 127.0.0.1.
pub fn new_server() !&Server {
	mut state := &State{}
	server := httptest.new_server(fn [mut state] (mut w httptest.ResponseWriter, r &httptest.Request) {
		state.serve(mut w, r)
	})!
	state.url = server.url
	return &Server{
		url:   server.url
		http:  server
		state: state
	}
}

// close stops the server.
pub fn (mut s Server) close() {
	mut h := s.http
	h.close()
}

// requests returns the requests the server answered, oldest first.
pub fn (mut s Server) requests() []Request {
	mut st := s.state
	st.mu.lock()
	defer {
		st.mu.unlock()
	}
	return st.requests.clone()
}

// queue_url is the URL of a queue on the server.
pub fn (s &Server) queue_url(name string) string {
	return queue_url(s.url, name)
}

fn queue_url(endpoint string, name string) string {
	return '${endpoint}/${account}/${name}'
}

// Failure is SQS's answer to a request it refused.
struct Failure {
	status  int = 400
	code    string
	message string
}

fn (mut s State) serve(mut w httptest.ResponseWriter, r &httptest.Request) {
	target := r.header_value('X-Amz-Target')
	action := target.all_after('AmazonSQS.')
	authorization := r.header_value('Authorization')
	s.mu.lock()
	s.requests << Request{
		action:     action
		credential: authorization.all_after('Credential=').all_before(',')
	}
	s.mu.unlock()
	if r.method != 'POST' || !target.starts_with('AmazonSQS.') {
		answer(mut w, Failure{ code: 'UnsupportedOperation', message: 'the fake answers only the JSON protocol' })
		return
	}
	if !authorization.starts_with('AWS4-HMAC-SHA256 ') || !authorization.contains('/sqs/aws4_request') {
		answer(mut w, Failure{
			status:  403
			code:    'MissingAuthenticationToken'
			message: 'the request is not signed for sqs'
		})
		return
	}
	input := jinja.from_json(r.body.bytestr()) or {
		answer(mut w, Failure{ code: 'InvalidParameterValue', message: 'the body is not JSON' })
		return
	}
	s.mu.lock()
	out := s.act(action, input)
	s.mu.unlock()
	match out {
		Failure {
			answer(mut w, out)
		}
		jinja.Value {
			w.set_header('Content-Type', 'application/x-amz-json-1.0')
			w.write_string(jinja.marshal(out, jinja.MarshalOptions{}) or { '{}' })
		}
	}
}

fn answer(mut w httptest.ResponseWriter, f Failure) {
	w.set_header('Content-Type', 'application/x-amz-json-1.0')
	w.set_header('X-Amzn-Query-Error', 'AWS.SimpleQueueService.${f.code};Sender')
	w.write_header(f.status)
	w.write_string(jinja.marshal(obj({
		'__type':  js('com.amazonaws.sqs#' + f.code)
		'message': js(f.message)
	}), jinja.MarshalOptions{}) or { '{}' })
}

type Outcome = Failure | jinja.Value

fn (mut s State) act(action string, input jinja.Value) Outcome {
	match action {
		'CreateQueue' {
			name := text(item(input, 'QueueName'))
			fifo := text(item(item(input, 'Attributes'), 'FifoQueue')) == 'true'
			if name == '' || fifo != name.ends_with('.fifo') {
				return Failure{
					code:    'InvalidParameterValue'
					message: 'a FIFO queue, and only one, has a name ending in .fifo'
				}
			}
			if name !in s.queues {
				s.queues[name] = &Queue{
					name: name
					fifo: fifo
				}
			}
			return obj({
				'QueueUrl': js(queue_url(s.url, name))
			})
		}
		'GetQueueUrl' {
			name := text(item(input, 'QueueName'))
			if name !in s.queues {
				return missing()
			}
			return obj({
				'QueueUrl': js(queue_url(s.url, name))
			})
		}
		else {}
	}
	mut q := s.queue_of(text(item(input, 'QueueUrl'))) or { return missing() }
	now := time.now()
	match action {
		'SendMessage' {
			sent := s.send(mut q, input, now) or { return err as Failure }
			return sent
		}
		'SendMessageBatch' {
			entries := items(item(input, 'Entries'))
			if entries.len == 0 || entries.len > 10 {
				return Failure{
					code:    'TooManyEntriesInBatchRequest'
					message: 'a batch sends 1 to 10 messages'
				}
			}
			mut total := 0
			for entry in entries {
				total += text(item(entry, 'MessageBody')).len
			}
			if total > max_message {
				return Failure{
					code:    'BatchRequestTooLong'
					message: 'the batch is ${total} bytes'
				}
			}
			mut successful := []jinja.Value{}
			mut failed := []jinja.Value{}
			for entry in entries {
				id := text(item(entry, 'Id'))
				sent := s.send(mut q, entry, now) or {
					f := err as Failure
					failed << obj({
						'Id':          js(id)
						'SenderFault': jinja.from_bool(true)
						'Code':        js(f.code)
						'Message':     js(f.message)
					})
					continue
				}
				successful << obj({
					'Id':               js(id)
					'MessageId':        item(sent, 'MessageId')
					'MD5OfMessageBody': item(sent, 'MD5OfMessageBody')
				})
			}
			return obj({
				'Successful': jinja.from_seq(successful)
				'Failed':     jinja.from_seq(failed)
			})
		}
		'ReceiveMessage' {
			mut max := (item(input, 'MaxNumberOfMessages').as_i64() or { 1 })
			if max < 1 {
				max = 1
			}
			visibility := item(input, 'VisibilityTimeout').as_i64() or { 30 }
			mut busy := map[string]bool{}
			if q.fifo {
				for m in q.messages {
					if m.inflight && m.visible_at > now {
						busy[m.group] = true
					}
				}
			}
			mut out := []jinja.Value{}
			for mut m in q.messages {
				if out.len >= max {
					break
				}
				if m.visible_at > now || (q.fifo && busy[m.group]) {
					continue
				}
				if q.fifo {
					busy[m.group] = true
				}
				m.received++
				m.inflight = true
				m.receipt = s.random_id()
				m.visible_at = now.add(visibility * time.second)
				out << obj({
					'MessageId':        js(m.id)
					'ReceiptHandle':    js(m.receipt)
					'MD5OfBody':        js(md5.hexhash(m.body))
					'Body':             js(m.body)
					'Attributes':       obj({
						'ApproximateReceiveCount': js(m.received.str())
					})
				})
			}
			if out.len == 0 {
				return obj(map[string]jinja.Value{})
			}
			return obj({
				'Messages': jinja.from_seq(out)
			})
		}
		'DeleteMessage' {
			i := q.held(text(item(input, 'ReceiptHandle')), now) or { return err as Failure }
			q.messages.delete(i)
			return obj(map[string]jinja.Value{})
		}
		'ChangeMessageVisibility' {
			i := q.held(text(item(input, 'ReceiptHandle')), now) or { return err as Failure }
			secs := item(input, 'VisibilityTimeout').as_i64() or { 0 }
			if secs < 0 || secs > 12 * 60 * 60 {
				return Failure{
					code:    'InvalidParameterValue'
					message: 'VisibilityTimeout must be 0 to 43200 seconds'
				}
			}
			q.messages[i].visible_at = now.add(secs * time.second)
			if secs == 0 {
				q.messages[i].inflight = false
			}
			return obj(map[string]jinja.Value{})
		}
		'GetQueueAttributes' {
			mut pending, mut delayed, mut hidden := 0, 0, 0
			for m in q.messages {
				if m.visible_at <= now {
					pending++
				} else if m.inflight {
					hidden++
				} else {
					delayed++
				}
			}
			return obj({
				'Attributes': obj({
					'ApproximateNumberOfMessages':           js(pending.str())
					'ApproximateNumberOfMessagesDelayed':    js(delayed.str())
					'ApproximateNumberOfMessagesNotVisible': js(hidden.str())
				})
			})
		}
		'PurgeQueue' {
			q.messages.clear()
			return obj(map[string]jinja.Value{})
		}
		else {
			return Failure{
				code:    'UnsupportedOperation'
				message: 'the fake has no action ${action}'
			}
		}
	}
}

fn missing() Failure {
	return Failure{
		code:    'QueueDoesNotExist'
		message: 'The specified queue does not exist.'
	}
}

fn (s &State) queue_of(url string) ?&Queue {
	prefix := '${s.url}/${account}/'
	if !url.starts_with(prefix) {
		return none
	}
	return s.queues[url[prefix.len..]] or { return none }
}

fn (mut s State) send(mut q Queue, input jinja.Value, now time.Time) !jinja.Value {
	body := text(item(input, 'MessageBody'))
	if body == '' || body.len > max_message {
		return Failure{
			code:    'InvalidParameterValue'
			message: 'the message body must be 1 byte to 1 MiB long'
		}
	}
	delay := item(input, 'DelaySeconds').as_i64() or { 0 }
	if delay < 0 || delay > 900 {
		return Failure{
			code:    'InvalidParameterValue'
			message: 'DelaySeconds must be 0 to 900'
		}
	}
	group := text(item(input, 'MessageGroupId'))
	dedup := text(item(input, 'MessageDeduplicationId'))
	if q.fifo {
		if group == '' {
			return Failure{
				code:    'MissingParameter'
				message: 'a FIFO queue needs MessageGroupId'
			}
		}
		if dedup == '' {
			return Failure{
				code:    'InvalidParameterValue'
				message: 'the queue has no content-based deduplication: set MessageDeduplicationId'
			}
		}
		if delay > 0 {
			return Failure{
				code:    'InvalidParameterValue'
				message: "a FIFO queue's messages can't be delayed one by one"
			}
		}
	}
	s.ids++
	id := 'm-${s.ids}'
	sent := obj({
		'MessageId':        js(id)
		'MD5OfMessageBody': js(md5.hexhash(body))
	})
	if q.fifo {
		if at := q.dedups[dedup] {
			if now - at < dedup_window {
				return sent
			}
		}
		q.dedups[dedup] = now
	}
	q.messages << &Message{
		id:         id
		body:       body
		group:      group
		visible_at: now.add(delay * time.second)
	}
	return sent
}

// held is the index of the message a receipt holds: the receipt of its
// latest receive, while the message is in flight.
fn (q &Queue) held(receipt string, now time.Time) !int {
	for i, m in q.messages {
		if m.receipt == receipt && receipt != '' {
			if !m.inflight {
				return Failure{
					code:    'MessageNotInflight'
					message: 'the message is not in flight'
				}
			}
			return i
		}
	}
	return Failure{
		code:    'ReceiptHandleIsInvalid'
		message: 'The input receipt handle "${receipt}" is not a valid receipt handle.'
	}
}

fn (mut s State) random_id() string {
	bytes := rand.bytes(16) or { []u8{len: 16} }
	return bytes.hex()
}

fn (f Failure) msg() string {
	return '${f.code}: ${f.message}'
}

fn (f Failure) code() int {
	return f.status
}

fn js(value string) jinja.Value {
	return jinja.from_str(value)
}

fn obj(fields map[string]jinja.Value) jinja.Value {
	mut m := jinja.new_value_map()
	for key, value in fields {
		m.insert(js(key), value)
	}
	return jinja.from_map(m)
}

fn item(v jinja.Value, key string) jinja.Value {
	if v.kind() != .map {
		return jinja.none_value
	}
	return v.get_item(js(key)) or { jinja.none_value }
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
