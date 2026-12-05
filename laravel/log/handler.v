module log

import context
import encoding.base64
import io
import math
import strings
import sync
import time
import laravel.mime
import laravel.numeric
import laravel.unicode

// Handler writes records, as slog's Handler: enabled says whether a level
// is written at all, with_attrs and with_group return a handler whose
// records carry more attributes or sit inside a group.
pub interface Handler {
	enabled(ctx context.Context, level Level) bool
	handle(ctx context.Context, r Record) !
	with_attrs(attrs []Attr) Handler
	with_group(name string) Handler
}

// The keys of a record's built-in attributes.
pub const time_key = 'time'
pub const level_key = 'level'
pub const message_key = 'msg'

// ReplaceAttr changes or drops (by returning an empty key and Null) each
// attribute a handler writes; groups are the groups the attribute is in.
pub type ReplaceAttr = fn (groups []string, a Attr) Attr

// HandlerOptions are slog's HandlerOptions: the lowest level written (info
// when not given) and a function that rewrites attributes.
@[params]
pub struct HandlerOptions {
pub:
	level        ?Level
	replace_attr ?ReplaceAttr
}

// Output is where a handler writes, shared by the handlers made from it
// with with_attrs and with_group so that their lines don't interleave.
@[heap]
struct Output {
mut:
	w  io.Writer
	mu &sync.Mutex = sync.new_mutex()
}

fn (mut o Output) write_line(line []u8) ! {
	o.mu.lock()
	defer {
		o.mu.unlock()
	}
	mut written := 0
	for written < line.len {
		n := o.w.write(line[written..])!
		if n <= 0 {
			return error('log: short write')
		}
		written += n
	}
}

// CommonHandler is slog's commonHandler: the text and JSON handlers are it
// with json false or true.
@[heap]
struct CommonHandler {
	json bool
	opts HandlerOptions
	out  &Output = unsafe { nil }
mut:
	preformatted_attrs []u8
	group_prefix       string
	groups             []string
	n_open_groups      int
}

// TextHandler writes key=value lines, as slog's TextHandler.
pub struct TextHandler {
	h &CommonHandler = unsafe { nil }
}

// JsonHandler writes JSON lines, as slog's JSONHandler.
pub struct JsonHandler {
	h &CommonHandler = unsafe { nil }
}

// new_text_handler returns a handler that writes records to w as text.
pub fn new_text_handler(w io.Writer, opts HandlerOptions) TextHandler {
	return TextHandler{&CommonHandler{
		json: false
		opts: opts
		out:  &Output{
			w: w
		}
	}}
}

// new_json_handler returns a handler that writes records to w as JSON
// lines.
pub fn new_json_handler(w io.Writer, opts HandlerOptions) JsonHandler {
	return JsonHandler{&CommonHandler{
		json: true
		opts: opts
		out:  &Output{
			w: w
		}
	}}
}

pub fn (h TextHandler) enabled(_ context.Context, level Level) bool {
	return h.h.enabled(level)
}

pub fn (h TextHandler) handle(_ context.Context, r Record) ! {
	h.h.handle(r)!
}

pub fn (h TextHandler) with_attrs(attrs []Attr) Handler {
	return TextHandler{h.h.with_attrs(attrs)}
}

pub fn (h TextHandler) with_group(name string) Handler {
	return TextHandler{h.h.with_group(name)}
}

pub fn (h JsonHandler) enabled(_ context.Context, level Level) bool {
	return h.h.enabled(level)
}

pub fn (h JsonHandler) handle(_ context.Context, r Record) ! {
	h.h.handle(r)!
}

pub fn (h JsonHandler) with_attrs(attrs []Attr) Handler {
	return JsonHandler{h.h.with_attrs(attrs)}
}

pub fn (h JsonHandler) with_group(name string) Handler {
	return JsonHandler{h.h.with_group(name)}
}

fn (h &CommonHandler) clone() &CommonHandler {
	return &CommonHandler{
		json:               h.json
		opts:               h.opts
		preformatted_attrs: h.preformatted_attrs.clone()
		group_prefix:       h.group_prefix
		groups:             h.groups.clone()
		n_open_groups:      h.n_open_groups
		out:                h.out
	}
}

fn (h &CommonHandler) enabled(l Level) bool {
	min_level := h.opts.level or { level_info }
	return l >= min_level
}

