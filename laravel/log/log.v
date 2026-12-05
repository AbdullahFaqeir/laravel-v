// Module log writes structured log records, as Go's log/slog does for the
// Go port: a Logger hands each record to a Handler, which writes it as
// text (key=value pairs) or as a JSON line. The context carries values
// that every record logged with it includes, such as a request's id.
module log

import context
import strconv
import strings
import sync
import time

// Level is how important a record is.
pub enum Level {
	debug = -4
	info  = 0
	warn  = 4
	error = 8
}

// str returns the level's name as slog writes it: DEBUG, INFO, WARN, ERROR.
pub fn (l Level) str() string {
	return match l {
		.debug { 'DEBUG' }
		.info { 'INFO' }
		.warn { 'WARN' }
		.error { 'ERROR' }
	}
}

// parse_level reads a level's name in any case: debug, info, warn or
// warning, error.
pub fn parse_level(name string) !Level {
	return match name.to_lower() {
		'debug' { Level.debug }
		'info' { Level.info }
		'warn', 'warning' { Level.warn }
		'error' { Level.error }
		else { error('log: "${name}" isn\'t a level: debug, info, warn or error') }
	}
}

// Value is a value a record holds.
pub type Value = bool | f64 | i64 | string | time.Time

// Attr is one key and value of a record.
pub struct Attr {
pub:
	key   string
	value Value
}

// attr makes an attribute of a key and a value.
pub fn attr(key string, value Value) Attr {
	return Attr{
		key:   key
		value: value
	}
}

// Record is one thing that happened.
pub struct Record {
pub:
	time    time.Time
	level   Level
	message string
	attrs   []Attr
}

// Handler writes records.
pub interface Handler {
	enabled(level Level) bool
mut:
	handle(ctx context.Context, record Record) !
}

// Logger writes records through its handler.
@[heap]
pub struct Logger {
mut:
	handler Handler
}

// new returns a logger that writes through handler.
pub fn new(handler Handler) &Logger {
	return &Logger{
		handler: handler
	}
}

// enabled reports whether the logger writes records of a level.
pub fn (l &Logger) enabled(level Level) bool {
	return l.handler.enabled(level)
}

// log writes a record, with the values the context carries after attrs.
pub fn (mut l Logger) log(ctx context.Context, level Level, message string, attrs ...Attr) {
	if !l.handler.enabled(level) {
		return
	}
	mut all := attrs.clone()
	all << attrs_of(ctx)
	l.handler.handle(ctx, Record{
		time:    time.now()
		level:   level
		message: message
		attrs:   all
	}) or {}
}

pub fn (mut l Logger) debug(ctx context.Context, message string, attrs ...Attr) {
	l.log(ctx, .debug, message, ...attrs)
}

pub fn (mut l Logger) info(ctx context.Context, message string, attrs ...Attr) {
	l.log(ctx, .info, message, ...attrs)
}

pub fn (mut l Logger) warn(ctx context.Context, message string, attrs ...Attr) {
	l.log(ctx, .warn, message, ...attrs)
}

pub fn (mut l Logger) error(ctx context.Context, message string, attrs ...Attr) {
	l.log(ctx, .error, message, ...attrs)
}

// Writer takes each line a handler writes.
pub type Writer = fn (line string)

// TextHandler writes a record as slog's TextHandler does:
// `time=… level=DEBUG msg=query sql="select 1" duration_ms=0.25`.
@[heap]
pub struct TextHandler {
	minimum Level
	write   Writer = unsafe { nil }
mut:
	mu &sync.Mutex = sync.new_mutex()
}

// text_handler returns a handler that writes text lines of records at
// minimum or above.
pub fn text_handler(write Writer, minimum Level) &TextHandler {
	return &TextHandler{
		minimum: minimum
		write:   write
	}
}

pub fn (h &TextHandler) enabled(level Level) bool {
	return int(level) >= int(h.minimum)
}

pub fn (mut h TextHandler) handle(_ context.Context, r Record) ! {
	mut b := strings.new_builder(128)
	b.write_string('time=')
	b.write_string(format_time(r.time))
	b.write_string(' level=')
	b.write_string(r.level.str())
	b.write_string(' msg=')
	b.write_string(text_value(r.message))
	for a in r.attrs {
		b.write_u8(` `)
		b.write_string(text_value(a.key))
		b.write_u8(`=`)
		b.write_string(match a.value {
			string { text_value(a.value) }
			bool { a.value.str() }
			i64 { a.value.str() }
			f64 { format_float(a.value) }
			time.Time { format_time(a.value) }
		})
	}
	b.write_u8(`\n`)
	line := b.str()
	h.mu.lock()
	h.write(line)
	h.mu.unlock()
}

