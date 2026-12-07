module web

import context
import strings
import sync
import time
import laravel.jinja
import laravel.jsontext
import laravel.mime

// StreamSink is where a streamed body goes as it is written: the server's
// connection, or a test client's buffer.
pub interface StreamSink {
	// hung_up reports a client that has left, without writing to it.
	hung_up() bool
	// stopping reports a server that has begun shutting down.
	stopping() bool
mut:
	// send passes data on to the client, and reports false once the
	// client is no longer receiving it.
	send(data []u8) bool
}

// StreamProducer makes a streamed body as it is sent, with the request
// the response was finished with.
type StreamProducer = fn (mut w StreamWriter, mut r Request) !

// Streamed is a body that is made as it is sent.
struct Streamed {
	produce StreamProducer @[required]
	// length is the body's length when it is known, as a file's is, so it
	// is sent with Content-Length; -1 sends it in chunks.
	length i64 = -1
	// events marks an event stream, which a server that stops cancels.
	events bool
	// prepare settles the response once the middleware has seen it, as a
	// file response answers range and conditional headers.
	prepare StreamPrepare = unsafe { nil }
}

// StreamPrepare settles a streamed response once the middleware has seen
// it.
type StreamPrepare = fn (mut r Request, mut res Response)

// ClientGone is the error of a write to a client that is no longer
// receiving the response. Returning it stops a stream cleanly.
pub struct ClientGone {
	Error
}

pub fn (e ClientGone) msg() string {
	return 'web: the client is no longer receiving the response'
}

// StreamAborted is the error of a streamed body that failed part way. Its
// status has gone out, so it can't become an error page: the failure is
// reported, and the connection is cut so the client knows the body is
// short.
pub struct StreamAborted {
	Error
pub:
	cause IError
}

pub fn (e StreamAborted) msg() string {
	return 'web: the streamed body failed part way: ${e.cause.msg()}'
}

pub fn (e StreamAborted) unwrap() IError {
	return e.cause
}

// StreamWriter is where a streamed response writes its body. Each write
// goes to the client at once. Copies of it write to the same stream.
pub struct StreamWriter {
mut:
	state &WriterState = unsafe { nil }
}

@[heap]
struct WriterState {
mut:
	mu    &sync.Mutex = sync.new_mutex()
	sink  StreamSink
	wrote time.Time
	gone  bool
}

// write sends buf to the client. It fails with ClientGone once the client
// has left.
pub fn (w StreamWriter) write(buf []u8) !int {
	mut s := w.state
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	if s.gone || !s.sink.send(buf) {
		s.gone = true
		return ClientGone{}
	}
	s.wrote = time.now()
	return buf.len
}

// write_string sends text to the client, as write does.
pub fn (w StreamWriter) write_string(text string) !int {
	return w.write(text.bytes())
}

// quiet reports whether nothing was written for every.
fn (w StreamWriter) quiet(every time.Duration) bool {
	mut s := w.state
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	return time.since(s.wrote) >= every
}

// stream returns a response whose body produce writes after the handler
// returns, each write sent to the client at once:
//
//	return web.stream(fn [steps] (mut w web.StreamWriter) ! {
//		for step in steps {
//			w.write_string(step + '\n')!
//		}
//	})
//
// Writes fail once the client leaves, so returning the write's error
// stops the stream cleanly. Any other error is reported and cuts the
// connection, so the client knows the body is short.
//
// The type is text/plain; charset=utf-8 unless the response sets one. The
// session is saved before the body is sent, so change it in the handler,
// not in produce.
pub fn stream(produce fn (mut w StreamWriter) !) Response {
	return streamed('text/plain; charset=utf-8', fn [produce] (mut w StreamWriter, mut _ Request) ! {
		produce(mut w)!
	}, false)
}

// streamed returns a response whose body produce makes as it is sent. It
// tells proxies such as nginx to pass each chunk on as it comes.
fn streamed(content_type string, produce StreamProducer, events bool) Response {
	mut res := Response{
		stream: &Streamed{
			produce: produce
			events:  events
		}
	}
	res.header.set_custom('Content-Type', content_type) or {}
	res.header.set_custom('X-Accel-Buffering', 'no') or {}
	return res
}

