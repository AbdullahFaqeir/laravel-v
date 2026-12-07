module laravel

import context
import io
import os
import sync
import time
import laravel.cloud
import laravel.config
import laravel.log
import laravel.tracing
import laravel.terminal

// new_logger returns the logger of an application without one of its own,
// as the Go port's newLogger: it writes to each channel LOG_CHANNEL lists.
// Text lines on standard error and standard output show requests as short
// lines in the local environment. JSON channels and laravel-cloud-socket
// write JSON lines with UTC times, lowercase levels, "message" in place of
// "msg", and log.with values under "context". It returns the outputs that
// close closes, and the channels that are wrong, which it leaves out.
fn new_logger(cfg &config.Config, root string) (&log.Logger, &LogOutputs, []string) {
	mut text_handlers := []log.Handler{}
	mut json_handlers := []log.Handler{}
	mut outputs := &LogOutputs{}
	mut errs := []string{}
	mut listed := map[string]bool{}
	for channel in cfg.log.channels {
		format := if channel.format != '' { channel.format } else { cfg.log.format }
		mut w := ?io.Writer(none)
		mut fd := -1
		if listed[channel.name] {
			errs << 'log: the ${channel.name} channel is listed twice'
		} else if channel.name == 'laravel-cloud-socket' {
			// The channel writes JSON whatever the format.
			writer := new_cloud_writer(cfg.cloud.socket)
			outputs.cloud = writer
			json_handlers << channel_levels(cfg, channel, new_json_log_handler(writer,
				min_level(cfg, channel)))
		} else if format != 'text' && format != 'json' {
			errs << 'log: the ${channel.name} channel\'s format is "${format}", which isn\'t text or json'
		} else if channel.name == 'stderr' {
			w = io.Writer(&FileWriter{
				fd: 2
			})
			fd = 2
		} else if channel.name == 'stdout' {
			w = io.Writer(&FileWriter{
				fd: 1
			})
			fd = 1
		} else if channel.name == 'daily' {
			dir := os.join_path(root, 'storage', 'logs')
			files := &DailyFiles{
				dir:  dir
				days: cfg.log.days
			}
			outputs.files = files
			os.mkdir_all(dir) or {
				errs << 'log: log files can\'t be written in ${dir}: ${err.msg()}'
			}
			w = io.Writer(files)
		} else {
			errs << 'log: "${channel.name}" isn\'t a log channel: stderr, stdout, daily, or laravel-cloud-socket'
		}
		listed[channel.name] = true
		writer := w or { continue }
		mut handler := log.Handler(log.DiscardHandler{})
		if format == 'json' {
			handler = new_json_log_handler(writer, min_level(cfg, channel))
		} else {
			handler = log.new_text_handler(writer, level: min_level(cfg, channel))
			if cfg.app.env == config.local && channel.name != 'daily' {
				colors := if fd >= 0 { terminal.detect(fd) } else { terminal.Colors.plain }
				handler = RequestLines{handler, writer, colors}
			}
		}
		handler = channel_levels(cfg, channel, handler)
		if channel.name != 'daily' {
			handler = ConsoleChannel{handler}
		}
		if format == 'json' {
			json_handlers << handler
		} else {
			text_handlers << handler
		}
	}
	mut branches := []log.Handler{}
	if text_handlers.len > 0 {
		branches << log.new_context_handler(log.new_multi_handler(...text_handlers))
	}
	if json_handlers.len > 0 {
		branches << log.new_context_handler(log.new_multi_handler(...json_handlers),
			group_context: true
			trace_ids:     true
		)
	}
	return log.new(log.new_multi_handler(...branches)), outputs, errs
}

// FileWriter writes to standard error or standard output.
pub struct FileWriter {
	fd int
}

fn (mut w FileWriter) write(buf []u8) !int {
	if w.fd == 2 {
		// Lines go above a command's progress bars, not through them.
		mut above := terminal.stderr
		return above.write(buf)
	}
	mut f := if w.fd == 1 { os.stdout() } else { os.stderr() }
	n := f.write(buf)!
	f.flush()
	return n
}

// new_json_log_handler returns a JSON handler with UTC times, lowercase
// level names and "message" in place of "msg".
fn new_json_log_handler(w io.Writer, level log.Level) log.Handler {
	return log.new_json_handler(w, level: level, replace_attr: replace_json_attr)
}