fn (h &CommonHandler) attr_sep() string {
	return if h.json { ',' } else { ' ' }
}

fn count_empty_groups(attrs []Attr) int {
	mut n := 0
	for a in attrs {
		if a.value is Group && a.value.attrs.len == 0 {
			n++
		}
	}
	return n
}

fn (h &CommonHandler) with_attrs(attrs []Attr) &CommonHandler {
	// Groups with no attributes don't change the handler.
	if count_empty_groups(attrs) == attrs.len {
		return unsafe { h }
	}
	mut h2 := h.clone()
	mut s := new_state(h2, h2.preformatted_attrs.clone(), '')
	s.prefix.write_string(h.group_prefix)
	if h2.preformatted_attrs.len > 0 {
		s.sep = h.attr_sep()
		if h2.json && h2.preformatted_attrs.last() == `{` {
			s.sep = ''
		}
	}
	pos := s.buf.len
	s.open_groups()
	if !s.append_attrs(attrs) {
		s.buf = s.buf[..pos].clone()
	} else {
		h2.group_prefix = s.prefix.str()
		h2.n_open_groups = h2.groups.len
	}
	h2.preformatted_attrs = s.buf
	return h2
}

fn (h &CommonHandler) with_group(name string) &CommonHandler {
	mut h2 := h.clone()
	h2.groups << name
	return h2
}

fn (h &CommonHandler) handle(r Record) ! {
	mut s := new_state(h, []u8{cap: 256}, '')
	if h.json {
		s.buf << `{`
	}
	state_groups := s.groups.clone()
	s.groups = []string{}
	if _ := h.opts.replace_attr {
		if !r.time.is_zero() {
			s.append_attr(time_attr(time_key, r.time))
		}
		s.append_attr(Attr{level_key, LevelValue{r.level}})
		s.append_attr(string_attr(message_key, r.message))
	} else {
		if !r.time.is_zero() {
			s.append_key(time_key)
			s.append_time(r.time)
		}
		s.append_key(level_key)
		s.append_string(r.level.str())
		s.append_key(message_key)
		s.append_string(r.message)
	}
	s.groups = state_groups
	s.append_non_built_ins(r)
	s.buf << `\n`
	mut out := unsafe { h.out }
	out.write_line(s.buf)!
}

// HandleState is slog's handleState: the line being written.
struct HandleState {
	h &CommonHandler = unsafe { nil }
mut:
	buf    []u8
	sep    string
	prefix strings.Builder
	groups []string
	// replacing records the groups for a ReplaceAttr function.
	replacing bool
}

fn new_state(h &CommonHandler, buf []u8, sep string) HandleState {
	mut s := HandleState{
		h:      h
		buf:    buf
		sep:    sep
		prefix: strings.new_builder(16)
	}
	if _ := h.opts.replace_attr {
		s.replacing = true
		s.groups = h.groups[..h.n_open_groups].clone()
	}
	return s
}

fn (mut s HandleState) append_non_built_ins(r Record) {
	pfa := s.h.preformatted_attrs
	if pfa.len > 0 {
		s.buf << s.sep.bytes()
		s.buf << pfa
		s.sep = s.h.attr_sep()
		if s.h.json && pfa.last() == `{` {
			s.sep = ''
		}
	}
	mut n_open_groups := s.h.n_open_groups
	if r.attrs.len > 0 {
		s.prefix.write_string(s.h.group_prefix)
		pos := s.buf.len
		s.open_groups()
		n_open_groups = s.h.groups.len
		mut empty := true
		for a in r.attrs {
			if s.append_attr(a) {
				empty = false
			}
		}
		if empty {
			s.buf = s.buf[..pos].clone()
			n_open_groups = s.h.n_open_groups
		}
	}
	if s.h.json {
		for _ in 0 .. n_open_groups {
			s.buf << `}`
		}
		s.buf << `}`
	}
}

fn (mut s HandleState) open_groups() {
	for name in s.h.groups[s.h.n_open_groups..] {
		s.open_group(name)
	}
}

fn (mut s HandleState) open_group(name string) {
	if s.h.json {
		s.append_key(name)
		s.buf << `{`
		s.sep = ''
	} else {
		s.prefix.write_string(name)
		s.prefix.write_u8(`.`)
	}
	if s.replacing {
		s.groups << name
	}
}

