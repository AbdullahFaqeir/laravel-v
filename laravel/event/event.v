// Module event dispatches application events to the listeners registered
// for them, after the Go port's event package.
//
// An event is a value of any type, such as an OrderPlaced struct, and a
// Listener, made with listen or listen_at_dispatch, handles one type of
// event:
//
//	events := event.new([
//		event.listen(fn (ctx context.Context, e OrderPlaced) ! {
//			// email the receipt
//		}),
//	])
//	events.dispatch(ctx, OrderPlaced{order_id: 42})!
//
// An application registers its listeners in its options' listeners, and
// event.dispatch(ctx, e) delivers an event to the listeners of the
// application that ctx carries. Inside a database transaction, a listener
// made with listen waits until the outermost transaction commits.
//
// The Go port also lets a listener take an interface type and receive
// every event that implements it. V decides that at compile time, so here
// a listener receives events of exactly its type. The one listener of an
// interface type is the application's broadcaster: in a dispatcher made
// broadcasting, each broadcast.Event broadcasts before its listeners run.
module event

import context
import sync
import laravel.broadcast
import laravel.db

// Listener handles dispatched events of one type. Make one with listen or
// listen_at_dispatch.
pub struct Listener {
	// name is the name of the event type it handles.
	name string
	// handle runs the listener on an event, given by its address.
	handle            fn (ctx context.Context, event voidptr) ! = unsafe { nil }
	at_dispatch       bool
	continue_on_error bool
}

// listen returns a listener that calls handle for each dispatched event of
// type E. When the event is dispatched inside a database transaction,
// handle waits until the outermost transaction commits, and then runs with
// a context outside the transaction.
pub fn listen[E](handle fn (ctx context.Context, event E) !) Listener {
	return Listener{
		name:   typeof[E]().name
		handle: fn [handle] [E](ctx context.Context, event voidptr) ! {
			handle(ctx, unsafe { *(&E(event)) })!
		}
	}
}

// listen_at_dispatch returns a listener that calls handle as soon as an
// event of type E is dispatched, with the dispatch's context rather than
// after a transaction commits. Inside a transaction, its writes through
// ctx join the transaction, and an error it returns fails the dispatch,
// so returning that error from the transaction's work rolls it back.
pub fn listen_at_dispatch[E](handle fn (ctx context.Context, event E) !) Listener {
	return Listener{
		...listen(handle)
		at_dispatch: true
	}
}

// continue_on_error returns a copy of the listener whose error doesn't
// stop the listeners after it: dispatch runs them, and returns its error
// with theirs.
pub fn (l Listener) continue_on_error() Listener {
	return Listener{
		...l
		continue_on_error: true
	}
}

// AtDispatch is an event that runs all of its listeners when it is
// dispatched, even inside a transaction, when at_dispatch returns true;
// a fake records it at once too:
//
//	fn (e OrderPlaced) at_dispatch() bool { return true }
pub interface AtDispatch {
	at_dispatch() bool
}

// Fake records dispatched events in tests in place of running their
// listeners. eventtest.new installs one.
pub interface Fake {
	// records reports whether the fake takes events of the type named.
	// Events it doesn't take run their listeners.
	records(name string) bool
mut:
	// record keeps a dispatched event, given by its type's name and the
	// address of a copy that stays valid.
	record(name string, event voidptr)
}

// Dispatcher delivers dispatched events to their listeners.
@[heap]
pub struct Dispatcher {
	all []Listener
mut:
	// broadcasts is true when each broadcast.Event broadcasts first.
	broadcasts bool
	mu         &sync.RwMutex = sync.new_rwmutex()
	by_type map[string][]Listener
	fake    ?Fake
}

// new returns a dispatcher with listeners, which run in their order.
pub fn new(all []Listener) &Dispatcher {
	return &Dispatcher{
		all: all.clone()
	}
}

// broadcasting makes each dispatched broadcast.Event broadcast through
// the broadcaster of the application ctx carries, before the event's
// listeners run, as the Go port's application listens with its
// broadcaster first. The broadcast waits for a transaction as other
// listeners do, and its error doesn't stop the listeners: a WebSocket
// push is secondary to an email or a database write. laravel.new makes
// the application's dispatcher broadcasting.
pub fn (mut d Dispatcher) broadcasting() {
	d.broadcasts = true
}

// fake makes f record the events it takes in place of their listeners.
// It returns false, and changes nothing, when a fake is already there.
pub fn (mut d Dispatcher) fake(f Fake) bool {
	d.mu.@lock()
	defer {
		d.mu.unlock()
	}
	if _ := d.fake {
		return false
	}
	d.fake = f
	return true
}

// unfake removes the dispatcher's fake.
pub fn (mut d Dispatcher) unfake() {
	d.mu.@lock()
	d.fake = none
	d.mu.unlock()
}

const dispatcher_key = 'laravel.event.dispatcher'
const muted_key = 'laravel.event.muted'

// with_dispatcher returns a copy of ctx whose events go to d. An
// application's contexts carry its dispatcher already.
pub fn with_dispatcher(ctx context.Context, d &Dispatcher) context.Context {
	return context.with_value(ctx, dispatcher_key, context.Any(d))
}

