module laravel

import context
import time
import laravel.config
import laravel.httpclient
import laravel.log
import laravel.tracing
import laravel.web

// tracer_scope is the instrumentation scope of the framework's spans.
const tracer_scope = 'laravel'

// Shutdowner is a tracer that exports what waits when the application
// closes, as a Provider does.
pub interface Shutdowner {
mut:
	shutdown() !
}

// start_tracing returns the application's tracer: own, or else a provider
// exporting to the OTLP endpoint that config.tracing names, as the Go
// port's startTracing. Without either, the application starts no spans.
fn start_tracing(cfg &config.Config, logger &log.Logger, own ?tracing.Tracer) ?tracing.Tracer {
	if tracer := own {
		return tracer
	}
	if cfg.tracing.endpoint == '' {
		return none
	}
	exporter := &tracing.OtlpExporter{
		endpoint: cfg.tracing.endpoint
		headers:  cfg.tracing.headers.clone()
		// A failed export is logged with the application's logger, and its
		// spans are dropped.
		failed: fn [logger] (err IError, spans int) {
			logger.warn(context.background(), "tracing spans couldn't be exported", log.attr('error',
				err.msg()), log.attr('spans', spans))
		}
	}
	return tracing.Tracer(tracing.new_provider(
		sampler:    sampler_of(cfg.tracing)
		resource:   service_resource(cfg)
		processors: [tracing.Processor(tracing.new_batch_processor(exporter))]
		scope:      tracer_scope
	))
}

// sampler_of is the sampler OTEL_TRACES_SAMPLER names.
fn sampler_of(t config.Tracing) tracing.Sampler {
	kind := match t.sampler {
		'always_on' { tracing.SamplerKind.always_on }
		'always_off' { tracing.SamplerKind.always_off }
		'traceidratio' { tracing.SamplerKind.traceidratio }
		'parentbased_always_off' { tracing.SamplerKind.parentbased_always_off }
		'parentbased_traceidratio' { tracing.SamplerKind.parentbased_traceidratio }
		else { tracing.SamplerKind.parentbased_always_on }
	}
	return tracing.Sampler{
		kind:  kind
		ratio: t.sampler_ratio
	}
}

// service_resource describes the service: OpenTelemetry's SDK attributes,
// OTEL_RESOURCE_ATTRIBUTES, and service.name from OTEL_SERVICE_NAME, or
// else the resource attributes', or else APP_NAME.
fn service_resource(cfg &config.Config) []tracing.Attr {
	mut attrs := [
		tracing.str_attr('telemetry.sdk.language', 'v'),
		tracing.str_attr('telemetry.sdk.name', 'laravel'),
		tracing.str_attr('telemetry.sdk.version', version),
	]
	mut keys := cfg.tracing.resource_attributes.keys()
	keys.sort()
	for key in keys {
		if key != 'service.name' {
			attrs << tracing.str_attr(key, cfg.tracing.resource_attributes[key] or { '' })
		}
	}
	mut name := cfg.tracing.service_name
	if name == '' {
		name = cfg.tracing.resource_attributes['service.name'] or { '' }
	}
	if name == '' {
		name = cfg.app.name
	}
	attrs << tracing.str_attr('service.name', name)
	return attrs
}

// shut_down_tracing exports the spans that still wait, as the Go port's
// shutDownTracing; the batch processor gives up on a collector that
// doesn't answer.
fn (mut a Application) shut_down_tracing() {
	mut tracer := a.tracer or { return }
	if mut tracer is Shutdowner {
		tracer.shutdown() or {}
	}
}

// is_health_check reports whether a request is for the health route,
// which is neither traced nor logged above debug.
fn (a &Application) is_health_check(r &web.Request) bool {
	return a.health != '' && r.path == a.health && r.method in ['GET', 'HEAD']
}

// start_request_span starts a request's span, inside the trace its
// traceparent names, unless the request is a health check or the reload
// stream, as the Go port's Kernel.startSpan.
fn (a &Application) start_request_span(mut r web.Request, started time.Time) ?tracing.Span {
	if a.is_health_check(r) || a.is_reload_stream(r) {
		return none
	}
	mut tracer := tracing.tracer_of(r.ctx) or { return none }
	mut attrs := tracing.method_attrs(r.method)
	attrs << tracing.str_attr('url.path', r.path)
	ctx := tracing.continue_trace(r.ctx, {
		'traceparent': r.header_value('traceparent')
		'tracestate':  r.header_value('tracestate')
	})
	sctx, span := tracer.start(ctx, tracing.span_method(r.method), .server, started, attrs)
	r.ctx = sctx
	return span
}

// end_request_span names a request's span after its route and ends it
// with the status sent, as the Go port's endSpan: a 5xx marks it as
// failed, with the error the response rendered, or the status.
fn end_request_span(mut span tracing.Span, r &web.Request, res web.Response) {
	span.set(tracing.str_attr('url.scheme', r.scheme))
	span.set(tracing.int_attr('http.response.status_code', res.status))
	route := r.route().uri
	if route != '' {
		span.set_name(tracing.span_method(r.method) + ' ' + route)
		span.set(tracing.str_attr('http.route', route))
	}
	if res.status >= 500 {
		failed := res.cause() or {
			IError(tracing.Failure{
				kind:        res.status.str()
				description: httpclient.status_text(res.status)
			})
		}
		span.end(failed)
		return
	}
	span.end(none)
}

// start_command_span starts a command's span inside the trace that parent
// names, or else TRACEPARENT, unless the command is long-running: the
// spans of a server's requests or a worker's jobs start traces of their
// own, as the Go port's startCommandSpan.
fn (a &Application) start_command_span(ctx context.Context, name string, parent map[string]string) (context.Context, ?tracing.Span) {
	if a.long_running(name) {
		return ctx, none
	}
	mut tracer := tracing.tracer_of(ctx) or { return ctx, none }
	traced := if parent.len > 0 {
		tracing.continue_trace(ctx, parent)
	} else {
		tracing.continue_from_env(ctx)
	}
	sctx, span := tracer.start(traced, name, .internal, time.now(), [])
	return sctx, span
}

// end_command_span ends a command's span with its exit code: one other
// than 0 marks it as failed, with the command's error, as the Go port's
// endCommandSpan.
fn end_command_span(mut span tracing.Span, code int, err ?IError) {
	span.set(tracing.int_attr('process.exit.code', code))
	if code == 0 {
		span.end(none)
		return
	}
	failed := err or {
		IError(tracing.Failure{
			kind:        code.str()
			description: 'exited with code ${code}'
		})
	}
	span.end(failed)
}
