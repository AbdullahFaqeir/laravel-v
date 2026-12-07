module tracing

import context
import sync
import time

// Event is something that happened during a span, such as a line logged.
pub struct Event {
pub:
	name  string
	time  time.Time
	attrs []Attr
}

// SpanData is an ended span, as an exporter receives it.
pub struct SpanData {
pub mut:
	name        string
	kind        Kind
	context     SpanContext
	parent      SpanContext
	start       time.Time
	end         time.Time
	attrs       []Attr
	events      []Event
	status      StatusCode
	description string
	// resource describes the service, such as service.name.
	resource []Attr
	// scope names what made the span: the framework.
	scope string
}

// attr returns the value of the span's attribute named key, or an empty
// text when it has none.
pub fn (s SpanData) attr(key string) AttrValue {
	found := attr_of(s.attrs, key) or { return AttrValue('') }
	return found.value
}

// has_attr reports whether the span has an attribute named key.
pub fn (s SpanData) has_attr(key string) bool {
	return attr_of(s.attrs, key) != none
}

// has_event reports whether the span recorded an event named name.
pub fn (s SpanData) has_event(name string) bool {
	return s.events.any(it.name == name)
}

// duration is how long the span lasted.
pub fn (s SpanData) duration() time.Duration {
	return s.end - s.start
}

// Exporter sends ended spans somewhere, such as to a collector.
pub interface Exporter {
mut:
	export(spans []SpanData) !
	shutdown() !
}

// Processor receives each span that ends, and passes it to an exporter.
pub interface Processor {
mut:
	on_end(span SpanData)
	force_flush() !
	shutdown() !
}

// ProviderOptions configure a Provider.
@[params]
pub struct ProviderOptions {
pub:
	// sampler decides which traces are kept: parent-based always-on when
	// unset, as OpenTelemetry's default.
	sampler Sampler = Sampler{
		kind: .parentbased_always_on
	}
	// resource describes the service, such as service.name.
	resource []Attr
	// processors receive each span that ends.
	processors []Processor
	// scope names the instrumentation that starts the spans.
	scope string = 'laravel'
}

// Provider is a tracer that records the spans it samples and hands them to
// its processors when they end, as OpenTelemetry's TracerProvider.
@[heap]
pub struct Provider {
	sampler  Sampler
	resource []Attr
	scope    string
mut:
	mu         &sync.Mutex = sync.new_mutex()
	processors []Processor
	stopped    bool
}

// new_provider returns a tracer that exports through its processors.
pub fn new_provider(options ProviderOptions) &Provider {
	return &Provider{
		sampler:    options.sampler
		resource:   options.resource.clone()
		scope:      options.scope
		processors: options.processors.clone()
	}
}

// with_syncer returns a provider that hands each span to exporter as it
// ends, as OpenTelemetry's WithSyncer, for tests.
pub fn with_syncer(exporter Exporter) &Provider {
	return new_provider(processors: [Processor(new_simple_processor(exporter))])
}

pub fn (mut p Provider) start(ctx context.Context, name string, kind Kind, start time.Time, attrs []Attr) (context.Context, Span) {
	parent := span_context_of(ctx)
	trace_id := if parent.is_valid() { parent.trace_id } else { new_trace_id() }
	sampled := p.sampler.should_sample(parent, trace_id)
	sc := SpanContext{
		trace_id: trace_id
		span_id:  new_span_id()
		sampled:  sampled
		state:    if parent.is_valid() { parent.state } else { '' }
	}
	if !sampled {
		span := Span(&NonRecordingSpan{
			context: sc
		})
		return with_span(ctx, span), span
	}
	mut own := []Attr{cap: attrs.len}
	for a in attrs {
		put(mut own, a)
	}
	span := Span(&RecordingSpan{
		provider: unsafe { p }
		data:     SpanData{
			name:     name
			kind:     kind
			context:  sc
			parent:   parent
			start:    start
			attrs:    own
			resource: p.resource
			scope:    p.scope
		}
	})
	return with_span(ctx, span), span
}

fn (mut p Provider) ended(span SpanData) {
	p.mu.lock()
	stopped := p.stopped
	processors := p.processors.clone()
	p.mu.unlock()
	if stopped {
		return
	}
	for proc in processors {
		mut pr := proc
		pr.on_end(span)
	}
}

// force_flush exports the spans that wait in batches.
pub fn (mut p Provider) force_flush() ! {
	p.mu.lock()
	processors := p.processors.clone()
	p.mu.unlock()
	mut errs := []string{}
	for proc in processors {
		mut pr := proc
		pr.force_flush() or { errs << err.msg() }
	}
	if errs.len > 0 {
		return error(errs.join('; '))
	}
}

