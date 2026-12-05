module log

import context

// ContextOptions configure what new_context_handler adds to records.
@[params]
pub struct ContextOptions {
pub:
	// group_context nests the values of log.with under a "context" group
	// instead of placing them at the top level.
	group_context bool
}

// HandlerStep is a with_attrs or with_group the context handler replays
// after its own attributes.
type HandlerStep = []Attr | string

// ContextHandler is the Go port's internal/loghandler: it adds the
// context's request IDs, work attributes and log.with values at the top
// level of every record, even inside groups.
pub struct ContextHandler {
	inner     Handler
	ungrouped Handler
	grouped   []HandlerStep
	options   ContextOptions
}

// new_context_handler wraps inner so every record carries what its
// context gives.
pub fn new_context_handler(inner Handler, options ContextOptions) ContextHandler {
	return ContextHandler{
		inner:     inner
		ungrouped: inner
		options:   options
	}
}

pub fn (h ContextHandler) enabled(ctx context.Context, level Level) bool {
	return h.inner.enabled(ctx, level)
}

pub fn (h ContextHandler) handle(ctx context.Context, r Record) ! {
	attrs := h.context_attrs(ctx)
	if attrs.len == 0 {
		return h.inner.handle(ctx, r)
	}
	if h.grouped.len == 0 {
		mut record := r.clone()
		record.add_attrs(...attrs)
		return h.inner.handle(ctx, record)
	}
	mut inner := h.ungrouped.with_attrs(attrs)
	for step in h.grouped {
		inner = match step {
			[]Attr { inner.with_attrs(step) }
			string { inner.with_group(step) }
		}
	}
	return inner.handle(ctx, r)
}

fn (h ContextHandler) context_attrs(ctx context.Context) []Attr {
	mut attrs := []Attr{}
	id := request_id(ctx)
	if id != '' {
		attrs << string_attr('request_id', id)
	}
	cloud_id := cloud_request_id(ctx)
	if cloud_id != '' {
		attrs << string_attr('cloud_request_id', cloud_id)
	}
	attrs << entry_of(ctx)
	logged := attrs_of(ctx)
	if logged.len > 0 {
		if h.options.group_context {
			attrs << Attr{'context', Group{logged}}
		} else {
			attrs << logged
		}
	}
	return attrs
}

pub fn (h ContextHandler) with_attrs(attrs []Attr) Handler {
	if h.grouped.len == 0 {
		inner := h.inner.with_attrs(attrs)
		return ContextHandler{
			inner:     inner
			ungrouped: inner
			options:   h.options
		}
	}
	mut grouped := h.grouped.clone()
	grouped << HandlerStep(attrs)
	return ContextHandler{
		inner:     h.inner.with_attrs(attrs)
		ungrouped: h.ungrouped
		grouped:   grouped
		options:   h.options
	}
}

pub fn (h ContextHandler) with_group(name string) Handler {
	if name == '' {
		return h
	}
	mut grouped := h.grouped.clone()
	grouped << HandlerStep(name)
	return ContextHandler{
		inner:     h.inner.with_group(name)
		ungrouped: h.ungrouped
		grouped:   grouped
		options:   h.options
	}
}