fn replace_json_attr(groups []string, attr log.Attr) log.Attr {
	if groups.len > 0 {
		return attr
	}
	match attr.key {
		log.time_key {
			if attr.value is time.Time {
				return log.time_attr(log.time_key, log.utc(attr.value))
			}
		}
		log.level_key {
			if attr.value is log.LevelValue {
				return log.string_attr(log.level_key, level_name(attr.value.level))
			}
		}
		log.message_key {
			return log.Attr{'message', attr.value}
		}
		else {}
	}
	return attr
}

// level_name returns the lowercase name a JSON line gives a level.
fn level_name(level log.Level) string {
	return if level < log.level_info {
		'debug'
	} else if level < log.level_warn {
		'info'
	} else if level < log.level_error {
		'warning'
	} else {
		'error'
	}
}

// channel_level returns the channel's own level, or else the configured
// one.
fn channel_level(cfg &config.Config, channel config.LogChannel) log.Level {
	return channel.level or { cfg.log.level }
}

// min_level returns the lowest level the channel writes: its own, or a
// lower one that a package's override asks for.
fn min_level(cfg &config.Config, channel config.LogChannel) log.Level {
	mut lowest := channel_level(cfg, channel)
	for _, lvl in cfg.log.levels {
		if lvl < lowest {
			lowest = lvl
		}
	}
	return lowest
}

// channel_levels filters the channel's records by its level and the
// packages' overrides, when there are some.
fn channel_levels(cfg &config.Config, channel config.LogChannel, handler log.Handler) log.Handler {
	if cfg.log.levels.len == 0 {
		return handler
	}
	return PackageLevels{handler, channel_level(cfg, channel), cfg.log.levels.clone()}
}

// LogOutputs are what close closes: the daily files and the writer to
// Laravel Cloud's socket.
@[heap]
pub struct LogOutputs {
mut:
	files &DailyFiles  = unsafe { nil }
	cloud &CloudWriter = unsafe { nil }
}

fn (mut o LogOutputs) close() []string {
	mut errs := []string{}
	if o.cloud != unsafe { nil } {
		o.cloud.close() or { errs << err.msg() }
	}
	if o.files != unsafe { nil } {
		o.files.close()
	}
	return errs
}

// DailyFiles writes to a file for each day in dir, such as
// laravel-2026-11-12.log, and removes the oldest beyond the newest days of
// them.
@[heap]
pub struct DailyFiles {
	dir  string
	days int
mut:
	mu   &sync.Mutex = sync.new_mutex()
	day  string
	file ?os.File
}

fn (mut d DailyFiles) write(buf []u8) !int {
	d.mu.lock()
	defer {
		d.mu.unlock()
	}
	day := time.now().ymmdd()
	if day != d.day || d.file == none {
		d.open(day)!
	}
	mut f := d.file or { return error('log: no daily file') }
	n := f.write(buf)!
	f.flush()
	return n
}

fn (mut d DailyFiles) open(day string) ! {
	if mut f := d.file {
		f.close()
		d.file = none
	}
	d.file = os.open_append(os.join_path(d.dir, 'laravel-${day}.log'))!
	d.day = day
	if d.days > 0 {
		// Dates sort by name, so the oldest files come first.
		mut old := (os.ls(d.dir) or { []string{} }).filter(is_daily_name(it))
		old.sort()
		if old.len > d.days {
			for name in old[..old.len - d.days] {
				os.rm(os.join_path(d.dir, name)) or {}
			}
		}
	}
}

// is_daily_name reports whether a file name is laravel-YYYY-MM-DD.log.
fn is_daily_name(name string) bool {
	if name.len != 'laravel-2026-01-01.log'.len || !name.starts_with('laravel-')
		|| !name.ends_with('.log') {
		return false
	}
	date := name[8..18]
	for i, c in date {
		if i == 4 || i == 7 {
			if c != `-` {
				return false
			}
		} else if !c.is_digit() {
			return false
		}
	}
	return true
}

// close closes the day's file; a later line opens it again.
fn (mut d DailyFiles) close() {
	d.mu.lock()
	defer {
		d.mu.unlock()
	}
	if mut f := d.file {
		f.close()
	}
	d.file = none
}

// new_request_lines returns a handler that writes request logs to w as
// short lines and passes other records to inner, as the local
// environment's text channels do.
pub fn new_request_lines(inner log.Handler, w io.Writer, colors terminal.Colors) RequestLines {
	return RequestLines{inner, w, colors}
}

// new_package_levels returns a handler that passes on records at base
// and above, or at their package's level in overrides.
pub fn new_package_levels(inner log.Handler, base log.Level, overrides map[string]log.Level) PackageLevels {
	return PackageLevels{inner, base, overrides}
}

