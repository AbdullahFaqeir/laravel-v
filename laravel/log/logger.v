module log

import context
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
	}
}

// Logger writes records through its handler, as slog's Logger.
@[heap]
pub struct Logger {
	handler Handler = DiscardHandler{}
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
	return new(l.handler.with_attrs(attrs))
}

// with_group returns a logger whose later attributes sit in a group.
pub fn (l &Logger) with_group(name string) &Logger {
	if name == '' {
		return unsafe { l }
	}
	return new(l.handler.with_group(name))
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
