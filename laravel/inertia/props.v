module inertia

import context
import time
import laravel.broadcast
import laravel.jinja
import laravel.jsontext
import laravel.pagination

// Func computes a prop on demand: a partial reload that doesn't ask for
// the prop doesn't call it. It receives the request as its context.
pub type Func = fn (ctx context.Context) !Value

// Value is a prop's value: a string, number, bool or list, any V value
// through value (such as a model), nested Props, a Func that runs only
// when the page needs the prop, or a Prop that says how Inertia loads,
// merges or keeps it.
pub type Value = Func
	| Prop
	| Props
	| ScrollPage
	| []Value
	| []int
	| []string
	| bool
	| f64
	| i64
	| int
	| Json
	| string
	| u64

// Props maps prop names to values for a page component. A key with dots,
// such as auth.permissions, merges into a nested prop.
pub type Props = map[string]Value

// props returns its argument. It gives a map literal of mixed types its
// type where V can't work it out: inertia.props({'role': 'admin', 'page': 2}).
pub fn props(p Props) Props {
	return p
}

// Json is a value as it writes as JSON, made by value.
pub struct Json {
pub:
	value jinja.Value
}

// nothing is a prop whose value is null.
pub const nothing = Value(Json{
	value: jinja.none_value
})

// Scrollable is a page of items, such as a paginator, that infinite
// scrolling loads one after another.
pub interface Scrollable {
	scroll_metadata() pagination.ScrollMetadata
}

// ScrollPage is a page of items with where it sits among its pages, made
// by value from a paginator, for a scroll prop.
pub struct ScrollPage {
	page     jinja.Value
	metadata pagination.ScrollMetadata
}

// value converts any V value into a prop's value: a struct or map becomes
// what it writes as JSON (as module jsontext converts it), and a paginator
// becomes a page that a scroll prop can take.
pub fn value[T](v T) Value {
	$if T is Value {
		return v
	} $else $if T is Prop {
		return v
	} $else $if T is Props {
		return v
	} $else $if T is Func {
		return v
	} $else $if T is ScrollPage {
		return v
	} $else $if T is Json {
		return v
	} $else $if T is jinja.Value {
		return Json{
			value: v
		}
	} $else $if T is Scrollable {
		return ScrollPage{
			page:     jsontext.value(v)
			metadata: v.scroll_metadata()
		}
	} $else {
		return Json{
			value: jsontext.value(v)
		}
	}
}

// func returns a typed function as a Func, which runs only when the page
// needs the prop.
pub fn func[T](f fn (ctx context.Context) !T) Func {
	return fn [f] [T](ctx context.Context) !Value {
		return value(f(ctx)!)
	}
}

// Prop says how Inertia loads, merges, keeps or reloads a prop. Make one
// with always, optional, deferred, merge, deep_merge, once, scroll or
// lazy, and chain its methods to combine behaviors:
//
//	'comments': inertia.deferred(load_comments).merge().match_on('id')
pub struct Prop {
mut:
	// value holds the prop's one value; a list breaks the type's cycle.
	value []Value
	load  Loading
	group string
	rescue bool

	merging     Merging
	appends_at  []string
	prepends_at []string
	matches_on  []string
	scroll      bool
	wrapped_in  string

	once     bool
	once_key string
	expires  ?time.Time
	ttl      time.Duration
	has_ttl  bool
	fresh    bool

	live        []LiveListener
	is_live     bool
	live_errors []string
	throttle    ?i64
}

// LiveListener is the events on one channel that a live prop listens for.
struct LiveListener {
mut:
	channel LiveChannel
	events  []string
}

// LiveChannel is a channel's name, without its prefix, and its type.
struct LiveChannel {
	name string
	kind string
}

// Loading is when a page receives a prop.
enum Loading {
	// eager props load with the page, and with a partial reload that asks
	// for them.
	eager
	// always props load with every partial reload too.
	always
	// optional props load only when a partial reload asks for them.
	optional
	// deferred props load in a request of their own, right after the page
	// renders.
	deferred
}

enum Merging {
	no_merge
	append_items
	prepend_items
	deep_merge
}

fn (p Prop) inner() Value {
	return if p.value.len > 0 { p.value[0] } else { nothing }
}

fn new_prop(v Value) Prop {
	return Prop{
		value: [v]
	}
}

// lazy returns a prop that runs a typed function only when the page needs
// the prop, as a Func does.
pub fn lazy[T](f fn (ctx context.Context) !T) Prop {
	return new_prop(func(f))
}

// always returns a prop that partial reloads include even when the client
// doesn't ask for it.
pub fn always(v Value) Prop {
	return Prop{
		value: [v]
		load:  .always
	}
}

