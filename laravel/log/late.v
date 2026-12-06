module log

import context
import sync

// LateSlot holds the handler a LateHandler writes through, which is set
// once the handlers that wrap it are known.
@[heap]
pub struct LateSlot {
mut:
	mu    &sync.RwMutex = sync.new_rwmutex()
	inner Handler       = DiscardHandler{}
}

// set makes the handler records go to from now on.
pub fn (mut s LateSlot) set(h Handler) {
	s.mu.@lock()
	s.inner = h
	s.mu.unlock()
}

// get returns the handler records go to.
pub fn (s &LateSlot) get() Handler {
	mut m := unsafe { s }
	m.mu.@rlock()
	defer {
		m.mu.runlock()
	}
	return s.inner
}

struct LateStep {
	attrs []Attr
	group string
}

// LateHandler writes through the handler its slot holds when a record is
// written, not when the handler is made: a logger made while the
// application starts, such as the database's, writes through the log
// handlers that providers register later.
pub struct LateHandler {
	slot  &LateSlot = unsafe { nil }
	steps []LateStep
}

// new_late_handler returns a handler that writes through inner until
// the slot it returns is set to another.
pub fn new_late_handler(inner Handler) (LateHandler, &LateSlot) {
	slot := &LateSlot{
		inner: inner
	}
	return LateHandler{
		slot: slot
	}, slot
}

// current is the slot's handler, with the attributes and groups given to
// this handler.
fn (h LateHandler) current() Handler {
	mut inner := h.slot.get()
	for step in h.steps {
		inner = if step.group != '' { inner.with_group(step.group) } else { inner.with_attrs(step.attrs) }
	}
	return inner
}

pub fn (h LateHandler) enabled(ctx context.Context, level Level) bool {
	return h.current().enabled(ctx, level)
}

pub fn (h LateHandler) handle(ctx context.Context, r Record) ! {
	h.current().handle(ctx, r)!
}

pub fn (h LateHandler) with_attrs(attrs []Attr) Handler {
	if attrs.len == 0 {
		return h
	}
	mut steps := h.steps.clone()
	steps << LateStep{
		attrs: attrs.clone()
	}
	return LateHandler{
		slot:  h.slot
		steps: steps
	}
}

pub fn (h LateHandler) with_group(name string) Handler {
	if name == '' {
		return h
	}
	mut steps := h.steps.clone()
	steps << LateStep{
		group: name
	}
	return LateHandler{
		slot:  h.slot
		steps: steps
	}
}
