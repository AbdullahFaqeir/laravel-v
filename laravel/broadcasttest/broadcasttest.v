// Module broadcasttest replaces an application's broadcaster with a Fake
// that records broadcasts in place of publishing or queueing them, after
// the Go port's broadcasttest:
//
//	fn test_shipping_an_order_broadcasts_it() {
//		client := laraveltest.new(bootstrap.options())
//		broadcasts := broadcasttest.new(client.context())
//
//		client.post('/orders/42/ship', {}).assert_ok()
//
//		broadcasts.assert_broadcasted_matching(fn (e OrderShipped, b broadcasttest.Broadcast) bool {
//			return b.payload().get_attr('tracking_number') or { jinja.none_value }.as_str() or { '' } == 'TRACK-123'
//		})
//	}
//
// A failed assertion panics with its message, which fails the test, or
// calls the function report_to gave.
module broadcasttest

import context
import sync
import laravel.broadcast

// Fake is a broadcast connection that records each broadcast in place of
// queueing or publishing it. new makes and installs one. It may be used
// from several threads.
@[heap]
pub struct Fake {
mut:
	mu         &sync.Mutex = sync.new_mutex()
	broadcasts []Broadcast
	report     fn (message string) = unsafe { nil }
}

// Broadcast is a message a Fake recorded.
pub struct Broadcast {
	broadcast.QueuedMessage
pub:
	// queued tells whether the broadcaster would have queued a job to
	// publish the message, in place of publishing it at once. Then
	// queue_connection and queue name the queue.
	queued bool
}

// new installs a fake on the application ctx carries, such as a test
// client's context, and returns it. It panics when ctx carries no
// application, or the application has a broadcast fake already.
pub fn new(ctx context.Context) &Fake {
	b := broadcast.broadcaster_of(ctx) or {
		panic('broadcasttest: new needs the context of an application, such as client.context()')
	}
	mut f := &Fake{}
	if !b.fake(broadcast.Connection(f)) {
		panic('broadcasttest: the application already has a broadcast fake; keep the fake that new returned the first time, and assert on it')
	}
	return f
}

// publish records a message that would have been published at once.
pub fn (mut f Fake) publish(_ context.Context, message broadcast.Message) ! {
	f.record(Broadcast{
		QueuedMessage: broadcast.QueuedMessage{
			Message: message
		}
	})
}

// record_queued records a message that would have been queued. Inside a
// database transaction, the broadcaster records it once the transaction
// commits.
pub fn (mut f Fake) record_queued(_ context.Context, message broadcast.QueuedMessage) ! {
	f.record(Broadcast{
		QueuedMessage: message
		queued:        true
	})
}

fn (mut f Fake) record(b Broadcast) {
	f.mu.lock()
	f.broadcasts << b
	f.mu.unlock()
}

// report_to makes failed assertions call report with their message, in
// place of panicking.
pub fn (mut f Fake) report_to(report fn (message string)) {
	f.report = report
}

// broadcasts returns every recorded broadcast, oldest first.
pub fn (f &Fake) broadcasts() []Broadcast {
	mut m := f.mu
	m.lock()
	defer {
		m.unlock()
	}
	return f.broadcasts.clone()
}

// broadcasted returns the recorded broadcasts of events of type E, oldest
// first.
pub fn (f &Fake) broadcasted[E]() []Broadcast {
	name := typeof[E]().name
	return f.broadcasts().filter(it.event_type == name)
}

// named returns the recorded broadcasts with the event name subscribers
// listen for, oldest first: events' and messages from send.
pub fn (f &Fake) named(name string) []Broadcast {
	return f.broadcasts().filter(it.name == name)
}

// event returns the event a broadcast of an E carries.
pub fn event[E](b Broadcast) E {
	if b.event_type != typeof[E]().name || isnil(b.event) {
		panic('broadcasttest: the broadcast ${b.name} carries no ${typeof[E]().name}')
	}
	return unsafe { *(&E(b.event)) }
}

// assert_broadcasted fails unless an event of type E was broadcast.
pub fn (f &Fake) assert_broadcasted[E]() {
	if f.broadcasted[E]().len == 0 {
		f.fail("${typeof[E]().name} wasn't broadcast; the broadcasts were: ${f.recorded()}")
	}
}

// assert_broadcasted_matching fails unless a broadcast of an event of
// type E matches. matches gets the event and its Broadcast, with its
// channels and payload:
//
//	broadcasts.assert_broadcasted_matching(fn (e OrderShipped, b broadcasttest.Broadcast) bool {
//		return e.order_id == 42 && b.queued && b.queue == 'broadcasts'
//	})
pub fn (f &Fake) assert_broadcasted_matching[E](matches fn (e E, b Broadcast) bool) {
	broadcasts := f.broadcasted[E]()
	if broadcasts.len == 0 {
		f.fail("${typeof[E]().name} wasn't broadcast; the broadcasts were: ${f.recorded()}")
		return
	}
	for b in broadcasts {
		if matches(event[E](b), b) {
			return
		}
	}
	f.fail('no broadcast of ${typeof[E]().name} matches; its payloads were: ${listed(broadcasts.map(it.data))}')
}

// assert_broadcasted_times fails unless events of type E were broadcast
// exactly times times.
pub fn (f &Fake) assert_broadcasted_times[E](times int) {
	count := f.broadcasted[E]().len
	if count != times {
		f.fail('${typeof[E]().name} was broadcast ${count} times, not ${times}; the broadcasts were: ${f.recorded()}')
	}
}

// assert_not_broadcasted fails when an event of type E was broadcast.
pub fn (f &Fake) assert_not_broadcasted[E]() {
	count := f.broadcasted[E]().len
	if count > 0 {
		f.fail('${typeof[E]().name} was broadcast ${count} times; the broadcasts were: ${f.recorded()}')
	}
}

// assert_nothing_broadcasted fails when any event or message was
// broadcast.
pub fn (f &Fake) assert_nothing_broadcasted() {
	if f.broadcasts().len > 0 {
		f.fail('nothing should have been broadcast, but these were: ${f.recorded()}')
	}
}

fn (f &Fake) fail(message string) {
	if f.report != unsafe { nil } {
		f.report('broadcasttest: ' + message)
		return
	}
	panic('broadcasttest: ' + message)
}

fn (f &Fake) recorded() string {
	mut lines := []string{}
	for item in f.broadcasts() {
		mut channels := []string{}
		for channel in item.channels {
			channels << channel.str()
		}
		lines << '${item.name} on ${channels.join(', ')}'
	}
	return listed(lines)
}

fn listed(lines []string) string {
	if lines.len == 0 {
		return 'none'
	}
	return '\n\t' + lines.join('\n\t')
}