// RequestLines writes the request log as short lines, such as
// `GET     200  /users/7  1.5ms`, and passes every other record on.
pub struct RequestLines {
	inner  log.Handler
	w      io.Writer
	colors terminal.Colors
}

pub fn (h RequestLines) enabled(ctx context.Context, level log.Level) bool {
	return h.inner.enabled(ctx, level)
}

pub fn (h RequestLines) handle(ctx context.Context, r log.Record) ! {
	// The message is METHOD PATH STATUS, and a path may hold spaces.
	method := r.message.all_before(' ')
	rest := if r.message.contains(' ') { r.message.all_after(' ') } else { '' }
	last := rest.last_index(' ') or { 0 }
	path := rest[..if last > 0 { last } else { 0 }]
	mut status := i64(0)
	mut duration := -1.0
	for a in r.attrs {
		if a.key == 'status' && a.value is i64 {
			status = a.value
		} else if a.key == 'duration_ms' && a.value is f64 {
			duration = a.value
		}
	}
	if r.level > log.level_info || status == 0 || duration < 0 || path == '' {
		return h.inner.handle(ctx, r)
	}
	tone := match status / 100 {
		2 { terminal.Tone.success }
		3 { terminal.Tone.info }
		4 { terminal.Tone.warning }
		5 { terminal.Tone.error }
		else { terminal.Tone.info }
	}
	elapsed := terminal.elapsed(time.Duration(i64(duration * f64(time.millisecond))))
	line := '${terminal.Tone.accent.paint(pad_right(method, 7), h.colors)} ${tone.paint(status.str(),
		h.colors)}  ${path}  ${terminal.Tone.muted.paint(elapsed, h.colors)}\n'
	mut w := h.w
	w.write(line.bytes())!
}

fn pad_right(s string, n int) string {
	return if s.len >= n { s } else { s + ' '.repeat(n - s.len) }
}

pub fn (h RequestLines) with_attrs(attrs []log.Attr) log.Handler {
	return RequestLines{h.inner.with_attrs(attrs), h.w, h.colors}
}

// with_group returns the wrapped handler's group, since the request log's
// attributes would be in it.
pub fn (h RequestLines) with_group(name string) log.Handler {
	return h.inner.with_group(name)
}

const printed_key = 'laravel.printed'

// ConsoleChannel leaves out the report of a command's failure, whose error
// the console prints on the same terminal; the daily files keep it.
pub struct ConsoleChannel {
	inner log.Handler
}

pub fn (h ConsoleChannel) enabled(ctx context.Context, level log.Level) bool {
	return h.inner.enabled(ctx, level)
}

pub fn (h ConsoleChannel) handle(ctx context.Context, r log.Record) ! {
	if r.level >= log.level_error && ctx.value(printed_key) != none {
		return
	}
	return h.inner.handle(ctx, r)
}

pub fn (h ConsoleChannel) with_attrs(attrs []log.Attr) log.Handler {
	return ConsoleChannel{h.inner.with_attrs(attrs)}
}

pub fn (h ConsoleChannel) with_group(name string) log.Handler {
	return ConsoleChannel{h.inner.with_group(name)}
}

// PackageLevels filters records by the package that logged them when
// LOG_LEVEL sets levels for packages, such as "sms=debug". V can't see
// the caller of a function, so a package names itself with
// Logger.in_package; a record from no package has the base level.
pub struct PackageLevels {
	inner     log.Handler
	base      log.Level
	overrides map[string]log.Level
}

pub fn (h PackageLevels) enabled(ctx context.Context, level log.Level) bool {
	return h.inner.enabled(ctx, level)
}

pub fn (h PackageLevels) handle(ctx context.Context, r log.Record) ! {
	if r.level < package_level(r.package, h.base, h.overrides) {
		return
	}
	return h.inner.handle(ctx, r)
}

pub fn (h PackageLevels) with_attrs(attrs []log.Attr) log.Handler {
	return PackageLevels{h.inner.with_attrs(attrs), h.base, h.overrides}
}

pub fn (h PackageLevels) with_group(name string) log.Handler {
	return PackageLevels{h.inner.with_group(name), h.base, h.overrides}
}

