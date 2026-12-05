module log

import context
import encoding.base64
import math
import time
import x.json2
import laravel.numeric

// Hidden values ride the context into queued jobs, as the Go port's
// log.WithHidden: they are never logged, and a job reads them back with
// hidden. Each is kept as JSON, so it reads back the same in the request
// and in the job.
//
// This file writes and reads its JSON itself, and doesn't import the
// template engine's JSON: importing laravel.jinja here changes how V 0.5
// resolves `$if T is Value` in laravel.db's generic functions.
const hidden_key = 'laravel.log.hidden'

struct HiddenValue {
	key  string
	json string
	// err is why the value couldn't be written as JSON, which the dispatch
	// of a job from the context reports.
	err string
}

struct HiddenValues {
	values []HiddenValue
}

fn hidden_values(ctx context.Context) []HiddenValue {
	v := ctx.value(hidden_key) or { return []HiddenValue{} }
	if v is &HiddenValues {
		return v.values.clone()
	}
	return []HiddenValue{}
}

// with_hidden returns a copy of ctx carrying a hidden value under key,
// which logs leave out but queued jobs dispatched from ctx receive:
//
//	ctx = log.with_hidden(ctx, 'impersonator', admin.id)
//
// A value that can't be written as JSON, such as a NaN, fails the dispatch
// of a job from the context, naming its key.
pub fn with_hidden[T](ctx context.Context, key string, value T) context.Context {
	mut kept := hidden_values(ctx).filter(it.key != key)
	kept << encode_hidden(key, value)
	return context.with_value(ctx, hidden_key, context.Any(&HiddenValues{kept}))
}

fn encode_hidden[T](key string, value T) HiddenValue {
	$if T is $float {
		if math.is_nan(f64(value)) || math.is_inf(f64(value), 0) {
			return HiddenValue{
				key: key
				err: 'json: unsupported value: ${numeric.format_float(f64(value), `g`, 64)}'
			}
		}
		return HiddenValue{
			key:  key
			json: numeric.format_json_float(f64(value), 64)
		}
	} $else {
		text := json2.encode(value)
		if !valid_json(text) {
			return HiddenValue{
				key: key
				err: 'json: the value isn\'t valid JSON: ${text}'
			}
		}
		return HiddenValue{
			key:  key
			json: text
		}
	}
}

// hidden returns the hidden value ctx carries under key, read as T, or
// none when there is none, or it isn't a T: an int added in a request
// reads back as an i64 in the request and its jobs alike.
pub fn hidden[T](ctx context.Context, key string) ?T {
	for h in hidden_values(ctx) {
		if h.key == key && h.err == '' {
			return read_hidden[T](h.json)
		}
	}
	return none
}

// read_hidden reads a hidden value's JSON as T, as strictly as Go's
// json.Unmarshal: a number doesn't read as a string, nor a string or a
// fraction as an integer.
fn read_hidden[T](text string) ?T {
	$if T is string {
		if !text.starts_with('"') {
			return none
		}
	} $else $if T is bool {
		if text != 'true' && text != 'false' {
			return none
		}
	} $else $if T is $int {
		if text.starts_with('"') || text.contains_any('.eE') {
			return none
		}
		if text.starts_with('-') {
			$if T is u8 || T is u16 || T is u32 || T is u64 || T is usize {
				return none
			}
		}
	} $else $if T is $float {
		if text.starts_with('"') {
			return none
		}
	}
	return json2.decode[T](text) or { return none }
}

// without_hidden returns a copy of ctx without the named hidden values.
pub fn without_hidden(ctx context.Context, keys ...string) context.Context {
	kept := hidden_values(ctx).filter(it.key !in keys)
	return context.with_value(ctx, hidden_key, context.Any(&HiddenValues{kept}))
}

// carry writes the values ctx carries into queued work: its logged values
// and its hidden ones, each a JSON object, or '' when there are none, as
// the Go port's values.Encode.
pub fn carry(ctx context.Context) !(string, string) {
	attrs := attrs_of(ctx)
	mut logged := ''
	if attrs.len > 0 {
		mut buf := []u8{}
		write_object(mut buf, attrs)
		logged = buf.bytestr()
	}
	values := hidden_values(ctx)
	if values.len == 0 {
		return logged, ''
	}
	mut buf := []u8{}
	buf << `{`
	for i, h in values {
		if h.err != '' {
			return error("the hidden context value `${h.key}` can't be encoded as JSON: ${h.err}")
		}
		if i > 0 {
			buf << `,`
		}
		write_json_string(mut buf, h.key)
		buf << `:`
		buf << h.json.bytes()
	}
	buf << `}`
	return logged, buf.bytestr()
}

// restore returns ctx with the values that carry wrote in place of its
// own logged and hidden values, as the Go port's values.Restore.
pub fn restore(ctx context.Context, logged string, hidden string) !context.Context {
	mut attrs := []Attr{}
	if logged != '' {
		attrs = attrs_from_json(logged)!
	}
	mut values := []HiddenValue{}
	if hidden != '' {
		for member in object_members(hidden)! {
			values << HiddenValue{
				key:  member.key
				json: member.raw
			}
		}
	}
	rctx := context.with_value(ctx, attrs_key, context.Any(&Logged{
		attrs: attrs
	}))
	return context.with_value(rctx, hidden_key, context.Any(&HiddenValues{values}))
}

fn write_json_string(mut buf []u8, s string) {
	buf << `"`
	append_escaped_json_string(mut buf, s)
	buf << `"`
}

fn write_object(mut buf []u8, attrs []Attr) {
	buf << `{`
	for i, a in attrs {
		if i > 0 {
			buf << `,`
		}
		write_json_string(mut buf, a.key)
		buf << `:`
		write_value(mut buf, a.value)
	}
	buf << `}`
}

