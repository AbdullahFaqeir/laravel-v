module config

import net.urllib
import strconv

// Tracing holds the OpenTelemetry OTLP trace exporter's settings, read
// from the standard OTEL_* variables, as the Go port's config.Tracing.
pub struct Tracing {
pub mut:
	// endpoint is the full OTLP HTTP URL traces are exported to, or ''
	// to export none: OTEL_EXPORTER_OTLP_TRACES_ENDPOINT, or else
	// OTEL_EXPORTER_OTLP_ENDPOINT with /v1/traces. It is empty when
	// OTEL_SDK_DISABLED is true or OTEL_TRACES_EXPORTER is none.
	endpoint string
	// headers go with every export, such as an API key, from
	// OTEL_EXPORTER_OTLP_HEADERS and then OTEL_EXPORTER_OTLP_TRACES_HEADERS
	// (x-api-key=secret,x-team=storefront).
	headers map[string]string
	// service_name names the service, from OTEL_SERVICE_NAME; without it,
	// service.name of resource_attributes, or else APP_NAME.
	service_name string
	// resource_attributes describe the service, from
	// OTEL_RESOURCE_ATTRIBUTES (deployment.environment.name=production).
	resource_attributes map[string]string
	// sampler is OTEL_TRACES_SAMPLER: always_on, always_off,
	// traceidratio, parentbased_always_on (the default),
	// parentbased_always_off or parentbased_traceidratio.
	sampler string = 'parentbased_always_on'
	// sampler_ratio is the share of traces the traceidratio samplers keep,
	// from OTEL_TRACES_SAMPLER_ARG: 1 keeps every trace, 0.1 one in ten.
	sampler_ratio f64 = 1
}

fn tracing_from_env(mut env Env) Tracing {
	mut headers := env.value('OTEL_EXPORTER_OTLP_HEADERS', map[string]string{}, parse_key_values)
	traces_headers := env.value('OTEL_EXPORTER_OTLP_TRACES_HEADERS', map[string]string{},
		parse_key_values)
	for name, value in traces_headers {
		headers[name] = value
	}
	return Tracing{
		endpoint:            traces_endpoint(mut env)
		headers:             headers
		service_name:        env.string('OTEL_SERVICE_NAME', '')
		resource_attributes: env.value('OTEL_RESOURCE_ATTRIBUTES', map[string]string{},
			parse_key_values)
		sampler:             env.value('OTEL_TRACES_SAMPLER', 'parentbased_always_on', parse_sampler)
		sampler_ratio:       env.value('OTEL_TRACES_SAMPLER_ARG', 1.0, parse_ratio)
	}
}

fn traces_endpoint(mut env Env) string {
	if env.bool('OTEL_SDK_DISABLED', false)
		|| env.string('OTEL_TRACES_EXPORTER', 'otlp').to_lower() == 'none' {
		return ''
	}
	traces := env.value('OTEL_EXPORTER_OTLP_TRACES_ENDPOINT', '', parse_endpoint)
	if traces != '' {
		return traces
	}
	base := env.value('OTEL_EXPORTER_OTLP_ENDPOINT', '', parse_endpoint)
	if base != '' {
		return base.trim_right('/') + '/v1/traces'
	}
	return ''
}

fn parse_endpoint(value string) !string {
	u := urllib.parse(value) or {
		return error("isn't an http or https URL, such as http://localhost:4318")
	}
	if u.host == '' || (u.scheme != 'http' && u.scheme != 'https') {
		return error("isn't an http or https URL, such as http://localhost:4318")
	}
	return value
}

// parse_key_values reads OpenTelemetry's lists of percent-encoded pairs,
// such as x-api-key=secret,x-team=storefront.
fn parse_key_values(value string) !map[string]string {
	mut pairs := map[string]string{}
	for pair in value.split(',') {
		if pair.trim_space() == '' {
			continue
		}
		if !pair.contains('=') {
			return error("isn't a list of key=value pairs, such as x-api-key=secret")
		}
		key := pair.all_before('=').trim_space()
		raw := pair.all_after('=').trim_space()
		decoded := urllib.path_unescape(raw) or {
			return error("isn't a list of key=value pairs, such as x-api-key=secret")
		}
		if key == '' {
			return error("isn't a list of key=value pairs, such as x-api-key=secret")
		}
		pairs[key] = decoded
	}
	return pairs
}

fn parse_sampler(value string) !string {
	sampler := value.to_lower()
	if sampler in ['always_on', 'always_off', 'traceidratio', 'parentbased_always_on',
		'parentbased_always_off', 'parentbased_traceidratio'] {
		return sampler
	}
	return error("isn't a sampler: always_on, always_off, traceidratio, parentbased_always_on, parentbased_always_off, or parentbased_traceidratio")
}

fn parse_ratio(value string) !f64 {
	ratio := strconv.atof64(value) or { return error("isn't a number from 0 to 1") }
	if ratio < 0 || ratio > 1 {
		return error("isn't a number from 0 to 1")
	}
	return ratio
}
