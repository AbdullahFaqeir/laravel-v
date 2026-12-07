module config

fn test_tracing_reads_open_telemetrys_variables() {
	mut env := new_env({
		'OTEL_EXPORTER_OTLP_ENDPOINT':       'http://localhost:4318/'
		'OTEL_EXPORTER_OTLP_HEADERS':        'x-api-key=shared,x-team=storefront'
		'OTEL_EXPORTER_OTLP_TRACES_HEADERS': 'x-sentry-auth=sentry%20sentry_key%3Dabc, x-api-key=traces'
		'OTEL_SERVICE_NAME':                 'storefront'
		'OTEL_RESOURCE_ATTRIBUTES':          'deployment.environment.name=production'
		'OTEL_TRACES_SAMPLER':               'ParentBased_TraceIDRatio'
		'OTEL_TRACES_SAMPLER_ARG':           '0.1'
	})
	got := from_env(mut env).tracing
	assert got.endpoint == 'http://localhost:4318/v1/traces'
	assert got.headers == {
		'x-api-key':     'traces'
		'x-team':        'storefront'
		'x-sentry-auth': 'sentry sentry_key=abc'
	}
	assert got.service_name == 'storefront'
	assert got.resource_attributes == {
		'deployment.environment.name': 'production'
	}
	assert got.sampler == 'parentbased_traceidratio'
	assert got.sampler_ratio == 0.1
	assert env.problems().len == 0
}

fn test_traces_are_exported_to_the_configured_endpoint_unless_they_are_disabled() {
	base := 'http://localhost:4318'
	traces := 'https://o1.ingest.us.sentry.io/api/2/integration/otlp/v1/traces'
	cases := [
		[map[string]string{}, {
			'want': ''
		}],
		[{
			'OTEL_EXPORTER_OTLP_ENDPOINT': base
		}, {
			'want': base + '/v1/traces'
		}],
		[{
			'OTEL_EXPORTER_OTLP_ENDPOINT':        base
			'OTEL_EXPORTER_OTLP_TRACES_ENDPOINT': traces
		}, {
			'want': traces
		}],
		[{
			'OTEL_EXPORTER_OTLP_ENDPOINT': base
			'OTEL_SDK_DISABLED':           'true'
		}, {
			'want': ''
		}],
		[{
			'OTEL_EXPORTER_OTLP_ENDPOINT': base
			'OTEL_TRACES_EXPORTER':        'none'
		}, {
			'want': ''
		}],
		[{
			'OTEL_EXPORTER_OTLP_ENDPOINT': base
			'OTEL_TRACES_EXPORTER':        'otlp'
		}, {
			'want': base + '/v1/traces'
		}],
	]
	for c in cases {
		mut env := new_env(c[0])
		got := from_env(mut env).tracing.endpoint
		assert got == c[1]['want'], '${c[0]}'
	}
}

fn test_invalid_tracing_settings_are_reported() {
	mut env := new_env({
		'OTEL_EXPORTER_OTLP_ENDPOINT': 'localhost:4318'
		'OTEL_EXPORTER_OTLP_HEADERS':  'x-api-key'
		'OTEL_TRACES_SAMPLER':         'sometimes'
		'OTEL_TRACES_SAMPLER_ARG':     '10'
	})
	got := from_env(mut env).tracing
	assert got.endpoint == '' && got.sampler == 'parentbased_always_on' && got.sampler_ratio == 1
	problems := env.problems().join('\n')
	for name in ['OTEL_EXPORTER_OTLP_ENDPOINT', 'OTEL_EXPORTER_OTLP_HEADERS', 'OTEL_TRACES_SAMPLER',
		'OTEL_TRACES_SAMPLER_ARG'] {
		assert problems.contains(name + ' is set to'), problems
	}
}