// dispatcher_of returns the dispatcher that ctx carries, if any.
pub fn dispatcher_of(ctx context.Context) ?&Dispatcher {
	v := ctx.value(dispatcher_key) or { return none }
	if v is &Dispatcher {
		return v
	}
	return none
}

// dispatch delivers an event to the listeners of the dispatcher that ctx
// carries, as Dispatcher.dispatch does, for code below a handler that has
// a context:
//
//	db.transaction(ctx, fn [order] (ctx context.Context) ! {
//		model.create(ctx, mut order)!
//		event.dispatch(ctx, OrderPlaced{order_id: order.id})!
//	})!
//
// dispatch fails when ctx carries no dispatcher, such as
// context.background().
pub fn dispatch[E](ctx context.Context, e E) ! {
	if is_muted(ctx) {
		return
	}
	mut d := dispatcher_of(ctx) or {
		return error('event: dispatch needs the context of an application, or one from event.with_dispatcher, to find the listeners of ${typeof[E]().name}')
	}
	d.dispatch(ctx, e)!
}

// muted returns a copy of ctx whose dispatched events reach no listener
// and no fake, for bulk writes that shouldn't send email, such as a
// seeder's:
//
//	model.create(event.muted(ctx), mut user)!
pub fn muted(ctx context.Context) context.Context {
	return context.with_value(ctx, muted_key, context.Any(true))
}

fn is_muted(ctx context.Context) bool {
	if _ := ctx.value(muted_key) {
		return true
	}
	return false
}

// dispatch runs each listener of the event's type in their order, with
// ctx. A listener's error stops the ones after it, unless it was made to
// continue_on_error: then the rest run and dispatch returns every error.
//
// Inside a database transaction, the listeners made with
// listen_at_dispatch run at once, in the transaction, and the others wait
// until the outermost transaction commits (db.after_commit). A rollback
// drops them. When one that waited fails, the committed data stays and the
// transaction reports its error.
pub fn (mut d Dispatcher) dispatch[E](ctx context.Context, e E) ! {
	if is_muted(ctx) {
		return
	}
	name := typeof[E]().name
	mut now := !db.in_transaction(ctx)
	$if E is AtDispatch {
		if e.at_dispatch() {
			now = true
		}
	}
	// The event is copied to the heap, so a listener that waits for the
	// commit, and a fake, keep it.
	held := []E{len: 1, init: e}
	event := voidptr(&held[0])
	d.mu.rlock()
	mut fake := d.fake
	d.mu.runlock()
	if mut f := fake {
		if f.records(name) {
			if now {
				f.record(name, event)
				return
			}
			db.after_commit(ctx, fn [mut f, name, held] (_ context.Context) ! {
				f.record(name, voidptr(&held[0]))
			})!
			return
		}
	}
	listeners := d.listeners_of[E](name)
	if now {
		run(ctx, listeners, event)!
		return
	}
	run(ctx, listeners.filter(it.at_dispatch), event)!
	after := listeners.filter(!it.at_dispatch)
	if after.len == 0 {
		return
	}
	db.after_commit(ctx, fn [after, held] (ctx context.Context) ! {
		run(ctx, after, voidptr(&held[0]))!
	})!
}

// has_listeners reports whether dispatching an event of type E with ctx
// would run a listener or reach a fake.
pub fn (mut d Dispatcher) has_listeners[E](ctx context.Context) bool {
	if is_muted(ctx) {
		return false
	}
	name := typeof[E]().name
	d.mu.rlock()
	fake := d.fake
	d.mu.runlock()
	if f := fake {
		if f.records(name) {
			return true
		}
	}
	return d.listeners_of[E](name).len > 0
}

// listeners_of returns the listeners of an event type E called name: the
// broadcaster first when E is a broadcast.Event and the dispatcher is
// broadcasting.
fn (mut d Dispatcher) listeners_of[E](name string) []Listener {
	listeners := d.of(name)
	$if E is broadcast.Event {
		if d.broadcasts {
			mut all := [listen[E](broadcast.event[E]).continue_on_error()]
			all << listeners
			return all
		}
	}
	return listeners
}

// has_listeners reports whether the dispatcher that ctx carries would run
// a listener, or reach a fake, for an event of type E.
pub fn has_listeners[E](ctx context.Context) bool {
	mut d := dispatcher_of(ctx) or { return false }
	return d.has_listeners[E](ctx)
}

// run runs listeners on an event until one fails, except those that
// continue on error.
fn run(ctx context.Context, listeners []Listener, event voidptr) ! {
	mut failures := []IError{}
	for l in listeners {
		l.handle(ctx, event) or {
			failures << err
			if !l.continue_on_error {
				break
			}
		}
	}
	if failures.len == 1 {
		return failures[0]
	}
	if failures.len > 1 {
		return Errors{
			errors: failures
		}
	}
}

// Errors are the errors of several listeners of one dispatch.
pub struct Errors {
	Error
pub:
	errors []IError
}

pub fn (e Errors) msg() string {
	return e.errors.map(it.msg()).join('\n')
}

// of returns the listeners of the event type named, in their order.
fn (mut d Dispatcher) of(name string) []Listener {
	d.mu.rlock()
	if cached := d.by_type[name] {
		d.mu.runlock()
		return cached
	}
	d.mu.runlock()
	matching := d.all.filter(it.name == name)
	d.mu.@lock()
	d.by_type[name] = matching
	d.mu.unlock()
	return matching
}
