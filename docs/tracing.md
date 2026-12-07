# Tracing

- [Introduction](#introduction)
- [Configuration](#configuration)
- [What Is Traced](#what-is-traced)
- [Your Own Spans](#your-own-spans)
- [What Spans Never Hold](#what-spans-never-hold)
- [Testing](#testing)

<a name="introduction"></a>
## Introduction

`laravel.tracing` is an OpenTelemetry SDK written in V. With an endpoint
set, the application traces its requests, jobs, commands and the work
inside them, and exports the spans over OTLP to any OpenTelemetry
collector or backend.

<a name="configuration"></a>
## Configuration

| Variable | What it sets |
| --- | --- |
| `OTEL_EXPORTER_OTLP_ENDPOINT` | Where spans go, with `/v1/traces` added |
| `OTEL_EXPORTER_OTLP_TRACES_ENDPOINT` | The full traces endpoint |
| `OTEL_EXPORTER_OTLP_HEADERS` | Headers to send, such as an API key |
| `OTEL_SERVICE_NAME` | The service's name |
| `OTEL_RESOURCE_ATTRIBUTES` | More resource attributes |
| `OTEL_TRACES_SAMPLER`, `OTEL_TRACES_SAMPLER_ARG` | The standard samplers (`parentbased_always_on`) |
| `OTEL_SDK_DISABLED` | `true` turns tracing off |

Without an endpoint the application starts no spans. Spans are exported
in the background in batches; an export that fails is logged as a
warning, and closing the application exports what waits.

<a name="what-is-traced"></a>
## What Is Traced

Requests (`GET /users/{user}`), commands, job attempts, scheduled tasks,
ticks, background work, workflow runs and steps are spans. Inside them,
outgoing HTTP requests (one span per attempt, each sending its own
`traceparent`), database statements and transactions, cache operations,
Redis commands, and mail and SMS sends are spans too.

An incoming `traceparent` is continued; a job continues the span that
dispatched it, and the next job of a chain the job before it. Lines
logged inside a span are its events, and JSON log lines carry `trace_id`
and `span_id`.

<a name="your-own-spans"></a>
## Your Own Spans

```v
ctx, mut span := tracing.start(r, 'PopularPosts', tracing.int_attr('user.id', user.id))
posts := popular_posts(ctx, user) or {
	span.end(err)
	return web.fail(err)
}
span.end(none)
```

`tracing.start` makes a child of the span the context holds. A span ends
with its error, which marks it failed with the error's summary, or with
`none`.

<a name="what-spans-never-hold"></a>
## What Spans Never Hold

A statement's `db.query.text` has its literals replaced, an outgoing
URL's query values are `REDACTED`, and spans never hold bound values,
command arguments, cached values, email addresses, subjects, bodies,
phone numbers or texts. The framework's errors summarize themselves
without what they could quote, such as `database error 42P01` or `HTTP
404`.

<a name="testing"></a>
## Testing

A memory exporter keeps each span as it ends:

```v
exporter := tracing.new_memory_exporter()
client := laraveltest.new(laravel.Options{
	...bootstrap.options()
	tracer: tracing.with_syncer(exporter)
})
```
