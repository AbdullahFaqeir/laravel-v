module tracing

import encoding.binary
import math
import net.http
import time

// OtlpExporter sends spans to an OpenTelemetry collector as OTLP over
// HTTP, in protobuf, as the Go port's otlptracehttp exporter: a POST of
// an ExportTraceServiceRequest to the traces endpoint, with its headers,
// such as an API key.
pub struct OtlpExporter {
pub:
	// endpoint is the full URL, such as http://localhost:4318/v1/traces.
	endpoint string
	headers  map[string]string
	timeout  time.Duration = 10 * time.second
	// failed hears of an export that failed, so the application can log
	// it; the spans are dropped.
	failed fn (err IError, spans int) = unsafe { nil }
}

// new_otlp_exporter returns an exporter that POSTs spans to endpoint.
pub fn new_otlp_exporter(endpoint string, headers map[string]string) &OtlpExporter {
	return &OtlpExporter{
		endpoint: endpoint
		headers:  headers.clone()
	}
}

pub fn (mut e OtlpExporter) export(spans []SpanData) ! {
	if spans.len == 0 {
		return
	}
	body := encode_export_request(spans)
	mut header := http.new_header(key: .content_type, value: 'application/x-protobuf')
	for name, value in e.headers {
		header.add_custom(name, value) or {}
	}
	// A collector that is busy or restarting gets three tries, as the Go
	// exporter retries 429, 502, 503 and 504.
	mut last := IError(error('no attempt'))
	for attempt in 0 .. 3 {
		if attempt > 0 {
			time.sleep(attempt * 500 * time.millisecond)
		}
		res := http.fetch(
			url:          e.endpoint
			method:       .post
			header:       header
			data:         body.bytestr()
			read_timeout: e.timeout
		) or {
			last = err
			continue
		}
		if res.status_code >= 200 && res.status_code < 300 {
			return
		}
		last = error('tracing: the collector answered ${res.status_code}')
		if res.status_code !in [429, 502, 503, 504] {
			break
		}
	}
	if e.failed != unsafe { nil } {
		e.failed(last, spans.len)
	}
	return last
}

pub fn (mut e OtlpExporter) shutdown() ! {}

// encode_export_request writes an OTLP ExportTraceServiceRequest: one
// ResourceSpans for each resource, with one ScopeSpans for each scope.
pub fn encode_export_request(spans []SpanData) []u8 {
	mut out := []u8{}
	mut done := []bool{len: spans.len}
	for i, first in spans {
		if done[i] {
			continue
		}
		mut resource_spans := []u8{}
		// Resource.
		mut resource := []u8{}
		for a in first.resource {
			put_bytes(mut resource, 1, encode_key_value(a))
		}
		put_bytes(mut resource_spans, 1, resource)
		// The scopes of the spans that share this resource.
		mut scopes := map[string][]u8{}
		mut order := []string{}
		for j := i; j < spans.len; j++ {
			if done[j] || !same_attrs(spans[j].resource, first.resource) {
				continue
			}
			done[j] = true
			if spans[j].scope !in scopes {
				scopes[spans[j].scope] = []u8{}
				order << spans[j].scope
			}
			mut list := scopes[spans[j].scope] or { []u8{} }
			put_bytes(mut list, 2, encode_span(spans[j]))
			scopes[spans[j].scope] = list
		}
		for name in order {
			mut scope_spans := []u8{}
			mut scope := []u8{}
			put_string(mut scope, 1, name)
			put_bytes(mut scope_spans, 1, scope)
			scope_spans << scopes[name] or { []u8{} }
			put_bytes(mut resource_spans, 2, scope_spans)
		}
		put_bytes(mut out, 1, resource_spans)
	}
	return out
}

fn same_attrs(a []Attr, b []Attr) bool {
	if a.len != b.len {
		return false
	}
	for i, x in a {
		if x.key != b[i].key || x.value.text() != b[i].value.text() {
			return false
		}
	}
	return true
}