// shutdown exports the spans that still wait and stops: spans that end
// afterwards are dropped.
pub fn (mut p Provider) shutdown() ! {
	p.mu.lock()
	if p.stopped {
		p.mu.unlock()
		return
	}
	p.stopped = true
	processors := p.processors.clone()
	p.mu.unlock()
	mut errs := []string{}
	for proc in processors {
		mut pr := proc
		pr.shutdown() or { errs << err.msg() }
	}
	if errs.len > 0 {
		return error(errs.join('; '))
	}
}

// RecordingSpan is a sampled span, which records what it is given until it
// ends.
@[heap]
pub struct RecordingSpan {
mut:
	mu       &sync.Mutex = sync.new_mutex()
	provider &Provider   = unsafe { nil }
	data     SpanData
	ended    bool
}

pub fn (mut s RecordingSpan) set(attr Attr) {
	s.mu.lock()
	if !s.ended {
		put(mut s.data.attrs, attr)
	}
	s.mu.unlock()
}

pub fn (mut s RecordingSpan) set_name(name string) {
	s.mu.lock()
	if !s.ended {
		s.data.name = name
	}
	s.mu.unlock()
}

pub fn (mut s RecordingSpan) add_event(name string, at time.Time, attrs []Attr) {
	s.mu.lock()
	if !s.ended {
		s.data.events << Event{
			name:  name
			time:  at
			attrs: attrs.clone()
		}
	}
	s.mu.unlock()
}

// end ends the span, as the Go port's telemetry.End: a failure sets its
// error.type and its status from summary.
pub fn (mut s RecordingSpan) end(failed ?IError) {
	s.mu.lock()
	if s.ended {
		s.mu.unlock()
		return
	}
	if err := failed {
		kind, description := summary(err)
		put(mut s.data.attrs, str_attr('error.type', kind))
		s.data.status = .error
		s.data.description = description
	}
	s.data.end = time.now()
	s.ended = true
	data := s.data
	s.mu.unlock()
	if s.provider != unsafe { nil } {
		mut p := s.provider
		p.ended(data)
	}
}

pub fn (mut s RecordingSpan) span_context() SpanContext {
	return s.data.context
}

pub fn (mut s RecordingSpan) is_recording() bool {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	return !s.ended
}

// NonRecordingSpan is a span whose trace isn't sampled: it records
// nothing, and carries its trace to its children.
@[heap]
pub struct NonRecordingSpan {
	context SpanContext
}

pub fn (mut s NonRecordingSpan) set(_ Attr) {}

pub fn (mut s NonRecordingSpan) set_name(_ string) {}

pub fn (mut s NonRecordingSpan) add_event(_ string, _ time.Time, _ []Attr) {}

pub fn (mut s NonRecordingSpan) end(_ ?IError) {}

pub fn (mut s NonRecordingSpan) span_context() SpanContext {
	return s.context
}

pub fn (mut s NonRecordingSpan) is_recording() bool {
	return false
}

// SamplerKind is one of OpenTelemetry's samplers, as OTEL_TRACES_SAMPLER
// names them.
pub enum SamplerKind {
	parentbased_always_on
	always_on
	always_off
	traceidratio
	parentbased_always_off
	parentbased_traceidratio
}

// Sampler decides whether a new span's trace is kept.
pub struct Sampler {
pub:
	kind SamplerKind
	// ratio is the share of traces the traceidratio samplers keep, from 0
	// to 1.
	ratio f64 = 1
}

// should_sample decides as OpenTelemetry's samplers do. A parent-based
// sampler follows the parent's decision, and the root sampler decides a
// span without a parent.
pub fn (s Sampler) should_sample(parent SpanContext, trace_id string) bool {
	return match s.kind {
		.always_on {
			true
		}
		.always_off {
			false
		}
		.traceidratio {
			ratio_keeps(s.ratio, trace_id)
		}
		.parentbased_always_on {
			if parent.is_valid() { parent.sampled } else { true }
		}
		.parentbased_always_off {
			if parent.is_valid() { parent.sampled } else { false }
		}
		.parentbased_traceidratio {
			if parent.is_valid() { parent.sampled } else { ratio_keeps(s.ratio, trace_id) }
		}
	}
}

// ratio_keeps is OpenTelemetry's TraceIDRatioBased: the trace ID's last
// eight bytes, shifted right once, below ratio times 2^63.
fn ratio_keeps(ratio f64, trace_id string) bool {
	if ratio >= 1 {
		return true
	}
	if ratio <= 0 || trace_id.len != 32 {
		return false
	}
	low := trace_id[16..].parse_uint(16, 64) or { return false }
	bound := u64(ratio * f64(u64(1) << 63))
	return (low >> 1) < bound
}

// SimpleProcessor exports each span as it ends, as OpenTelemetry's
// syncer: for tests and debugging.
pub struct SimpleProcessor {
mut:
	mu       &sync.Mutex = sync.new_mutex()
	exporter Exporter
	stopped  bool
}