// package_level returns the level a record of pkg needs: the most specific
// override, by the full path or its trailing segments (such as "sms" or
// "app/orders"), or else base.
fn package_level(pkg string, base log.Level, overrides map[string]log.Level) log.Level {
	if pkg == '' {
		return base
	}
	if lvl := overrides[pkg] {
		return lvl
	}
	mut need, mut longest := base, 0
	for pattern, lvl in overrides {
		if pattern.len > longest && pkg.ends_with('/' + pattern) {
			need, longest = lvl, pattern.len
		}
	}
	return need
}

// The most log lines kept while Laravel Cloud's socket is slow or away,
// and the longest close waits for them to go.
const max_pending_cloud_lines = 10_000
const cloud_flush_timeout = 5 * time.second

// CloudWriter sends JSON log lines to Laravel Cloud's socket from a thread
// of its own, so a slow socket never holds up the code that logged. Lines
// that come while the buffer is full are dropped, with one notice on
// standard error until a line is buffered again.
@[heap]
pub struct CloudWriter {
	address string
mut:
	pending  chan []u8
	done     chan bool
	mu       &sync.Mutex = sync.new_mutex()
	closed   bool
	dropping bool
	socket   &cloud.Socket = unsafe { nil }
}

fn new_cloud_writer(address string) &CloudWriter {
	mut w := &CloudWriter{
		address: address
		pending: chan []u8{cap: max_pending_cloud_lines}
		done:    chan bool{cap: 1}
		socket:  cloud.new_socket(address)
	}
	spawn w.run()
	return w
}

fn (mut w CloudWriter) run() {
	mut dropping := false
	for {
		line := <-w.pending or { break }
		w.socket.send(line) or {
			if !dropping && !w.socket.is_closed() {
				dropping = true
				eprintln('Laravel Cloud: EVENTS_DROPPED ${w.address} can\'t be written: ${err.msg()}')
			}
			continue
		}
		dropping = false
	}
	w.done <- true
}

fn (mut w CloudWriter) write(buf []u8) !int {
	line := buf.clone()
	w.mu.lock()
	if w.closed {
		w.mu.unlock()
		return buf.len
	}
	select {
		w.pending <- line {
			w.dropping = false
			w.mu.unlock()
		}
		else {
			notify := !w.dropping
			w.dropping = true
			w.mu.unlock()
			if notify {
				eprintln('Laravel Cloud: EVENTS_DROPPED ${w.address} log buffer is full')
			}
		}
	}
	return buf.len
}

// close stops taking lines, waits up to five seconds for the buffered ones
// to be sent or dropped, and closes the connection.
fn (mut w CloudWriter) close() ! {
	w.mu.lock()
	if !w.closed {
		w.closed = true
		w.pending.close()
	}
	w.mu.unlock()
	select {
		_ := <-w.done {}
		cloud_flush_timeout {}
	}
	w.socket.close()
}

// min_base_level returns the lowest level of the channels, as the Go
// port's minBaseLevel.
fn min_base_level(cfg &config.Config) log.Level {
	if cfg.log.channels.len == 0 {
		return cfg.log.level
	}
	mut lowest := channel_level(cfg, cfg.log.channels[0])
	for channel in cfg.log.channels[1..] {
		lvl := channel_level(cfg, channel)
		if lvl < lowest {
			lowest = lvl
		}
	}
	return lowest
}

// SpanEvents records every record the logger handles as an event of the
// context's span, once, whichever channels and log handlers write it, as
// the Go port's spanEvents. With package levels, a record its package's
// level leaves out isn't an event either.
pub struct SpanEvents {
	inner     log.Handler
	base      log.Level
	overrides map[string]log.Level
	group     string
	attrs     []tracing.Attr
}

pub fn (h SpanEvents) enabled(ctx context.Context, level log.Level) bool {
	return h.inner.enabled(ctx, level)
}

pub fn (h SpanEvents) handle(ctx context.Context, r log.Record) ! {
	mut traced := ctx
	if h.overrides.len == 0 || r.level >= package_level(r.package, h.base, h.overrides) {
		traced = log.add_log_event(ctx, r, h.group, h.attrs)
	}
	h.inner.handle(traced, r)!
}

pub fn (h SpanEvents) with_attrs(attrs []log.Attr) log.Handler {
	mut events := h.attrs.clone()
	events << log.event_attrs(h.group, attrs)
	return SpanEvents{
		...h
		inner: h.inner.with_attrs(attrs)
		attrs: events
	}
}

pub fn (h SpanEvents) with_group(name string) log.Handler {
	if name == '' {
		return h
	}
	return SpanEvents{
		...h
		inner: h.inner.with_group(name)
		group: log.join_group(h.group, name)
	}
}