// optional returns a prop that a full visit leaves out, and that runs
// only when a partial reload asks for it:
//
//	'stats': inertia.optional(fn (ctx context.Context) !int { return count(ctx) })
pub fn optional[T](f fn (ctx context.Context) !T) Prop {
	return Prop{
		value: [Value(func(f))]
		load:  .optional
	}
}

// deferred returns a prop that the client fetches in a request of its own
// right after the page renders, so a slow query doesn't hold the page up.
// Props in one group load in one request; the group is "default" unless
// given. (Go's port calls it Defer; defer is a keyword in V.)
pub fn deferred[T](f fn (ctx context.Context) !T, group ...string) Prop {
	return Prop{
		value: [Value(func(f))]
		load:  .deferred
		group: if group.len > 0 { group[0] } else { 'default' }
	}
}

// merge returns a prop whose items partial reloads append to the client's
// list, such as a list that loads more items.
pub fn merge(v Value) Prop {
	return Prop{
		value:   [v]
		merging: .append_items
	}
}

// deep_merge returns a prop that partial reloads merge into the client's
// value at every depth.
pub fn deep_merge(v Value) Prop {
	return Prop{
		value:   [v]
		merging: .deep_merge
	}
}

// scroll returns an infinite-scroll prop for Inertia's <InfiniteScroll>:
// pass a paginator through value, or a Func that returns one:
//
//	'posts': inertia.scroll(inertia.func(fn [mut r] (ctx context.Context) !pagination.CursorPaginator[Post] {
//		return model.query[Post]().latest('id').cursor_paginate(ctx, r.page(15))
//	}))
//
// Loading the next or previous page asks for this prop alone and appends
// or prepends its items; a Func keeps the other props' queries from
// running then. A value that isn't a page of items fails the page.
pub fn scroll(page Value) Prop {
	return Prop{
		value:  [page]
		scroll: true
	}
}

// once returns a prop that the client keeps after its first load, and
// reuses on later visits until it expires. A Func runs only when the
// client doesn't hold the prop:
//
//	'plans': inertia.once(inertia.func(load_plans)).as('billing.plans')
pub fn once(v Value) Prop {
	return Prop{
		value: [v]
		once:  true
	}
}

// merge makes partial reloads append the prop's items to the client's
// list.
pub fn (p Prop) merge() Prop {
	return Prop{
		...p
		merging: .append_items
	}
}

// prepend makes partial reloads put the prop's items before the client's.
pub fn (p Prop) prepend() Prop {
	return Prop{
		...p
		merging: .prepend_items
	}
}

// append_at makes partial reloads append the list at a path inside the
// prop (such as a paginator's data) and replace the rest:
//
//	'users': inertia.merge(inertia.value(paginator)).append_at('data')
//
// Call it again to append at more paths.
pub fn (p Prop) append_at(path string) Prop {
	mut at := p.appends_at.clone()
	at << path
	return Prop{
		...p
		appends_at: at
		merging:    if p.merging == .no_merge { .append_items } else { p.merging }
	}
}

// prepend_at makes partial reloads put the list at a path inside the prop
// before the client's items, and replace the rest.
pub fn (p Prop) prepend_at(path string) Prop {
	mut at := p.prepends_at.clone()
	at << path
	return Prop{
		...p
		prepends_at: at
		merging:     if p.merging == .no_merge { .append_items } else { p.merging }
	}
}

// deep_merge makes partial reloads merge the prop at every depth.
pub fn (p Prop) deep_merge() Prop {
	return Prop{
		...p
		merging: .deep_merge
	}
}

// match_on names the fields (such as "id") that identify items in a
// merge, so the client replaces a matching item instead of adding it again.
pub fn (p Prop) match_on(fields ...string) Prop {
	mut on := p.matches_on.clone()
	on << fields
	return Prop{
		...p
		matches_on: on
	}
}

// wrapper names the field that holds a scroll prop's items, when the
// paginator keeps them under another key than "data".
pub fn (p Prop) wrapper(key string) Prop {
	return Prop{
		...p
		wrapped_in: key
	}
}

// once makes the client keep the prop after its first load and reuse it
// on later visits.
pub fn (p Prop) once() Prop {
	return Prop{
		...p
		once: true
	}
}

// as makes the prop a once prop that the client keeps under key instead
// of its name, so pages that name it differently share it:
//
//	'plans': inertia.once(inertia.func(load_plans)).as('billing.plans')
pub fn (p Prop) as(key string) Prop {
	return Prop{
		...p
		once:     true
		once_key: key
	}
}

