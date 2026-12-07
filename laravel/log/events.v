module log

import context
import laravel.tracing

const logged_error_key = 'laravel.log.logged_error'
const local_only_key = 'laravel.log.local_only'
const log_event_key = 'laravel.log.event'
const double_quoted_key = 'laravel.log.double_quoted_strings'

// with_double_quoted_strings returns a copy of ctx for a line whose sql
// field is a dialect's, such as MySQL's, whose double quotes write
// strings, so its span event's SQL is sanitized as that dialect's.
pub fn with_double_quoted_strings(ctx context.Context) context.Context {
	return context.with_value(ctx, double_quoted_key, context.Any(true))
}

@[heap]
struct LoggedError {
	err IError
}

// with_logged_error returns a copy of ctx for a framework line whose
// message holds err's message, so that its span event holds err's
// summary instead while the line keeps the whole message, as the Go
// port's telemetry.LoggingError.
pub fn with_logged_error(ctx context.Context, err IError) context.Context {
	return context.with_value(ctx, logged_error_key, context.Any(&LoggedError{
		err: err
	}))
}

// local_only returns a copy of ctx for framework lines that show content,
// such as the log mail transport's preview of an email, which reach the
// application's logs but aren't span events, as the Go port's
// telemetry.LocalOnly.
pub fn local_only(ctx context.Context) context.Context {
	return context.with_value(ctx, local_only_key, context.Any(true))
}

// is_framework reports whether the framework logged a record: one whose
// logger names a package of the framework's (laravel/db, laravel/sms),
// as the Go port tells by the caller's package. A record from the
// application, or from a logger that names no package, is the
// application's.
pub fn (r Record) is_framework() bool {
	return r.package == 'laravel' || r.package.starts_with('laravel/')
}

// framework_fields are the fields that the framework's lines export as
// span event attributes: IDs, counts, durations, statuses and names, as
// the Go port's. Other fields, such as an email's addresses or a text
// message's text, stay in the application's logs.
const framework_fields = ['action', 'asset', 'attachments', 'attempt', 'batch', 'callback', 'channel',
	'channels', 'dialect', 'duration_ms', 'error', 'event', 'exit_code', 'id', 'job', 'key', 'location',
	'mailable', 'mailer', 'method', 'path', 'program', 'queue', 'reason', 'route', 'sender', 'socket',
	'socket_id', 'spans', 'sql', 'stack', 'status', 'step', 'store']

// add_log_event records a record as an event of ctx's span, once, as the
// Go port's telemetry.AddLogEvent: the event is named after the message
// and has the record's level and attributes, flattened under group. A
// framework line exports only the fields that can't hold content, with
// its SQL sanitized and its errors summarized; one marked local_only
// isn't an event at all. It returns a copy of ctx that marks the record as
// recorded, so a handler further in doesn't record it again.
pub fn add_log_event(ctx context.Context, r Record, group string, pre []tracing.Attr) context.Context {
	if _ := ctx.value(log_event_key) {
		return ctx
	}
	mut span := tracing.span_of(ctx) or { return ctx }
	if !span.is_recording() {
		return ctx
	}
	marked := context.with_value(ctx, log_event_key, context.Any(true))
	framework := r.is_framework()
	if framework {
		if local := ctx.value(local_only_key) {
			if local is bool && local {
				return marked
			}
		}
	}
	mut message := r.message
	if framework {
		if logged := ctx.value(logged_error_key) {
			if logged is &LoggedError {
				_, description := tracing.summary(logged.err)
				message = message.replace(logged.err.msg(), description)
			}
		}
	}
	mut attrs := []tracing.Attr{cap: 1 + pre.len + r.attrs.len}
	attrs << tracing.str_attr('level', r.level.str())
	attrs << pre
	mut double_quoted := false
	if dq := ctx.value(double_quoted_key) {
		double_quoted = dq is bool && dq
	}
	for a in r.attrs {
		if framework {
			exported := framework_field(a, double_quoted) or { continue }
			append_event_attr(mut attrs, group, exported)
		} else {
			append_event_attr(mut attrs, group, a)
		}
	}
	span.add_event(message, r.time, attrs)
	return marked
}

// framework_field returns the attribute that a framework line's attr
// exports, or none when it exports none.
fn framework_field(a Attr, double_quoted bool) ?Attr {
	value := resolve(a.value)
	// An error is always exported, as its summary.
	if value is Error {
		return Attr{a.key, Value(if value.summary != '' { value.summary } else { value.msg })}
	}
	if a.key !in framework_fields {
		return none
	}
	if a.key == 'sql' {
		// SQL is read as PostgreSQL's and SQLite's, whose double quotes
		// name identifiers, unless the line says otherwise.
		text, ok := tracing.sanitize_sql(value.text(), double_quoted)
		if !ok {
			return none
		}
		return Attr{a.key, Value(text)}
	}
	return Attr{a.key, value}
}

fn resolve(v Value) Value {
	return v
}

// event_attrs converts attributes to span event attributes under prefix,
// flattening groups with dotted keys, as the Go port's EventAttrs.
pub fn event_attrs(prefix string, attrs []Attr) []tracing.Attr {
	mut out := []tracing.Attr{cap: attrs.len}
	for a in attrs {
		append_event_attr(mut out, prefix, a)
	}
	return out
}

// join_group appends name to a dotted group prefix.
pub fn join_group(prefix string, name string) string {
	if prefix == '' {
		return name
	}
	if name == '' {
		return prefix
	}
	return prefix + '.' + name
}

fn append_event_attr(mut out []tracing.Attr, prefix string, a Attr) {
	if a.key == '' && a.value is Null {
		return
	}
	if a.value is Group {
		next := join_group(prefix, a.key)
		for member in a.value.attrs {
			append_event_attr(mut out, next, member)
		}
		return
	}
	key := if prefix != '' { prefix + '.' + a.key } else { a.key }
	out << tracing.str_attr(key, a.value.text())
}
