// Module tracing is how the framework reports spans: the work a request,
// command, job or statement did, how long it took and how it ended, as the
// Go port's OpenTelemetry tracing does. A context that carries a Tracer has
// its requests, commands and jobs traced, and the statements, cache
// operations and outgoing requests inside them; one that carries none is
// not, and costs nothing. The application's Tracer is a Provider, which
// exports spans to an OpenTelemetry collector over OTLP, or to memory in a
// test.
//
// Code of your own wraps a section in a span of its own with start:
//
//	ctx2, mut span := tracing.start(ctx, 'PopularPosts', tracing.int_attr('user.id', user.id))
//	defer {
//		span.end(none)
//	}
module tracing

import context
import time

// Kind is a span's place in a call: a client calls out, as a statement
// does, and a server answers, as a request does.
pub enum Kind {
	internal
	server
	client
	producer
	consumer
}

// StatusCode is how a span ended: unset, unless it failed.
pub enum StatusCode {
	unset
	ok
	error
}

// Span is one piece of traced work.
pub interface Span {
mut:
	// set adds or replaces an attribute.
	set(attr Attr)
	// set_name renames the span, as a request's span takes its route's
	// name once routing has found it.
	set_name(name string)
	// add_event records something that happened during the span, such as
	// a line the application logged.
	add_event(name string, at time.Time, attrs []Attr)
	// end ends the span, marked as failed when the work failed with an
	// error: its error.type and status description come from summary.
	end(failed ?IError)
	// span_context identifies the span: its trace, its ID and whether it
	// is sampled.
	span_context() SpanContext
	// is_recording reports whether the span records what it is given: a
	// span that isn't sampled only carries its trace to its children.
	is_recording() bool
}

// Tracer starts spans.
pub interface Tracer {
mut:
	// start starts a span that began at start inside the context's span,
	// and returns a context inside the new span.
	start(ctx context.Context, name string, kind Kind, start time.Time, attrs []Attr) (context.Context, Span)
}

const tracer_key = 'laravel.tracing.tracer'

@[heap]
struct Boxed {
mut:
	tracer Tracer
}

// with_tracer returns a copy of ctx whose work the tracer traces.
pub fn with_tracer(ctx context.Context, tracer Tracer) context.Context {
	return context.with_value(ctx, tracer_key, context.Any(&Boxed{
		tracer: tracer
	}))
}

// tracer_of returns the tracer of a context's work, or none when it isn't
// traced, as the Go port's telemetry.Tracer.
pub fn tracer_of(ctx context.Context) ?Tracer {
	v := ctx.value(tracer_key) or { return none }
	if v is &Boxed {
		return v.tracer
	}
	return none
}

// child returns the tracer for a span inside ctx's span, or none when ctx
// has no span, as the Go port's telemetry.Child: statements, cache
// operations and outgoing requests are spans only inside another, so a
// statement outside any request, command or job isn't traced.
pub fn child(ctx context.Context) ?Tracer {
	if !span_context_of(ctx).is_valid() {
		return none
	}
	return tracer_of(ctx)
}

// start starts a span of your own named name inside ctx's span, such as a
// request's, command's or job's, and returns a context inside it, as the
// Go port's tracing.Start: the statements, cache operations and outgoing
// requests made with the returned context are its children. When ctx has
// no span, as inside a long-running command, the span starts a trace of
// its own. An application that exports no traces gets ctx back and a
// span that records nothing. End the span when the work is done.
pub fn start(ctx context.Context, name string, attrs ...Attr) (context.Context, Span) {
	mut tracer := tracer_of(ctx) or { return ctx, Span(NoopSpan{}) }
	return tracer.start(ctx, name, .internal, time.now(), attrs)
}

const span_key = 'laravel.tracing.span'

@[heap]
struct BoxedSpan {
mut:
	span Span
}

// with_span returns a copy of ctx that holds the span its work is in, so
// that the spans started with it are its children and what the work
// learns later, such as the ID a provider gave a message, can be added to
// it.
pub fn with_span(ctx context.Context, span Span) context.Context {
	return context.with_value(ctx, span_key, context.Any(&BoxedSpan{
		span: span
	}))
}

// span_of returns the span ctx's work is in: one started in this process,
// or the remote parent a carrier gave ctx.
pub fn span_of(ctx context.Context) ?Span {
	value := ctx.value(span_key) or { return none }
	if value is &BoxedSpan {
		return value.span
	}
	return none
}

// span_context_of returns the context of ctx's span, or an invalid one
// when ctx has none.
pub fn span_context_of(ctx context.Context) SpanContext {
	mut span := span_of(ctx) or { return SpanContext{} }
	return span.span_context()
}

// untraced returns a copy of ctx with no span, so that work such as a
// queue worker's polling isn't traced and a span started in it begins a
// trace of its own, as the Go port's telemetry.Untraced.
pub fn untraced(ctx context.Context) context.Context {
	return with_span(ctx, Span(NoopSpan{}))
}

// RemoteSpan is the span of another process that a carrier names, such
// as an incoming request's traceparent: the parent of the spans started
// inside it.
pub struct RemoteSpan {
	context SpanContext
}

pub fn (mut s RemoteSpan) set(_ Attr) {}

pub fn (mut s RemoteSpan) set_name(_ string) {}

pub fn (mut s RemoteSpan) add_event(_ string, _ time.Time, _ []Attr) {}

pub fn (mut s RemoteSpan) end(_ ?IError) {}

pub fn (mut s RemoteSpan) span_context() SpanContext {
	return s.context
}

pub fn (mut s RemoteSpan) is_recording() bool {
	return false
}

// set_on_span adds an attribute to the span ctx holds, if any.
pub fn set_on_span(ctx context.Context, attr Attr) {
	if value := ctx.value(span_key) {
		if value is &BoxedSpan {
			mut boxed := value
			if boxed.span.is_recording() {
				boxed.span.set(attr)
			}
		}
	}
}

// set_provider_message_id records the ID a provider gave a message, such
// as mail.provider.message_id, on the span ctx holds. An empty ID isn't
// recorded.
pub fn set_provider_message_id(ctx context.Context, key string, id string) {
	if id != '' {
		set_on_span(ctx, str_attr(key, id))
	}
}

// NoopSpan records nothing and belongs to no trace: what start returns
// when the application exports no traces.
pub struct NoopSpan {}

pub fn (mut s NoopSpan) set(_ Attr) {}

pub fn (mut s NoopSpan) set_name(_ string) {}

pub fn (mut s NoopSpan) add_event(_ string, _ time.Time, _ []Attr) {}

pub fn (mut s NoopSpan) end(_ ?IError) {}

pub fn (mut s NoopSpan) span_context() SpanContext {
	return SpanContext{}
}

pub fn (mut s NoopSpan) is_recording() bool {
	return false
}