fn encode_span(s SpanData) []u8 {
	mut out := []u8{}
	put_bytes(mut out, 1, hex_bytes(s.context.trace_id))
	put_bytes(mut out, 2, hex_bytes(s.context.span_id))
	if s.context.state != '' {
		put_string(mut out, 3, s.context.state)
	}
	if s.parent.is_valid() {
		put_bytes(mut out, 4, hex_bytes(s.parent.span_id))
	}
	put_string(mut out, 5, s.name)
	put_varint_field(mut out, 6, u64(int(s.kind) + 1))
	put_fixed64(mut out, 7, unix_nanos(s.start))
	put_fixed64(mut out, 8, unix_nanos(s.end))
	for a in s.attrs {
		put_bytes(mut out, 9, encode_key_value(a))
	}
	for ev in s.events {
		mut event := []u8{}
		put_fixed64(mut event, 1, unix_nanos(ev.time))
		put_string(mut event, 2, ev.name)
		for a in ev.attrs {
			put_bytes(mut event, 3, encode_key_value(a))
		}
		put_bytes(mut out, 11, event)
	}
	mut status := []u8{}
	if s.description != '' {
		put_string(mut status, 2, s.description)
	}
	if s.status != .unset {
		put_varint_field(mut status, 3, u64(int(s.status)))
	}
	put_bytes(mut out, 15, status)
	// The span's W3C trace flags, and that its parent's remoteness is
	// known: bit 8, and bit 9 for a remote parent.
	mut flags := u32(if s.context.sampled { 1 } else { 0 }) | 0x100
	if s.parent.is_valid() && s.parent.remote {
		flags |= 0x200
	}
	put_fixed32(mut out, 16, flags)
	return out
}

fn encode_key_value(a Attr) []u8 {
	mut out := []u8{}
	put_string(mut out, 1, a.key)
	put_bytes(mut out, 2, encode_any_value(a.value))
	return out
}

fn encode_any_value(v AttrValue) []u8 {
	mut out := []u8{}
	match v {
		string {
			put_string(mut out, 1, v)
		}
		bool {
			put_varint_field(mut out, 2, if v { u64(1) } else { u64(0) })
		}
		i64 {
			put_varint_field(mut out, 3, u64(v))
		}
		f64 {
			put_tag(mut out, 4, 1)
			mut b := []u8{len: 8}
			binary.little_endian_put_u64(mut b, math.f64_bits(v))
			out << b
		}
		[]string {
			mut list := []u8{}
			for x in v {
				put_bytes(mut list, 1, encode_any_value(AttrValue(x)))
			}
			put_bytes(mut out, 5, list)
		}
		[]i64 {
			mut list := []u8{}
			for x in v {
				put_bytes(mut list, 1, encode_any_value(AttrValue(x)))
			}
			put_bytes(mut out, 5, list)
		}
		[]f64 {
			mut list := []u8{}
			for x in v {
				put_bytes(mut list, 1, encode_any_value(AttrValue(x)))
			}
			put_bytes(mut out, 5, list)
		}
		[]bool {
			mut list := []u8{}
			for x in v {
				put_bytes(mut list, 1, encode_any_value(AttrValue(x)))
			}
			put_bytes(mut out, 5, list)
		}
	}
	return out
}

fn unix_nanos(t time.Time) u64 {
	return u64(t.unix_nano())
}

fn hex_bytes(text string) []u8 {
	mut out := []u8{cap: text.len / 2}
	for i := 0; i + 1 < text.len; i += 2 {
		out << u8(text[i..i + 2].parse_uint(16, 8) or { 0 })
	}
	return out
}

fn put_tag(mut out []u8, field int, wire int) {
	put_varint(mut out, u64(field << 3 | wire))
}

fn put_varint(mut out []u8, value u64) {
	mut v := value
	for v >= 0x80 {
		out << u8(v & 0x7f | 0x80)
		v >>= 7
	}
	out << u8(v)
}

fn put_varint_field(mut out []u8, field int, value u64) {
	put_tag(mut out, field, 0)
	put_varint(mut out, value)
}

fn put_bytes(mut out []u8, field int, value []u8) {
	put_tag(mut out, field, 2)
	put_varint(mut out, u64(value.len))
	out << value
}

fn put_string(mut out []u8, field int, value string) {
	put_bytes(mut out, field, value.bytes())
}

fn put_fixed64(mut out []u8, field int, value u64) {
	put_tag(mut out, field, 1)
	mut b := []u8{len: 8}
	binary.little_endian_put_u64(mut b, value)
	out << b
}

fn put_fixed32(mut out []u8, field int, value u32) {
	put_tag(mut out, field, 5)
	mut b := []u8{len: 4}
	binary.little_endian_put_u32(mut b, value)
	out << b
}