// JsonHandler writes a record as a JSON line, as slog's JSONHandler does.
@[heap]
pub struct JsonHandler {
	minimum Level
	write   Writer = unsafe { nil }
mut:
	mu &sync.Mutex = sync.new_mutex()
}

// json_handler returns a handler that writes JSON lines of records at
// minimum or above.
pub fn json_handler(write Writer, minimum Level) &JsonHandler {
	return &JsonHandler{
		minimum: minimum
		write:   write
	}
}

pub fn (h &JsonHandler) enabled(level Level) bool {
	return int(level) >= int(h.minimum)
}

pub fn (mut h JsonHandler) handle(_ context.Context, r Record) ! {
	mut b := strings.new_builder(128)
	b.write_string('{"time":')
	b.write_string(json_string(format_time(r.time)))
	b.write_string(',"level":')
	b.write_string(json_string(r.level.str()))
	b.write_string(',"msg":')
	b.write_string(json_string(r.message))
	for a in r.attrs {
		b.write_u8(`,`)
		b.write_string(json_string(a.key))
		b.write_u8(`:`)
		b.write_string(match a.value {
			string { json_string(a.value) }
			bool { a.value.str() }
			i64 { a.value.str() }
			f64 { format_float(a.value) }
			time.Time { json_string(format_time(a.value)) }
		})
	}
	b.write_string('}\n')
	line := b.str()
	h.mu.lock()
	h.write(line)
	h.mu.unlock()
}

// format_time writes a time as slog does: RFC 3339 with milliseconds.
fn format_time(t time.Time) string {
	return t.format_rfc3339()
}

// format_float writes a float as Go's strconv 'g' with the fewest digits.
fn format_float(f f64) string {
	text := strconv.f64_to_str_l(f)
	return if text.ends_with('.0') { text[..text.len - 2] } else { text }
}

// text_value quotes a text value as slog's TextHandler does: when it is
// empty, or holds a space, an equals sign, a quote or a character that
// doesn't print.
fn text_value(s string) string {
	if s == '' {
		return '""'
	}
	for r in s.runes() {
		if r == ` ` || r == `=` || r == `"` || r < ` ` || r == 0x7f {
			return quote(s)
		}
	}
	return s
}

// quote writes text as Go's strconv.Quote does for the characters a log
// holds.
fn quote(s string) string {
	mut b := strings.new_builder(s.len + 2)
	b.write_u8(`"`)
	for r in s.runes() {
		match r {
			`"` { b.write_string('\\"') }
			`\\` { b.write_string('\\\\') }
			`\n` { b.write_string('\\n') }
			`\r` { b.write_string('\\r') }
			`\t` { b.write_string('\\t') }
			else {
				if r < ` ` || r == 0x7f {
					b.write_string('\\x' + '${u8(r):02x}')
				} else {
					b.write_string(r.str())
				}
			}
		}
	}
	b.write_u8(`"`)
	return b.str()
}

fn json_string(s string) string {
	mut b := strings.new_builder(s.len + 2)
	b.write_u8(`"`)
	for r in s.runes() {
		match r {
			`"` { b.write_string('\\"') }
			`\\` { b.write_string('\\\\') }
			`\n` { b.write_string('\\n') }
			`\r` { b.write_string('\\r') }
			`\t` { b.write_string('\\t') }
			else {
				if r < ` ` {
					b.write_string('\\u00${u8(r):02x}')
				} else {
					b.write_string(r.str())
				}
			}
		}
	}
	b.write_u8(`"`)
	return b.str()
}

const attrs_key = 'laravel.log.attrs'

// Logged holds the values a context gives its records.
struct Logged {
	attrs []Attr
}

// with returns a copy of ctx whose records include attrs, after the ones
// it already gives; a key given again replaces its value.
pub fn with(ctx context.Context, attrs ...Attr) context.Context {
	mut all := attrs_of(ctx).filter(fn [attrs] (a Attr) bool {
		return !attrs.any(it.key == a.key)
	})
	all << attrs
	return context.with_value(ctx, attrs_key, context.Any(&Logged{
		attrs: all
	}))
}

// without returns a copy of ctx whose records leave out keys.
pub fn without(ctx context.Context, keys ...string) context.Context {
	kept := attrs_of(ctx).filter(it.key !in keys)
	return context.with_value(ctx, attrs_key, context.Any(&Logged{
		attrs: kept
	}))
}

// attrs_of returns the values a context gives its records.
pub fn attrs_of(ctx context.Context) []Attr {
	v := ctx.value(attrs_key) or { return []Attr{} }
	if v is &Logged {
		return v.attrs
	}
	return []Attr{}
}

// value_of returns one value a context gives its records.
pub fn value_of(ctx context.Context, key string) ?Value {
	for a in attrs_of(ctx) {
		if a.key == key {
			return a.value
		}
	}
	return none
}
