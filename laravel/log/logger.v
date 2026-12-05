module log

import context
import os
import sync
import time

// Record is one thing that happened: when, how important, a message and
// attributes.
pub struct Record {
pub:
	time    time.Time
	level   Level
	message string
pub mut:
	attrs []Attr
	// package is the package that logged the record, when its logger
	// names one (Logger.in_package), for levels by package.
	package string
}

// new_record returns a record, as slog.NewRecord does.
pub fn new_record(t time.Time, level Level, message string) Record {
	return Record{
		time:    t
		level:   level
		message: message
	}
}

// add_attrs appends attributes to the record, leaving out empty groups
// as slog does.
pub fn (mut r Record) add_attrs(attrs ...Attr) {
	for a in attrs {
		if a.value is Group && a.value.attrs.len == 0 {
			continue
		}
		r.attrs << a
	}
}

// clone returns a copy whose attributes can change apart from r's.
pub fn (r Record) clone() Record {
	return Record{
		time:    r.time
		level:   r.level
		message: r.message
		attrs:   r.attrs.clone()
		package: r.package
	}
}

// Logger writes records through its handler, as slog's Logger.
@[heap]
pub struct Logger {
	handler Handler = DiscardHandler{}
	package string
}

// new returns a logger that writes through handler.
pub fn new(handler Handler) &Logger {
	return &Logger{
		handler: handler
	}
}

// discard returns a logger that writes nothing.
pub fn discard() &Logger {
	return new(DiscardHandler{})
}

// handler returns the logger's handler.
pub fn (l &Logger) handler() Handler {
	return l.handler
}

// with returns a logger whose records all carry attrs.
pub fn (l &Logger) with(attrs ...Attr) &Logger {
	if attrs.len == 0 {
		return unsafe { l }
	}
	return &Logger{
		handler: l.handler.with_attrs(attrs)
		package: l.package
	}
}

// in_package returns a logger whose records come from a package, such as
// "app/orders" or "laravel/db", which LOG_LEVEL can give a level of its
// own ("info,app/orders=debug"). Go finds the package from the caller;
// V can't, so a package names itself.
pub fn (l &Logger) in_package(pkg string) &Logger {
	return &Logger{
		handler: l.handler
		package: pkg
	}
}

// with_group returns a logger whose later attributes sit in a group.
pub fn (l &Logger) with_group(name string) &Logger {
	if name == '' {
		return unsafe { l }
	}
	return &Logger{
		handler: l.handler.with_group(name)
		package: l.package
	}
}

// enabled reports whether the logger writes records of a level.
pub fn (l &Logger) enabled(ctx context.Context, level Level) bool {
	return l.handler.enabled(ctx, level)
}

// log writes a record at a level, with attrs, when the handler writes
// that level.
pub fn (l &Logger) log(ctx context.Context, level Level, message string, attrs ...Attr) {
	if !l.handler.enabled(ctx, level) {
		return
	}
	mut r := new_record(time.now(), level, message)
	r.package = l.package
	r.add_attrs(...attrs)
	l.handler.handle(ctx, r) or {}
}

pub fn (l &Logger) debug(ctx context.Context, message string, attrs ...Attr) {
	l.log(ctx, level_debug, message, ...attrs)
}

pub fn (l &Logger) info(ctx context.Context, message string, attrs ...Attr) {
	l.log(ctx, level_info, message, ...attrs)
}

pub fn (l &Logger) warn(ctx context.Context, message string, attrs ...Attr) {
	l.log(ctx, level_warn, message, ...attrs)
}

pub fn (l &Logger) error(ctx context.Context, message string, attrs ...Attr) {
	l.log(ctx, level_error, message, ...attrs)
}

// DefaultBox holds the default logger, which code logs with when its
// context carries no application.
@[heap]
struct DefaultBox {
mut:
	mu     &sync.RwMutex = sync.new_rwmutex()
	logger &Logger       = unsafe { nil }
}

const default_box = &DefaultBox{}

// set_default makes logger the default logger, as slog.SetDefault does;
// an application does this when it runs.
pub fn set_default(logger &Logger) {
	mut b := unsafe { default_box }
	b.mu.lock()
	b.logger = logger
	b.mu.unlock()
}

// default_logger returns the default logger: the one set_default set, or
// one that writes info and above to standard error as text.
pub fn default_logger() &Logger {
	mut b := unsafe { default_box }
	b.mu.rlock()
	l := b.logger
	b.mu.runlock()
	if l != unsafe { nil } {
		return l
	}
	return new(new_text_handler(&StderrWriter{}))
}

// StderrWriter writes to standard error.
pub struct StderrWriter {}

pub fn (mut w StderrWriter) write(buf []u8) !int {
	mut f := os.stderr()
	return f.write(buf)
}

const logger_key = 'laravel.log.logger'

// with_logger returns a copy of ctx that carries a logger.
pub fn with_logger(ctx context.Context, logger &Logger) context.Context {
	return context.with_value(ctx, logger_key, context.Any(logger))
}

// from returns the logger of the application ctx carries, or the default
// logger: log.from(r).info(r, 'Order placed.', log.attr('order', id)).
pub fn from(ctx context.Context) &Logger {
	v := ctx.value(logger_key) or { return default_logger() }
	if v is &Logger {
		return v
	}
	return default_logger()
}
