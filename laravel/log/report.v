module log

import context

const reporter_key = 'laravel.log.reporter'

// Reporter is how the application reports the errors that are its fault,
// besides logging them: the hooks of `laravel.Options.errors`, as the Go
// port's kernel reports errors. The application's context carries it, so
// a job, a scheduled task or a command that fails reports as a request
// does.
pub struct Reporter {
pub:
	// fault reports whether err is the application's fault, and so is
	// reported: a server error, as web.is_fault decides.
	fault fn (err IError) bool = unsafe { nil }
	// ignore reports whether a fault goes unreported.
	ignore fn (err IError) bool = unsafe { nil }
	// report runs after a fault is logged, to send it elsewhere, such as
	// to an error tracker.
	report fn (ctx context.Context, err IError) = unsafe { nil }
}

// with_reporter returns a copy of ctx whose errors reporter reports.
pub fn with_reporter(ctx context.Context, reporter &Reporter) context.Context {
	return context.with_value(ctx, reporter_key, context.Any(reporter))
}

// reporter_from returns the reporter of the application ctx carries.
pub fn reporter_from(ctx context.Context) ?&Reporter {
	v := ctx.value(reporter_key)?
	if v is &Reporter {
		return v
	}
	return none
}

// reports reports whether err is reported: a fault the application
// doesn't ignore.
// reports reports whether ctx's reporter reports err: always, without one.
pub fn reports(ctx context.Context, err IError) bool {
	reporter := reporter_from(ctx) or { return true }
	return reporter.reports(err)
}

pub fn (r &Reporter) reports(err IError) bool {
	if r.fault != unsafe { nil } && !r.fault(err) {
		return false
	}
	return r.ignore == unsafe { nil } || !r.ignore(err)
}

// hook passes err, once it is logged, to the application's report hook.
pub fn (r &Reporter) hook(ctx context.Context, err IError) {
	if r.report != unsafe { nil } {
		r.report(ctx, err)
	}
}

// report logs err with logger at the error level, with attrs, as the
// application ctx carries reports the errors that are its fault, and
// passes it to the application's report hook: an error that isn't a
// fault, or that the application ignores, isn't reported at all. Without
// an application, err is only logged.
pub fn report(ctx context.Context, logger &Logger, err IError, attrs ...Attr) {
	// The line's span event holds the error's summary, not its message.
	line_ctx := with_logged_error(ctx, err)
	reporter := reporter_from(ctx) or {
		logger.error(line_ctx, err.msg(), ...attrs)
		return
	}
	if !reporter.reports(err) {
		return
	}
	logger.error(line_ctx, err.msg(), ...attrs)
	reporter.hook(ctx, err)
}
