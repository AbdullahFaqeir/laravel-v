module web

import laravel.log

// log_handler wraps inner so every record carries what its context gives:
// the trace and span IDs when the request is traced, the request ID, the
// command, job or task's values, and the values of log.with; and so every
// record is an event of the context's span, as the Go port's
// web.LogHandler, for a logger of your own:
//
//	logger := log.new(web.log_handler(log.new_json_handler(os.stdout())))
pub fn log_handler(inner log.Handler) log.Handler {
	return log.new_context_handler(inner, trace_ids: true, span_events: true)
}