// new_simple_processor returns a processor that exports each span as it
// ends.
pub fn new_simple_processor(exporter Exporter) &SimpleProcessor {
	return &SimpleProcessor{
		exporter: exporter
	}
}

pub fn (mut p SimpleProcessor) on_end(span SpanData) {
	p.mu.lock()
	defer {
		p.mu.unlock()
	}
	if !p.stopped {
		p.exporter.export([span]) or {}
	}
}

pub fn (mut p SimpleProcessor) force_flush() ! {}

pub fn (mut p SimpleProcessor) shutdown() ! {
	p.mu.lock()
	defer {
		p.mu.unlock()
	}
	if p.stopped {
		return
	}
	p.stopped = true
	p.exporter.shutdown()!
}

// BatchProcessor exports spans in batches from a thread of its own, as
// OpenTelemetry's batch span processor: every 5 seconds, or when 512 wait.
// Spans beyond 2048 waiting are dropped.
@[heap]
pub struct BatchProcessor {
mut:
	mu         &sync.Mutex = sync.new_mutex()
	exporter   Exporter
	queue      []SpanData
	stopped    bool
	wake       chan bool = chan bool{cap: 1}
	done       chan bool = chan bool{cap: 1}
	flushes    chan chan bool = chan chan bool{cap: 16}
	running    bool
	max_queue  int           = 2048
	max_batch  int           = 512
	interval   time.Duration = 5 * time.second
}

// new_batch_processor returns a processor that exports batches from a
// thread of its own.
pub fn new_batch_processor(exporter Exporter) &BatchProcessor {
	mut p := &BatchProcessor{
		exporter: exporter
	}
	p.running = true
	spawn p.loop()
	return p
}

pub fn (mut p BatchProcessor) on_end(span SpanData) {
	p.mu.lock()
	if p.stopped || p.queue.len >= p.max_queue {
		p.mu.unlock()
		return
	}
	p.queue << span
	full := p.queue.len >= p.max_batch
	p.mu.unlock()
	if full {
		select {
			p.wake <- true {}
			else {}
		}
	}
}

fn (mut p BatchProcessor) loop() {
	for {
		mut stop := false
		mut reply := chan bool{}
		mut flush := false
		select {
			_ := <-p.wake {}
			r := <-p.flushes {
				reply = r
				flush = true
			}
			_ := <-p.done {
				stop = true
			}
			p.interval.milliseconds() * time.millisecond {}
		}
		p.export_waiting()
		if flush {
			reply <- true
		}
		if stop {
			p.mu.lock()
			p.running = false
			p.mu.unlock()
			return
		}
	}
}

// export_waiting exports every span that waits, a batch at a time.
fn (mut p BatchProcessor) export_waiting() {
	for {
		p.mu.lock()
		if p.queue.len == 0 {
			p.mu.unlock()
			return
		}
		n := if p.queue.len > p.max_batch { p.max_batch } else { p.queue.len }
		batch := p.queue[..n].clone()
		p.queue = p.queue[n..].clone()
		p.mu.unlock()
		p.exporter.export(batch) or {}
	}
}

pub fn (mut p BatchProcessor) force_flush() ! {
	p.mu.lock()
	running := p.running
	p.mu.unlock()
	if !running {
		p.export_waiting()
		return
	}
	reply := chan bool{cap: 1}
	p.flushes <- reply
	_ := <-reply
}

pub fn (mut p BatchProcessor) shutdown() ! {
	p.mu.lock()
	if p.stopped {
		p.mu.unlock()
		return
	}
	p.stopped = true
	p.mu.unlock()
	p.done <- true
	// The loop exports what waits before it returns.
	for _ in 0 .. 3000 {
		p.mu.lock()
		running := p.running
		p.mu.unlock()
		if !running {
			break
		}
		time.sleep(time.millisecond)
	}
	p.export_waiting()
	p.exporter.shutdown()!
}

// MemoryExporter keeps the spans it is given, for tests, as
// OpenTelemetry's tracetest.InMemoryExporter.
@[heap]
pub struct MemoryExporter {
mut:
	mu    &sync.Mutex = sync.new_mutex()
	spans []SpanData
}

// new_memory_exporter returns an exporter that keeps spans in memory.
pub fn new_memory_exporter() &MemoryExporter {
	return &MemoryExporter{}
}

pub fn (mut e MemoryExporter) export(spans []SpanData) ! {
	e.mu.lock()
	e.spans << spans
	e.mu.unlock()
}

pub fn (mut e MemoryExporter) shutdown() ! {}

// spans returns the spans exported so far, in the order they ended.
pub fn (mut e MemoryExporter) spans() []SpanData {
	e.mu.lock()
	defer {
		e.mu.unlock()
	}
	return e.spans.clone()
}

// reset forgets the spans exported so far.
pub fn (mut e MemoryExporter) reset() {
	e.mu.lock()
	e.spans = []
	e.mu.unlock()
}