// is_stream reports whether the response's body is made as it is sent,
// with send_stream.
pub fn (res Response) is_stream() bool {
	if _ := res.stream {
		return true
	}
	return false
}

// stream_length is a streamed body's length when it is known, as a file's
// is, and -1 otherwise.
pub fn (res Response) stream_length() i64 {
	s := res.stream or { return -1 }
	return s.length
}

// send_stream makes a streamed response's body and sends it to sink, with
// the request the response was finished with, whose context is canceled
// once the client leaves. A body that fails part way is reported, and the
// failure is returned as a StreamAborted for the server to cut the
// connection; a client that left is no failure.
pub fn (res Response) send_stream(mut r Request, mut sink StreamSink) ! {
	s := res.stream or { return }
	mut parent := r.ctx
	ctx, cancel_child := context.with_cancel(mut parent)
	// A handler under a route's timeout holds a copy of the request with
	// the timeout's context, which the client leaving ends too, as a
	// child context's would end in the Go port.
	cancel := context.CancelFn(fn [cancel_child, parent] () {
		cancel_child()
		end_timed(parent)
	})
	r.ctx = ctx
	defer {
		cancel()
	}
	w := StreamWriter{
		state: &WriterState{
			sink: sink
		}
	}
	// A producer that waits for its next item can't see the client leave,
	// or an event stream's server stop, so both cancel the request.
	done := chan bool{cap: 1}
	watcher := spawn watch_stream(sink, s.events, done, cancel)
	mut out := StreamOutcome{}
	run_stream(s.produce, w, mut r, mut out)
	done <- true
	watcher.wait()
	if cause := out.panicked {
		return StreamAborted{
			cause: cause
		}
	}
	err := out.err or { return }
	if client_left(err) || !(r.err() is none) {
		return
	}
	report_request(r, err)
	return StreamAborted{
		cause: err
	}
}

struct StreamOutcome {
mut:
	err      ?IError
	panicked ?IError
}

// run_stream runs a producer. recover() only works directly in a defer
// block, so the outcome is written through the mut parameter. A panic is
// reported as the kernel reports one.
fn run_stream(produce StreamProducer, w StreamWriter, mut r Request, mut out StreamOutcome) {
	defer {
		if msg := recover() {
			err := PanicError{
				message: msg
			}
			report_request(r, err)
			out.panicked = IError(err)
		}
	}
	mut writer := w
	produce(mut writer, mut r) or { out.err = err }
}

// watch_stream cancels the request once the client hangs up or, for an
// event stream, the server begins stopping, until done.
fn watch_stream(sink StreamSink, events bool, done chan bool, cancel context.CancelFn) {
	for {
		select {
			_ := <-done {
				return
			}
			20 * time.millisecond {
				if sink.hung_up() || (events && sink.stopping()) {
					cancel()
					_ := <-done
					return
				}
			}
		}
	}
}

interface StreamUnwrapper {
	unwrap() IError
}

// client_left reports whether err, or an error it wraps, is ClientGone.
fn client_left(err IError) bool {
	mut current := err
	for _ in 0 .. 32 {
		next := current
		if next is ClientGone {
			return true
		}
		if next is StreamUnwrapper {
			current = next.unwrap()
			continue
		}
		return false
	}
	return false
}

// JsonStream is a streamed JSON array, as stream_json makes, optionally
// under a key of an object. items calls send with each item, and sending
// fails once the client leaves; an error from items is reported and cuts
// the connection:
//
//	return web.JsonStream[User]{
//		key:   'users'
//		items: fn [r] (send fn (User) !) ! {
//			for user in model.query[User]().lazy_by_id(r, 500) { ... send(user)! }
//		}
//	}.response()
pub struct JsonStream[T] {
pub:
	// items sends the array's items after the handler returns.
	items fn (fn (T) !) ! @[required]
	// key wraps the array in an object under this key, such as
	// {"users":[...]}. When empty, the array is the whole body.
	key string
}

