module tracing

import context
import time
import x.json2

fn test_spans_nest_and_export_when_they_end() {
	mut exporter := new_memory_exporter()
	mut provider := with_syncer(exporter)
	ctx := with_tracer(context.background(), provider)
	outer_ctx, mut outer := start(ctx, 'outer', int_attr('post.id', 7))
	inner_ctx, mut inner := start(outer_ctx, 'inner', str_attr('k', 'v'))
	_ = inner_ctx
	inner.end(none)
	outer.set_name('renamed')
	outer.end(error('it broke'))
	spans := exporter.spans()
	assert spans.len == 2
	assert spans[0].name == 'inner'
	assert spans[1].name == 'renamed'
	assert spans[0].parent.span_id == spans[1].context.span_id
	assert spans[0].context.trace_id == spans[1].context.trace_id
	assert spans[1].attr('post.id').as_int() == 7
	assert spans[1].status == .error && spans[1].description == 'it broke'
	assert spans[1].attr('error.type').as_string() == '_OTHER'
	assert !spans[1].parent.is_valid()
}

fn test_without_a_tracer_spans_record_nothing() {
	ctx, mut span := start(context.background(), 'nothing')
	assert !span.span_context().is_valid()
	assert !span_context_of(ctx).is_valid()
	span.end(none)
}

fn test_a_trace_continues_from_a_traceparent() {
	mut exporter := new_memory_exporter()
	mut provider := with_syncer(exporter)
	mut ctx := with_tracer(context.background(), provider)
	ctx = continue_trace(ctx, {
		'traceparent': '00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01'
		'tracestate':  'congo=t61rcWkgMzE'
	})
	sctx, mut span := start(ctx, 'request')
	c := carrier(sctx)
	span.end(none)
	got := exporter.spans()[0]
	assert got.context.trace_id == '4bf92f3577b34da6a3ce929d0e0e4736'
	assert got.parent.span_id == '00f067aa0ba902b7' && got.parent.remote
	assert c['traceparent'] == '00-4bf92f3577b34da6a3ce929d0e0e4736-${got.context.span_id}-01'
	assert c['tracestate'] == 'congo=t61rcWkgMzE'
	for bad in ['', '00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7', '00-00000000000000000000000000000000-00f067aa0ba902b7-01',
		'00-4bf92f3577b34da6a3ce929d0e0e4736-0000000000000000-01', 'ff-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01',
		'00-4BF92F3577B34DA6A3CE929D0E0E4736-00f067aa0ba902b7-01', '00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01-extra'] {
		if _ := parse_traceparent(bad, '') {
			assert false, bad
		}
	}
	assert parse_traceparent('01-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01-extra', '') != none
}

fn test_samplers_follow_their_parent_or_the_trace_id() {
	mut exporter := new_memory_exporter()
	mut provider := new_provider(
		sampler:    Sampler{
			kind:  .parentbased_traceidratio
			ratio: 0
		}
		processors: [Processor(new_simple_processor(exporter))]
	)
	ctx := with_tracer(context.background(), provider)
	_, mut root := start(ctx, 'root')
	root.end(none)
	sampled := continue_trace(ctx, {
		'traceparent': '00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01'
	})
	_, mut kept := start(sampled, 'kept')
	kept.end(none)
	unsampled := continue_trace(ctx, {
		'traceparent': '00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-00'
	})
	_, mut dropped := start(unsampled, 'dropped')
	assert dropped.span_context().is_valid() && !dropped.is_recording()
	dropped.end(none)
	assert exporter.spans().map(it.name) == ['kept']
	assert ratio_keeps(1, 'ffffffffffffffffffffffffffffffff')
	assert ratio_keeps(0.5, '00000000000000000000000000000000')
	assert !ratio_keeps(0.5, '0000000000000000ffffffffffffffff')
}

fn test_the_batch_processor_exports_on_shutdown() {
	mut exporter := new_memory_exporter()
	mut provider := new_provider(processors: [Processor(new_batch_processor(exporter))])
	ctx := with_tracer(context.background(), provider)
	for i in 0 .. 3 {
		_, mut span := start(ctx, 'span ${i}')
		span.end(none)
	}
	assert exporter.spans().len == 0
	provider.shutdown()!
	assert exporter.spans().len == 3
	_, mut late := start(ctx, 'late')
	late.end(none)
	assert exporter.spans().len == 3
}

fn test_untraced_work_starts_traces_of_its_own() {
	mut exporter := new_memory_exporter()
	mut provider := with_syncer(exporter)
	ctx := with_tracer(context.background(), provider)
	outer_ctx, mut outer := start(ctx, 'outer')
	quiet := untraced(outer_ctx)
	assert !span_context_of(quiet).is_valid()
	assert child(quiet) == none
	_, mut own := start(quiet, 'own')
	own.end(none)
	outer.end(none)
	assert !exporter.spans()[0].parent.is_valid()
	_ = time.now()
}

fn test_events_and_summaries() {
	mut exporter := new_memory_exporter()
	mut provider := with_syncer(exporter)
	ctx := with_tracer(context.background(), provider)
	_, mut span := start(ctx, 'work')
	span.add_event('logged', time.now(), [str_attr('level', 'INFO')])
	span.end(Failure{
		kind:        '503'
		description: 'Service Unavailable'
	})
	got := exporter.spans()[0]
	assert got.has_event('logged')
	assert got.attr('error.type').as_string() == '503'
	assert got.description == 'Service Unavailable'
	assert method_attrs('PURGE').map(it.value.as_string()) == ['_OTHER', 'PURGE']
	assert span_method('PURGE') == 'HTTP'
}

fn test_otlp_requests_encode_spans_as_protobuf() {
	span := SpanData{
		name:     'GET /'
		kind:     .server
		context:  SpanContext{
			trace_id: '4bf92f3577b34da6a3ce929d0e0e4736'
			span_id:  '00f067aa0ba902b7'
			sampled:  true
		}
		start:    time.unix(1)
		end:      time.unix(2)
		attrs:    [int_attr('http.response.status_code', 200)]
		resource: [str_attr('service.name', 'Storefront')]
		scope:    'laravel'
	}
	body := encode_export_request([span])
	// ResourceSpans(1) > ScopeSpans(2) > Span(2) holds the trace ID's bytes.
	assert body.hex().contains('4bf92f3577b34da6a3ce929d0e0e4736')
	assert body.bytestr().contains('Storefront')
	assert body.bytestr().contains('http.response.status_code')
}

fn test_json_errors_are_summarized_without_their_input() {
	json2.decode[map[string]int]('{"secret-key": 1') or {
		kind, description := summary(err)
		assert kind == 'json' && description == 'JSON error', '${kind} ${description}'
		return
	}
	assert false, 'the JSON decoded'
}