// write_value writes the JSON a logged value carries, as the Go port's
// values.encodeValue: durations and errors as their text.
fn write_value(mut buf []u8, v Value) {
	match v {
		string {
			write_json_string(mut buf, v)
		}
		bool {
			buf << v.str().bytes()
		}
		i64 {
			buf << v.str().bytes()
		}
		u64 {
			buf << v.str().bytes()
		}
		f64 {
			if math.is_nan(v) || math.is_inf(v, 0) {
				write_json_string(mut buf, numeric.format_float(v, `g`, 64))
			} else {
				buf << numeric.format_json_float(v, 64).bytes()
			}
		}
		Null {
			buf << 'null'.bytes()
		}
		Duration {
			write_json_string(mut buf, duration_text(v.d))
		}
		Error {
			write_json_string(mut buf, v.msg)
		}
		Group {
			write_object(mut buf, v.attrs)
		}
		Json {
			if valid_json(v.json) {
				buf << v.json.bytes()
			} else {
				write_json_string(mut buf, v.text)
			}
		}
		Bytes {
			write_json_string(mut buf, base64.encode(v.data))
		}
		LevelValue {
			write_json_string(mut buf, v.level.str())
		}
		time.Time {
			write_json_string(mut buf, rfc3339(v))
		}
	}
}

fn rfc3339(t time.Time) string {
	u := time.unix_nanosecond(t.unix(), t.nanosecond)
	mut frac := ''
	if u.nanosecond > 0 {
		frac = '.' + '${u.nanosecond:09}'.trim_right('0')
	}
	return '${u.year:04}-${u.month:02}-${u.day:02}T${u.hour:02}:${u.minute:02}:${u.second:02}${frac}Z'
}

fn attrs_from_json(text string) ![]Attr {
	mut attrs := []Attr{}
	for member in object_members(text)! {
		attrs << Attr{member.key, value_from_json(member.raw)!}
	}
	return attrs
}

// value_from_json reads a logged value back, as the Go port's
// values.decodeValue: an object is a group, and a whole number an i64, or
// a u64 when it is too big for one.
fn value_from_json(raw string) !Value {
	if raw.starts_with('{') {
		return Group{attrs_from_json(raw)!}
	}
	if raw.starts_with('"') {
		return Value(json2.decode[string](raw)!)
	}
	match raw {
		'true' {
			return Value(true)
		}
		'false' {
			return Value(false)
		}
		'null' {
			return Null{}
		}
		else {}
	}
	if raw.starts_with('[') {
		return Json{
			text: raw
			json: raw
		}
	}
	if !raw.contains_any('.eE') {
		if raw.starts_with('-') {
			return Value(raw.i64())
		}
		n := raw.u64()
		if n <= u64(max_i64) {
			return Value(i64(n))
		}
		return Value(n)
	}
	return Value(raw.f64())
}

struct Member {
	key string
	raw string
}

// object_members splits a JSON object into its members, each with its
// value's JSON as it is written.
fn object_members(text string) ![]Member {
	s := text.trim_space()
	if !s.starts_with('{') {
		return error('context values are a JSON ${json_kind(s)}, not an object')
	}
	mut members := []Member{}
	mut i := skip_space(s, 1)
	if i < s.len && s[i] == `}` {
		return members
	}
	for i < s.len {
		if s[i] != `"` {
			return error('context values: a key is missing at ${i}')
		}
		key_end := value_end(s, i)!
		key := json2.decode[string](s[i..key_end])!
		i = skip_space(s, key_end)
		if i >= s.len || s[i] != `:` {
			return error('context values: a colon is missing at ${i}')
		}
		start := skip_space(s, i + 1)
		end := value_end(s, start)!
		members << Member{key, s[start..end]}
		i = skip_space(s, end)
		if i < s.len && s[i] == `,` {
			i = skip_space(s, i + 1)
			continue
		}
		if i < s.len && s[i] == `}` {
			return members
		}
		return error('context values: a comma or a brace is missing at ${i}')
	}
	return error('context values: the object never ends')
}

fn json_kind(s string) string {
	if s.len == 0 {
		return 'nothing'
	}
	return match s[0] {
		`[` { 'array' }
		`"` { 'string' }
		`t`, `f` { 'boolean' }
		`n` { 'null' }
		else { 'number' }
	}
}

fn skip_space(s string, from int) int {
	mut i := from
	for i < s.len && s[i] in [` `, `\t`, `\n`, `\r`] {
		i++
	}
	return i
}

// value_end returns where the JSON value that starts at start ends.
fn value_end(s string, start int) !int {
	if start >= s.len {
		return error('context values: a value is missing')
	}
	c := s[start]
	if c == `"` {
		mut i := start + 1
		for i < s.len {
			if s[i] == `\\` {
				i += 2
				continue
			}
			if s[i] == `"` {
				return i + 1
			}
			i++
		}
		return error('context values: a string never ends')
	}
	if c == `{` || c == `[` {
		mut depth := 0
		mut i := start
		for i < s.len {
			match s[i] {
				`"` {
					i = value_end(s, i)!
					continue
				}
				`{`, `[` {
					depth++
				}
				`}`, `]` {
					depth--
					if depth == 0 {
						return i + 1
					}
				}
				else {}
			}
			i++
		}
		return error('context values: an object or array never ends')
	}
	mut i := start
	for i < s.len && s[i] !in [`,`, `}`, `]`, ` `, `\t`, `\n`, `\r`] {
		i++
	}
	if i == start {
		return error('context values: a value is missing at ${start}')
	}
	return i
}

// valid_json reports whether text is one whole JSON value.
fn valid_json(text string) bool {
	json2.decode[json2.Any](text) or { return false }
	return true
}