// stream_json streams a JSON array an item at a time, so a large result
// needn't fit in memory. To put the array under a key, use JsonStream.
pub fn stream_json[T](items fn (fn (T) !) !) Response {
	return JsonStream[T]{
		items: items
	}.response()
}

@[heap]
struct JsonArrayState {
mut:
	w         StreamWriter
	separator string
}

// response builds the streamed JSON response.
pub fn (s JsonStream[T]) response() Response {
	mut open, mut end := '[', ']'
	if s.key != '' {
		key := jsontext.encode(s.key) or {
			return fail(error("web: encoding a JSON stream's key: ${err.msg()}"))
		}
		open, end = '{' + key + ':[', ']}'
	}
	items := s.items
	res := stream(fn [items, open, end] [T](mut w StreamWriter) ! {
		w.write_string(open)!
		mut state := &JsonArrayState{
			w: w
		}
		items(fn [mut state] [T](item T) ! {
			encoded := jsontext.encode(item) or {
				return error("web: encoding a JSON stream's item: ${err.msg()}")
			}
			state.w.write_string(state.separator + encoded)!
			state.separator = ','
		})!
		w.write_string(end)!
	})
	return res.with_header('Content-Type', 'application/json')
}

// Event is one server-sent event.
pub struct Event {
pub:
	// name is the event's type; update when empty.
	name string
	// data is the event's payload: text as it is, a Partial rendered as
	// HTML with the request's view helpers, or JSON, as event_data makes.
	data EventData
	// id is the event's id, which browsers send back in Last-Event-ID
	// when they reconnect.
	id string
}

// EventData is an event's payload.
pub type EventData = EventJson | Partial | []u8 | string

// EventJson is an event's payload as JSON, as event_data encodes it.
pub struct EventJson {
pub:
	text string
	err  ?IError
}

// event_data makes an event's payload of a value: text as it is, a
// Partial as a view, and any other value as JSON.
pub fn event_data[T](value T) EventData {
	$if T is string {
		return EventData(value)
	} $else $if T is []u8 {
		return EventData(value)
	} $else $if T is Partial {
		return EventData(value)
	} $else $if T is EventData {
		return value
	} $else {
		text := jsontext.encode(value) or { return EventData(EventJson{
			err: err
		}) }
		return EventData(EventJson{
			text: text
		})
	}
}

// event makes an event named name with value as its data, as event_data
// reads it: web.event('task-added', task).
pub fn event[T](name string, value T) Event {
	return Event{
		name: name
		data: event_data(value)
	}
}

// Partial is a view to render as an event's HTML, with the request's
// view helpers, as partial makes it.
pub struct Partial {
pub:
	view string
	data jinja.Value
}

// partial makes a Partial of a view and its data.
pub fn partial[T](view string, data T) Partial {
	return Partial{
		view: view
		data: jinja.to_value(data)
	}
}

// EventStream is a server-sent events response. events and stream_events
// make one with the default keep-alive and end event.
pub struct EventStream {
pub:
	// events yields the events after the handler returns, and stops when
	// yield returns false: the client left, or the server is stopping.
	// Producers that wait should also stop when the request's context is
	// canceled.
	events ?fn (fn (Event) bool)
	// stream sends the events by calling send, which fails once the client
	// leaves, and is used instead of events when set. An error other than
	// a client that left is reported and ends the stream without the end
	// event.
	stream ?fn (fn (Event) !) !
	// keep_alive is how often a comment is sent while the stream is
	// quiet, so proxies keep it open; 15 seconds when zero.
	keep_alive time.Duration
	// end is the last event sent when the stream finishes without an
	// error. Without one, an update event with the data </stream> is sent,
	// unless without_end_event is set.
	end               ?Event
	without_end_event bool
}

// events returns a server-sent events response, for a browser's
// EventSource:
//
//	return web.events(fn [tasks] (yield fn (web.Event) bool) {
//		for task in tasks {
//			if !yield(web.event('task-added', task)) {
//				return
//			}
//		}
//	})
//
// It ends when produce returns, the client leaves, or the server begins
// shutting down. When producing can fail, use stream_events.
pub fn events(produce fn (fn (Event) bool)) Response {
	return EventStream{
		events: produce
	}.response()
}