// for_duration makes the prop a once prop that expires d after it loads,
// when the client loads it again on its next visit. (Go's port calls it
// For; for is a keyword in V.)
pub fn (p Prop) for_duration(d time.Duration) Prop {
	return Prop{
		...p
		once:    true
		ttl:     d
		has_ttl: true
		expires: none
	}
}

// until makes the prop a once prop that expires at t.
pub fn (p Prop) until(t time.Time) Prop {
	return Prop{
		...p
		once:    true
		expires: t
		ttl:     0
		has_ttl: false
	}
}

// fresh sends a once prop with this response even when the client holds
// it, such as after its data changed. fresh() always does; fresh(cond)
// does when cond is true.
pub fn (p Prop) fresh(when ...bool) Prop {
	return Prop{
		...p
		fresh: when.len == 0 || when[0]
	}
}

// rescue catches an error from a deferred prop's function: it reports the
// error and leaves the prop out, so the page shows its fallback instead
// of failing.
pub fn (p Prop) rescue() Prop {
	return Prop{
		...p
		rescue: true
	}
}

// live returns a prop that the client reloads whenever it gets one of the
// broadcast events, as Prop.live does for a new prop.
pub fn live(v Value, events ...broadcast.Event) Prop {
	return new_prop(v).live(...events)
}

// live makes the client reload the prop whenever one of the broadcast
// events arrives on the channels its broadcast_on returns:
//
//	'order': inertia.optional(load_order).live(events.OrderUpdated{order_id: id})
//
// It reads only each event's channels and name: it doesn't broadcast the
// event or call broadcast_when. Props that listen for the same event
// reload together, in one request. No events, an event with no channels,
// an invalid channel, or a live prop that merges fail the page.
pub fn (p Prop) live(events ...broadcast.Event) Prop {
	mut c := Prop{
		...p
		live:        p.live.clone()
		live_errors: p.live_errors.clone()
		is_live:     true
	}
	if events.len == 0 {
		c.live_errors << 'live needs at least one event'
	}
	for e in events {
		channels := e.broadcast_on()
		if channels.len == 0 {
			c.live_errors << "${e.type_name()} broadcasts on no channels, so the prop can't listen for it: return its channels from broadcast_on, or name one with live_on"
		}
		for channel in channels {
			c.listen(channel, broadcast.name_of(e))
		}
	}
	return c
}

// live_on makes the client reload the prop whenever one of the events
// arrives on channel, in place of every channel its broadcast_on returns.
// A zero event of the type is enough to name the event:
//
//	'orders': inertia.deferred(load_orders).live_on(broadcast.private('orders'), events.OrderUpdated{})
//
// No events, or an invalid channel, fail the page.
pub fn (p Prop) live_on(channel broadcast.Channel, events ...broadcast.Event) Prop {
	mut c := Prop{
		...p
		live:        p.live.clone()
		live_errors: p.live_errors.clone()
		is_live:     true
	}
	if events.len == 0 {
		c.live_errors << 'live_on needs at least one event'
	}
	for e in events {
		c.listen(channel, broadcast.name_of(e))
	}
	return c
}

// throttle makes the client reload a live prop at most once per d, in
// place of once a second, taking together the events of each window. A
// prop that isn't live fails the page.
pub fn (p Prop) throttle(d time.Duration) Prop {
	return Prop{
		...p
		throttle: d.milliseconds()
	}
}

// listen adds an event to the prop's listener on channel, with at most
// one listener for each channel.
fn (mut p Prop) listen(channel broadcast.Channel, event string) {
	channel.validate() or {
		p.live_errors << err.msg()
		return
	}
	wire := LiveChannel{
		name: channel.name()
		kind: match channel.kind() {
			.public { 'public' }
			.private { 'private' }
			.presence { 'presence' }
		}
	}
	mut i := -1
	for j, l in p.live {
		if l.channel == wire {
			i = j
			break
		}
	}
	if i < 0 {
		p.live << LiveListener{
			channel: wire
		}
		i = p.live.len - 1
	}
	if event !in p.live[i].events {
		p.live[i].events << event
	}
}

// check_live fails for a live prop the client couldn't follow.
fn (p Prop) check_live(path string) ! {
	if p.live_errors.len > 0 {
		return error('inertia: the live prop ${path}: ${p.live_errors.join('\n')}')
	}
	if !p.is_live && p.throttle != none {
		return error("inertia: the prop ${path} has a throttle but isn't live: give it live or live_on")
	}
	if p.is_live && (p.merging != .no_merge || p.scroll) {
		// A reload would merge into the old value in place of replacing it.
		return error("inertia: the prop ${path} is live, and live props can't merge")
	}
}