fn (mut s HandleState) close_group(name string) {
	if s.h.json {
		s.buf << `}`
	} else {
		text := s.prefix.str()
		s.prefix = strings.new_builder(16)
		s.prefix.write_string(text[..text.len - name.len - 1])
	}
	s.sep = s.h.attr_sep()
	if s.replacing && s.groups.len > 0 {
		s.groups.delete_last()
	}
}

fn (mut s HandleState) append_attrs(attrs []Attr) bool {
	mut non_empty := false
	for a in attrs {
		if s.append_attr(a) {
			non_empty = true
		}
	}
	return non_empty
}

// prefix_text reads the key prefix without emptying it.
fn (mut s HandleState) prefix_text() string {
	text := s.prefix.str()
	s.prefix.write_string(text)
	return text
}

fn (mut s HandleState) append_attr(given Attr) bool {
	mut a := given
	if rep := s.h.opts.replace_attr {
		if a.value !is Group {
			a = rep(s.groups.clone(), a)
		}
	}
	if a.is_empty() {
		return false
	}
	if a.value is Group {
		attrs := a.value.attrs
		if attrs.len > 0 {
			pos := s.buf.len
			if a.key != '' {
				s.open_group(a.key)
			}
			if !s.append_attrs(attrs) {
				// As in slog, a group that wrote nothing stays open in the
				// text prefix and the group list.
				s.buf = s.buf[..pos].clone()
				return false
			}
			if a.key != '' {
				s.close_group(a.key)
			}
		}
	} else {
		s.append_key(a.key)
		s.append_value(a.value)
	}
	return true
}

fn (mut s HandleState) append_error(e string) {
	s.append_string('!ERROR:${e}')
}

fn (mut s HandleState) append_key(key string) {
	s.buf << s.sep.bytes()
	prefix := s.prefix_text()
	if prefix.len > 0 {
		s.append_string(prefix + key)
	} else {
		s.append_string(key)
	}
	s.buf << if s.h.json { `:` } else { `=` }
	s.sep = s.h.attr_sep()
}

fn (mut s HandleState) append_string(str string) {
	if s.h.json {
		s.buf << `"`
		append_escaped_json_string(mut s.buf, str)
		s.buf << `"`
	} else if needs_quoting(str) {
		s.buf << mime.go_quote(str).bytes()
	} else {
		s.buf << str.bytes()
	}
}

fn (mut s HandleState) append_value(v Value) {
	if s.h.json {
		s.append_json_value(v)
	} else {
		s.append_text_value(v)
	}
}

fn (mut s HandleState) append_time(t time.Time) {
	if s.h.json {
		y := t.year
		if y < 0 || y >= 10000 {
			s.append_error('time.Time year outside of range [0,9999]')
		}
		s.buf << `"`
		s.buf << rfc3339_nano(t).bytes()
		s.buf << `"`
	} else {
		s.buf << rfc3339_millis(t).bytes()
	}
}

fn (mut s HandleState) append_text_value(v Value) {
	match v {
		string { s.append_string(v) }
		time.Time { s.append_time(v) }
		Error { s.append_string(v.msg) }
		Json { s.append_string(v.text) }
		LevelValue { s.append_string(v.level.str()) }
		Null { s.append_string('<nil>') }
		Bytes { s.buf << mime.go_quote(v.data.bytestr()).bytes() }
		Group { s.buf << Value(v).text().bytes() }
		i64 { s.buf << v.str().bytes() }
		u64 { s.buf << v.str().bytes() }
		f64 { s.buf << numeric.format_float(v, `g`, 64).bytes() }
		bool { s.buf << v.str().bytes() }
		Duration { s.buf << duration_text(v.d).bytes() }
	}
}