// stream_events returns a server-sent events response produced by a
// function that calls send for each event and may fail:
//
//	return web.stream_events(fn (send fn (web.Event) !) ! {
//		send(web.Event{ data: 'first' })!
//	})
//
// send fails once the client leaves, so returning its error stops the
// stream cleanly. Any other error is reported and ends the stream without
// the final </stream> event.
pub fn stream_events(produce fn (fn (Event) !) !) Response {
	return EventStream{
		stream: produce
	}.response()
}

// response builds the server-sent events response.
pub fn (s EventStream) response() Response {
	res := streamed('text/event-stream', fn [s] (mut w StreamWriter, mut r Request) ! {
		s.send(w, mut r)!
	}, true)
	return res.with_header('Cache-Control', 'no-cache')
}

@[heap]
struct EventSender {
mut:
	w   StreamWriter
	r   &Request
	err ?IError
}

fn (mut sender EventSender) send(event Event) ! {
	mut r := sender.r
	if !(r.err() is none) {
		return ClientGone{}
	}
	write_event(sender.w, mut r, event)!
}

fn (s EventStream) send(w StreamWriter, mut r Request) ! {
	done := chan bool{cap: 1}
	every := if s.keep_alive > 0 { s.keep_alive } else { 15 * time.second }
	keeper := spawn keep_alive(w, every, done)
	defer {
		done <- true
		keeper.wait()
	}
	mut sender := &EventSender{
		w: w
		r: unsafe { &r }
	}
	if produce := s.stream {
		produce(fn [mut sender] (event Event) ! {
			sender.send(event)!
		})!
	} else if produce := s.events {
		produce(fn [mut sender] (event Event) bool {
			sender.send(event) or {
				sender.err = err
				return false
			}
			return true
		})
		if err := sender.err {
			return err
		}
	}
	if !(r.err() is none) || s.without_end_event {
		return
	}
	if end := s.end {
		write_event(w, mut r, end)!
		return
	}
	write_event(w, mut r, Event{
		data: '</stream>'
	})!
}

// keep_alive sends a comment whenever the stream has been quiet for every,
// until done.
fn keep_alive(w StreamWriter, every time.Duration, done chan bool) {
	for {
		select {
			_ := <-done {
				return
			}
			every {
				if w.quiet(every) {
					w.write_string(':\n\n') or {
						_ := <-done
						return
					}
				}
			}
		}
	}
}

// write_event sends one event. An event that can't be encoded is
// reported and skipped, so one bad event doesn't end the stream.
fn write_event(w StreamWriter, mut r Request, event Event) ! {
	text := event.encode(mut r) or {
		report(r, err)
		return
	}
	w.write_string(text)!
}

fn (e Event) encode(mut r Request) !string {
	name := if e.name == '' { 'update' } else { e.name }
	for field, value in {
		'name': name
		'ID':   e.id
	} {
		if value.contains_any('\r\n\x00') {
			return error("web: an event's ${field} can't contain line breaks: ${mime.go_quote(value)}")
		}
	}
	data := match e.data {
		string {
			e.data
		}
		[]u8 {
			e.data.bytestr()
		}
		Partial {
			r.render_view_with(e.data.view, e.data.data, map[string]string{}) or {
				return error("web: rendering an event's view: ${err.msg()}")
			}
		}
		EventJson {
			if err := e.data.err {
				return error("web: encoding an event's data: ${err.msg()}")
			}
			e.data.text
		}
	}
	mut text := strings.new_builder(data.len + name.len + 32)
	text.write_string('event: ${name}\n')
	// Browsers drop an event without data, so an empty one still gets a
	// data line.
	for line in data.replace('\r\n', '\n').replace('\r', '\n').split('\n') {
		text.write_string('data: ${line}\n')
	}
	if e.id != '' {
		text.write_string('id: ${e.id}\n')
	}
	text.write_u8(`\n`)
	return text.str()
}

// end_timed ends a route timeout's context, once its stream ends.
fn end_timed(ctx context.Context) {
	found := ctx.value(timed_key) or { return }
	if found is &TimedRef {
		mut t := found.ctx
		t.cancel(error('context canceled'))
	}
}
