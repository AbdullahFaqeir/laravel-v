module mail

import context
import laravel.log
import laravel.tracing

// Transport delivers rendered emails, such as through an email provider's
// API. Laravel's are log, resend and failover; Options.mailers and
// Registrar.mailer add others, by name.
pub interface Transport {
mut:
	send(ctx context.Context, email &Email) !
}

// LogTransport writes each email to the log in place of sending it, for
// development: the addresses, subject and text body at the info level, and
// the HTML body at the debug level.
pub struct LogTransport {
pub:
	// logger is the log to write to; the context's when it's nil.
	logger &log.Logger = unsafe { nil }
}

pub fn (mut t LogTransport) send(given context.Context, email &Email) ! {
	// The lines show the email, so they reach the logs but no span.
	ctx := log.local_only(given)
	logger := if isnil(t.logger) { log.from(ctx).in_package('laravel/mail') } else { t.logger }
	logger.info(ctx, 'mail logged', log.attr('id', email.id), log.attr('from', email.from.str()),
		log.attr('to', address_list(email.to)), log.attr('cc', address_list(email.cc)),
		log.attr('bcc', address_list(email.bcc)), log.attr('subject', email.subject),
		log.int_attr('attachments', email.attachments.len), log.attr('text', email.text))
	if email.html != '' {
		logger.debug(ctx, 'mail logged html', log.attr('id', email.id), log.attr('html',
			email.html))
	}
}

struct NamedTransport {
	name string
mut:
	transport Transport
}

// Failover sends through each of its mailers in turn until one sends.
struct Failover {
	logger &log.Logger = unsafe { nil }
mut:
	mailers []NamedTransport
}

fn (mut f Failover) send(ctx context.Context, email &Email) ! {
	mut failures := []MailerFailure{}
	for mut mailer in f.mailers {
		mailer.transport.send(ctx, email) or {
			mut c := ctx
			if c.err() !is none {
				return err
			}
			f.logger.warn(ctx, 'the ${mailer.name} mailer failed, so the failover mailer is trying the next one',
				log.attr('id', email.id), log.err('error', err))
			failures << MailerFailure{
				mailer: mailer.name
				cause:  err
			}
			continue
		}
		return
	}
	return FailoverError{
		failures: failures
	}
}

// MailerFailure is one mailer's failure in the failover mailer.
pub struct MailerFailure {
pub:
	mailer string
	cause  IError
}

// FailoverError is the failover mailer's error when every mailer failed:
// each one's error, in the order it tried them.
pub struct FailoverError {
	Error
pub:
	failures []MailerFailure
}

pub fn (e FailoverError) msg() string {
	return e.failures.map('the ${it.mailer} mailer: ${it.cause.msg()}').join('\n')
}

// RejectedError reports that an email provider's API refused an email
// with a status other than 2xx.
pub struct RejectedError {
	Error
pub:
	// provider names the provider, such as Resend.
	provider string
	// status is the HTTP status the provider answered with.
	status int
	// message describes the provider's rejection.
	message string
}

pub fn (e RejectedError) msg() string {
	return e.message
}

pub fn (e RejectedError) code() int {
	return e.status
}

// permanent reports whether sending again can't succeed, which is so for
// a 4xx status other than 408, 409 and 429.
pub fn (e RejectedError) permanent() bool {
	return e.status >= 400 && e.status < 500 && e.status !in [408, 409, 429]
}

// SendError is a mailer that didn't send an email, with the transport's
// error as its cause.
pub struct SendError {
	Error
pub:
	mailer string
	cause  IError
}

pub fn (e SendError) msg() string {
	return "mail: the ${e.mailer} mailer didn't send the email: ${e.cause.msg()}"
}

// unwrap is the error's cause.
pub fn (e SendError) unwrap() IError {
	return e.cause
}

// trace_summary describes the rejection by its provider and status, never
// the provider's message, which may repeat an address.
pub fn (e RejectedError) trace_summary() tracing.TraceSummary {
	provider := if e.provider != '' { e.provider } else { 'the provider' }
	return tracing.TraceSummary{e.status.str(), '${provider} rejected the email with HTTP ${e.status}'}
}