fn (mut s HandleState) append_json_value(v Value) {
	match v {
		string {
			s.append_string(v)
		}
		i64 {
			s.buf << v.str().bytes()
		}
		u64 {
			s.buf << v.str().bytes()
		}
		f64 {
			if math.is_nan(v) || math.is_inf(v, 0) {
				s.append_error('json: unsupported value: ${numeric.format_float(v, `g`, 64)}')
			} else {
				s.buf << numeric.format_json_float(v, 64).bytes()
			}
		}
		bool {
			s.buf << v.str().bytes()
		}
		Duration {
			s.buf << i64(v.d).str().bytes()
		}
		time.Time {
			s.append_time(v)
		}
		Error {
			s.append_string(v.msg)
		}
		Json {
			s.buf << v.json.bytes()
		}
		LevelValue {
			s.buf << `"`
			s.buf << v.level.str().bytes()
			s.buf << `"`
		}
		Null {
			s.buf << 'null'.bytes()
		}
		Bytes {
			s.buf << `"`
			s.buf << base64.encode(v.data).bytes()
			s.buf << `"`
		}
		Group {
			s.buf << `{`
			for i, a in v.attrs {
				if i > 0 {
					s.buf << `,`
				}
				s.buf << `"`
				append_escaped_json_string(mut s.buf, a.key)
				s.buf << '":'.bytes()
				s.append_json_value(a.value)
			}
			s.buf << `}`
		}
	}
}

// needs_quoting is slog's: an empty string, or one with a space, an equals
// sign, a quote, a character that isn't safe in JSON, invalid UTF-8 or a
// rune that is a space or doesn't print.
fn needs_quoting(s string) bool {
	if s.len == 0 {
		return true
	}
	mut i := 0
	for i < s.len {
		b := s[i]
		if b < 0x80 {
			if b != `\\` && (b == ` ` || b == `=` || !safe_set(b)) {
				return true
			}
			i++
			continue
		}
		r, size := decode_rune(s, i)
		if r == 0xfffd || is_space(r) || !unicode.is_print(r) {
			return true
		}
		i += size
	}
	return false
}

// safe_set is slog's safeSet: the ASCII bytes a JSON string holds as they
// are, which are all printable ones but " and \, and DEL.
fn safe_set(b u8) bool {
	return (b >= 0x20 && b != `"` && b != `\\` && b < 0x80)
}

fn is_space(r rune) bool {
	if r <= 0xff {
		return r in [`\t`, `\n`, `\v`, `\f`, `\r`, ` `, 0x85, 0xa0]
	}
	return r == 0x1680 || (r >= 0x2000 && r <= 0x200a) || r == 0x2028 || r == 0x2029
		|| r == 0x202f || r == 0x205f || r == 0x3000
}

// decode_rune decodes the UTF-8 rune at s[i] as Go does, giving 0xfffd and
// 1 for a byte that doesn't start a valid rune.
fn decode_rune(s string, i int) (rune, int) {
	c0 := s[i]
	if c0 < 0x80 {
		return rune(c0), 1
	}
	mut n := 0
	mut min := u32(0)
	mut r := u32(0)
	if c0 >= 0xc2 && c0 <= 0xdf {
		n, min, r = 2, 0x80, u32(c0 & 0x1f)
	} else if c0 >= 0xe0 && c0 <= 0xef {
		n, min, r = 3, 0x800, u32(c0 & 0x0f)
	} else if c0 >= 0xf0 && c0 <= 0xf4 {
		n, min, r = 4, 0x10000, u32(c0 & 0x07)
	} else {
		return 0xfffd, 1
	}
	if i + n > s.len {
		return 0xfffd, 1
	}
	for k in 1 .. n {
		c := s[i + k]
		if c & 0xc0 != 0x80 {
			return 0xfffd, 1
		}
		r = (r << 6) | u32(c & 0x3f)
	}
	if r < min || r > 0x10ffff || (r >= 0xd800 && r <= 0xdfff) {
		return 0xfffd, 1
	}
	return rune(r), n
}

const hex_digits = '0123456789abcdef'

// append_escaped_json_string is slog's: JSON escapes, � for invalid
// UTF-8 and   and   escaped.
fn append_escaped_json_string(mut buf []u8, s string) {
	mut start := 0
	mut i := 0
	for i < s.len {
		b := s[i]
		if b < 0x80 {
			if safe_set(b) || b == 0x7f {
				i++
				continue
			}
			if start < i {
				buf << s[start..i].bytes()
			}
			buf << `\\`
			match b {
				`\\`, `"` {
					buf << b
				}
				`\n` {
					buf << `n`
				}
				`\r` {
					buf << `r`
				}
				`\t` {
					buf << `t`
				}
				else {
					buf << 'u00'.bytes()
					buf << hex_digits[b >> 4]
					buf << hex_digits[b & 0xf]
				}
			}
			i++
			start = i
			continue
		}
		c, size := decode_rune(s, i)
		if c == 0xfffd && size == 1 {
			if start < i {
				buf << s[start..i].bytes()
			}
			buf << '\\ufffd'.bytes()
			i += size
			start = i
			continue
		}
		if c == 0x2028 || c == 0x2029 {
			if start < i {
				buf << s[start..i].bytes()
			}
			buf << '\\u202'.bytes()
			buf << hex_digits[c & 0xf]
			i += size
			start = i
			continue
		}
		i += size
	}
	if start < s.len {
		buf << s[start..].bytes()
	}
}

