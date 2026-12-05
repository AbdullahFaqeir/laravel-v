// Module tracing is how the framework reports spans: the work a request,
// job or statement did, how long it took and how it ended. A context that
// carries a Tracer has its statements, requests and jobs traced; one that
// carries none is not, and costs nothing. An exporter, such as one that
// sends spans to an OpenTelemetry collector, implements Tracer.
module tracing

import context
import time

// Attr is one attribute of a span, such as db.system.name=postgresql.
pub struct Attr {
pub:
	key   string
	value string
}

// Kind is a span's place in a call: a client calls out, as a statement
// does, and a server answers, as a request does.
pub enum Kind {
	internal
	server
	client
	producer
	consumer
}

// Span is one piece of traced work.
pub interface Span {
mut:
	// set adds or replaces an attribute.
	set(attr Attr)
	// end ends the span, with the error the work failed with, if any.
	end(failed ?IError)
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
// traced.
pub fn tracer_of(ctx context.Context) ?Tracer {
	v := ctx.value(tracer_key) or { return none }
	if v is &Boxed {
		return v.tracer
	}
	return none
}

// Propagator is a tracer that can carry a trace across processes, as an
// OpenTelemetry tracer does with W3C trace context: a queued job continues
// the trace of the span that dispatched it.
pub interface Propagator {
	// inject returns the trace context of ctx's span, such as its
	// traceparent and tracestate, or an empty map when ctx has no span.
	inject(ctx context.Context) map[string]string
	// extract returns ctx with the trace that carrier names as the remote
	// parent of the spans started in it. A ctx that already has a span
	// keeps it.
	extract(ctx context.Context, carrier map[string]string) context.Context
}

// carrier returns the trace context of ctx's span for queued work to
// continue, as the Go port's telemetry.Carrier, or an empty map when ctx
// isn't traced or its tracer can't carry a trace.
pub fn carrier(ctx context.Context) map[string]string {
	tracer := tracer_of(ctx) or { return map[string]string{} }
	if tracer is Propagator {
		return tracer.inject(ctx)
	}
	return map[string]string{}
}

// continue_trace returns ctx with the trace that carrier names as its
// remote parent, when ctx's tracer can carry a trace and carrier names
// one.
pub fn continue_trace(ctx context.Context, carrier map[string]string) context.Context {
	if carrier.len == 0 {
		return ctx
	}
	tracer := tracer_of(ctx) or { return ctx }
	if tracer is Propagator {
		return tracer.extract(ctx, carrier)
	}
	return ctx
}
