// Module eventtest replaces an application's event listeners with a Fake
// that records the events it dispatches, after the Go port's eventtest:
//
//	fn test_placing_an_order() {
//		client := laraveltest.new(bootstrap.options())
//		dispatched := eventtest.new(client.context())
//
//		client.post('/orders', {'total': '2500'}).assert_redirect('/orders')
//
//		dispatched.assert_dispatched_matching(fn (e events.OrderPlaced) bool {
//			return e.total == 2500
//		})
//	}
//
// A failed assertion panics with its message, which fails the test.
module eventtest

import context
import sync
import laravel.event

// Fake records the events an application dispatches in place of running
// their listeners. new makes and installs one.
@[heap]
pub struct Fake {
	only   []string
	except []string
mut:
	mu     &sync.Mutex = sync.new_mutex()
	events []Recorded
}

struct Recorded {
	name  string
	event voidptr
}

// Options say which event types a fake records, by their names: see
// name_of.
@[params]
pub struct Options {
pub:
	// only records just these types of events; the others run their
	// listeners.
	only []string
	// except leaves these types of events to their listeners, and records
	// the rest.
	except []string
}

// name_of names an event type for Options:
//
//	eventtest.new(ctx, only: [eventtest.name_of[OrderPlaced]()])
pub fn name_of[E]() string {
	return typeof[E]().name
}

// new installs a fake on the application that ctx carries, such as a test
// client's context, and returns it. It records model events such as
// model.Created too. Inside a database transaction, the fake records an
// event once the transaction commits, and never when it rolls back.
//
// new panics when ctx carries no application, or the application has a
// fake already.
pub fn new(ctx context.Context, opts Options) &Fake {
	mut d := event.dispatcher_of(ctx) or {
		panic('eventtest: new needs the context of an application, such as client.context()')
	}
	f := &Fake{
		only:   opts.only.clone()
		except: opts.except.clone()
	}
	if !d.fake(event.Fake(f)) {
		panic('eventtest: the application already has an event fake; keep the fake that new returned the first time, and assert on it')
	}
	return f
}

// records reports whether the fake records events of the type named, as
// its options say.
pub fn (f &Fake) records(name string) bool {
	return (f.only.len == 0 || name in f.only) && name !in f.except
}

// record keeps a dispatched event.
pub fn (mut f Fake) record(name string, e voidptr) {
	f.mu.@lock()
	f.events << Recorded{
		name:  name
		event: e
	}
	f.mu.unlock()
}

fn (f &Fake) recorded() []Recorded {
	mut m := f.mu
	m.@lock()
	defer {
		m.unlock()
	}
	return f.events.clone()
}

// dispatched returns the recorded events of type E, in the order they
// were dispatched.
pub fn (f &Fake) dispatched[E]() []E {
	name := typeof[E]().name
	mut out := []E{}
	for r in f.recorded() {
		if r.name == name {
			out << unsafe { *(&E(r.event)) }
		}
	}
	return out
}

// assert_dispatched fails unless an event of type E was dispatched.
pub fn (f &Fake) assert_dispatched[E]() {
	if f.dispatched[E]().len == 0 {
		panic("eventtest: expected a ${typeof[E]().name} to be dispatched, but it wasn't. Dispatched: ${f.names()}")
	}
}

// assert_dispatched_matching fails unless a dispatched event of type E
// matches:
//
//	dispatched.assert_dispatched_matching(fn (e OrderPlaced) bool { return e.total == 2500 })
pub fn (f &Fake) assert_dispatched_matching[E](match fn (E) bool) {
	events := f.dispatched[E]()
	if events.any(match(it)) {
		return
	}
	if events.len > 0 {
		panic("eventtest: expected a ${typeof[E]().name} that matches, but none of the ${events.len} dispatched matches")
	}
	panic("eventtest: expected a ${typeof[E]().name} to be dispatched, but it wasn't. Dispatched: ${f.names()}")
}

// assert_dispatched_times fails unless events of type E were dispatched
// exactly times times.
pub fn (f &Fake) assert_dispatched_times[E](times int) {
	n := f.dispatched[E]().len
	if n != times {
		panic('eventtest: expected ${typeof[E]().name} to be dispatched ${times} times, but it was dispatched ${n}')
	}
}

// assert_not_dispatched fails when an event of type E was dispatched.
pub fn (f &Fake) assert_not_dispatched[E]() {
	n := f.dispatched[E]().len
	if n > 0 {
		panic('eventtest: expected no ${typeof[E]().name} to be dispatched, but ${n} were')
	}
}

// assert_not_dispatched_matching fails when a dispatched event of type E
// matches.
pub fn (f &Fake) assert_not_dispatched_matching[E](match fn (E) bool) {
	n := f.dispatched[E]().filter(match(it)).len
	if n > 0 {
		panic('eventtest: expected no ${typeof[E]().name} to be dispatched, but ${n} were')
	}
}

// assert_nothing_dispatched fails when the fake recorded any event.
pub fn (f &Fake) assert_nothing_dispatched() {
	if f.recorded().len > 0 {
		panic('eventtest: expected no events to be dispatched. Dispatched: ${f.names()}')
	}
}

fn (f &Fake) names() string {
	events := f.recorded()
	if events.len == 0 {
		return 'nothing'
	}
	return '[' + events.map(it.name).join(' ') + ']'
}