// offset_of returns how far a time's zone is from UTC, in seconds.
fn offset_of(t time.Time) int {
	if !t.is_local {
		return 0
	}
	wall := time.new(
		year:   t.year
		month:  t.month
		day:    t.day
		hour:   t.hour
		minute: t.minute
		second: t.second
	)
	return int(wall.unix() - t.unix())
}

fn zone_text(offset int) string {
	if offset == 0 {
		return 'Z'
	}
	sign := if offset < 0 { '-' } else { '+' }
	abs := if offset < 0 { -offset } else { offset }
	return '${sign}${abs / 3600:02}:${(abs % 3600) / 60:02}'
}

fn date_time_text(t time.Time) string {
	return '${t.year:04}-${t.month:02}-${t.day:02}T${t.hour:02}:${t.minute:02}:${t.second:02}'
}

// rfc3339_millis writes a time as slog's text handler does:
// 2006-01-02T15:04:05.000Z07:00, cut (not rounded) to milliseconds.
pub fn rfc3339_millis(t time.Time) string {
	return '${date_time_text(t)}.${t.nanosecond / 1_000_000:03}${zone_text(offset_of(t))}'
}

// rfc3339_nano writes a time as Go's time.RFC3339Nano: the fraction of a
// second without its trailing zeros.
pub fn rfc3339_nano(t time.Time) string {
	mut frac := ''
	if t.nanosecond > 0 {
		frac = '.' + '${t.nanosecond:09}'.trim_right('0')
	}
	return '${date_time_text(t)}${frac}${zone_text(offset_of(t))}'
}

// MultiHandler is slog's: it hands each record to every handler that
// writes its level.
pub struct MultiHandler {
	handlers []Handler
}

// new_multi_handler returns a handler that writes through all handlers.
pub fn new_multi_handler(handlers ...Handler) MultiHandler {
	return MultiHandler{handlers}
}

pub fn (h MultiHandler) enabled(ctx context.Context, level Level) bool {
	for x in h.handlers {
		if x.enabled(ctx, level) {
			return true
		}
	}
	return false
}

pub fn (h MultiHandler) handle(ctx context.Context, r Record) ! {
	mut errs := []string{}
	for x in h.handlers {
		if x.enabled(ctx, r.level) {
			x.handle(ctx, r.clone()) or { errs << err.msg() }
		}
	}
	if errs.len > 0 {
		return error(errs.join('\n'))
	}
}

pub fn (h MultiHandler) with_attrs(attrs []Attr) Handler {
	return MultiHandler{h.handlers.map(it.with_attrs(attrs))}
}

pub fn (h MultiHandler) with_group(name string) Handler {
	return MultiHandler{h.handlers.map(it.with_group(name))}
}

// DiscardHandler writes nothing.
pub struct DiscardHandler {}

pub fn (h DiscardHandler) enabled(_ context.Context, _ Level) bool {
	return false
}

pub fn (h DiscardHandler) handle(_ context.Context, _ Record) ! {}

pub fn (h DiscardHandler) with_attrs(_ []Attr) Handler {
	return h
}

pub fn (h DiscardHandler) with_group(_ string) Handler {
	return h
}

// LineWriter is an io.Writer that hands each write to a function, such as
// one that keeps the lines of a test.
pub struct LineWriter {
	write_fn fn (line string) = unsafe { nil }
}

// line_writer returns a writer that calls write with each line.
pub fn line_writer(write fn (line string)) &LineWriter {
	return &LineWriter{write}
}

pub fn (mut w LineWriter) write(buf []u8) !int {
	w.write_fn(buf.bytestr())
	return buf.len
}

// utc returns the same instant in UTC, as Go's Time.UTC does.
pub fn utc(t time.Time) time.Time {
	if !t.is_local {
		return t
	}
	return time.unix_nanosecond(t.unix(), t.nanosecond)
}
