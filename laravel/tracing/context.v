module tracing

import context
import crypto.rand
import os

// SpanContext identifies a span: the trace it belongs to, its own ID,
// whether its trace is sampled, and whether it was started by another
// process, as OpenTelemetry's trace.SpanContext.
pub struct SpanContext {
pub:
	// trace_id is 32 lowercase hexadecimal digits.
	trace_id string
	// span_id is 16 lowercase hexadecimal digits.
	span_id string
	sampled bool
	remote  bool
	// state is the trace's W3C tracestate, passed on as it came.
	state string
}

// is_valid reports whether the context names a trace and a span.
pub fn (c SpanContext) is_valid() bool {
	return is_id(c.trace_id, 32) && is_id(c.span_id, 16)
}

// is_id reports whether text is n lowercase hexadecimal digits, not all
// zero, as a trace or span ID is.
fn is_id(text string, n int) bool {
	if text.len != n {
		return false
	}
	mut zero := true
	for c in text {
		if !((c >= `0` && c <= `9`) || (c >= `a` && c <= `f`)) {
			return false
		}
		if c != `0` {
			zero = false
		}
	}
	return !zero
}

// new_trace_id returns a random trace ID.
pub fn new_trace_id() string {
	return random_id(16)
}

// new_span_id returns a random span ID.
pub fn new_span_id() string {
	return random_id(8)
}

fn random_id(n int) string {
	for {
		bytes := rand.bytes(n) or { continue }
		id := bytes.hex()
		if is_id(id, n * 2) {
			return id
		}
	}
	return ''
}

// carrier returns the W3C trace context of ctx's span, traceparent and
// tracestate, for queued work or another process to continue, as the Go
// port's telemetry.Carrier, or an empty map when ctx has no span.
pub fn carrier(ctx context.Context) map[string]string {
	sc := span_context_of(ctx)
	if !sc.is_valid() {
		return map[string]string{}
	}
	mut out := {
		'traceparent': traceparent(sc)
	}
	if sc.state != '' {
		out['tracestate'] = sc.state
	}
	return out
}

// traceparent writes a span context as W3C's traceparent header.
pub fn traceparent(sc SpanContext) string {
	return '00-${sc.trace_id}-${sc.span_id}-${if sc.sampled { '01' } else { '00' }}'
}

// continue_trace returns ctx with the trace that carrier names, such as an
// incoming request's traceparent header, as the remote parent of the
// spans started in it, as the Go port's telemetry.Continue. A ctx that
// already has a span keeps it, and a carrier that names no valid trace
// changes nothing.
pub fn continue_trace(ctx context.Context, carrier map[string]string) context.Context {
	if span_context_of(ctx).is_valid() {
		return ctx
	}
	mut parent := ''
	mut state := ''
	for key, value in carrier {
		match key.to_lower() {
			'traceparent' { parent = value }
			'tracestate' { state = value }
			else {}
		}
	}
	sc := parse_traceparent(parent, state) or { return ctx }
	return with_span(ctx, Span(RemoteSpan{
		context: sc
	}))
}

// continue_from_env returns ctx with the trace that the process's
// TRACEPARENT and TRACESTATE name as its remote parent, as a command
// that a scheduled task started continues the task's trace.
pub fn continue_from_env(ctx context.Context) context.Context {
	mut c := map[string]string{}
	for key in ['traceparent', 'tracestate'] {
		value := os.getenv(key.to_upper())
		if value != '' {
			c[key] = value
		}
	}
	return continue_trace(ctx, c)
}

// env returns TRACEPARENT and TRACESTATE for a program that ctx's span
// starts, or none when ctx has no span.
pub fn env(ctx context.Context) map[string]string {
	mut out := map[string]string{}
	for key, value in carrier(ctx) {
		out[key.to_upper()] = value
	}
	return out
}

// parse_traceparent reads W3C's traceparent header, as OpenTelemetry's
// TraceContext propagator does: version 00 with exactly four fields, or a
// later version with at least four, a valid trace and span ID, and flags.
pub fn parse_traceparent(header string, state string) ?SpanContext {
	h := header.trim_space()
	parts := h.split('-')
	if parts.len < 4 {
		return none
	}
	version := parts[0]
	if version.len != 2 || !is_hex(version) || version == 'ff' {
		return none
	}
	if version == '00' && parts.len != 4 {
		return none
	}
	trace_id := parts[1]
	span_id := parts[2]
	flags := parts[3]
	if trace_id.len != 32 || span_id.len != 16 || flags.len != 2 || !is_hex(flags) {
		return none
	}
	if !is_id(trace_id, 32) || !is_id(span_id, 16) {
		return none
	}
	flag := u8(flags.parse_uint(16, 8) or { return none })
	return SpanContext{
		trace_id: trace_id
		span_id:  span_id
		sampled:  flag & 1 == 1
		remote:   true
		state:    state.trim_space()
	}
}

fn is_hex(s string) bool {
	for c in s {
		if !((c >= `0` && c <= `9`) || (c >= `a` && c <= `f`)) {
			return false
		}
	}
	return true
}
