module web

import io
import os
import strings
import laravel.mime
import laravel.str
import laravel.validation

// Request input, ported from the Go port's web/input.go and web/body.go:
// the body (JSON, a URL-encoded form or a multipart form with uploads)
// and the query string, each as nested data.

// max_input_nesting is the deepest a form key's brackets or a JSON body
// may nest, as PHP's max_input_nesting_level.
const max_input_nesting = 64

// json_key_bytes_multiplier scales Limits.body to the bytes a JSON body's
// keys may add up to, each with its parents' keys.
const json_key_bytes_multiplier = 10

// Transform changes one input value, given its dot path.
pub type Transform = fn (key string, value validation.Value) validation.Value

struct Input {
mut:
	query        map[string]validation.Value
	query_parsed bool
	data         map[string]validation.Value
	number_text  map[string]string
	files        map[string][]&Upload
	loaded       bool
	err          ?IError
	transforms   []Transform
}

// Upload is a file sent in a multipart form, kept in a temporary file
// until the response has been sent.
@[heap]
pub struct Upload {
pub:
	// file_name is the name the client gave, without its directories.
	file_name string
	// bytes is the file's size.
	bytes i64
	// path is where the file is kept.
	path string
}

// name is the file name the client sent.
pub fn (u &Upload) name() string {
	return u.file_name
}

// size is the file's size in bytes.
pub fn (u &Upload) size() i64 {
	return u.bytes
}

// content_type is the MIME type read from the file's contents, such as
// "image/png", without parameters; the type the client claimed is ignored.
pub fn (u &Upload) content_type() string {
	return detect_file(u.path).mime.all_before(';')
}

// extension is the extension read from the file's contents, without a dot.
pub fn (u &Upload) extension() string {
	return detect_file(u.path).extension.trim_string_left('.')
}

// open opens the file for reading.
pub fn (u &Upload) open() !io.Reader {
	f := os.open(u.path)!
	return f
}

// too_many_fields is the 413 for input with more fields than Limits.fields.
fn too_many_fields(limit int) IError {
	return post_too_large('the request has more than ${count_of(limit, 'field')} (Limits.fields)')
}

// post_too_large is the 413 for a request over one of its limits.
fn post_too_large(limit string) IError {
	return HttpError{
		status:  413
		message: 'The POST data is too large.'
		cause:   error(limit)
	}
}

fn count_of(n int, noun string) string {
	return if n == 1 { '1 ${noun}' } else { '${n} ${noun}s' }
}

fn size_text(bytes i64) string {
	if bytes >= 1 << 20 && bytes % (1 << 20) == 0 {
		return '${bytes >> 20} MB'
	}
	if bytes >= 1 << 10 && bytes % (1 << 10) == 0 {
		return '${bytes >> 10} KB'
	}
	return '${bytes} bytes'
}

fn bad_request(message string, cause ?IError) IError {
	return HttpError{
		status:  400
		message: message
		cause:   cause
	}
}

// parse_input reads the body once: a JSON object, a URL-encoded form or a
// multipart form. The router calls it before a route's handler, so a
// malformed or oversized body fails before your code runs. Later calls
// return the first result.
pub fn (mut r Request) parse_input() ! {
	if r.input.loaded {
		if e := r.input.err {
			return e
		}
		return
	}
	r.input.loaded = true
	r.check_query_limit() or {
		r.input.err = err
		return err
	}
	mut body := r.read_body() or {
		r.input.err = err
		return err
	}
	track := r.input.number_text.len > 0
	apply_transforms(mut body, r.input.transforms, track, mut r.input.number_text)
	r.input.data = body.move()
	r.parsed = true
}

fn (r &Request) check_query_limit() ! {
	if r.raw_query != '' {
		limit := r.max.fields
		if limit >= 0 && r.raw_query.count('&') >= limit {
			return too_many_fields(limit)
		}
	}
}

// query_data returns the query string as nested input, without reading
// the body.
fn (mut r Request) query_data() !map[string]validation.Value {
	r.check_query_limit()!
	if !r.input.query_parsed {
		values, _ := parse_query_values(r.raw_query)
		mut query := nest(values)
		mut none_text := map[string]string{}
		apply_transforms(mut query, r.input.transforms, false, mut none_text)
		r.input.query = query.move()
		r.input.query_parsed = true
	}
	return r.input.query
}

// data returns the body as nested input, or nothing when it can't be read.
fn (mut r Request) data() map[string]validation.Value {
	r.parse_input() or { return map[string]validation.Value{} }
	return r.input.data
}

// on_finish runs clean after the response has been sent, such as to
// remove a temporary file a download served. Cleanups run in the order
// they were registered, whether the request succeeded or not, and one
// registered after the response finished runs at once.
pub fn (mut r Request) on_finish(clean fn ()) {
	if r.finished {
		clean()
		return
	}
	r.cleanups << clean
}

// finish runs the cleanups registered with on_finish, in order. The
// server calls it once the response has been sent.
pub fn (mut r Request) finish() {
	r.finished = true
	cleanups := r.cleanups.clone()
	r.cleanups.clear()
	for clean in cleanups {
		clean()
	}
}

// read_body reads the body by its content type. A body of any other type
// has no input.
fn (mut r Request) read_body() !map[string]validation.Value {
	if r.body == '' {
		return map[string]validation.Value{}
	}
	media, params := mime.parse_media_type(r.header_value('Content-Type')) or {
		r.check_body_limit(r.max.body)!
		return map[string]validation.Value{}
	}
	if media == 'application/json' || media.ends_with('+json') {
		r.check_body_limit(r.max.body)!
		return r.read_json()
	}
	if media == 'application/x-www-form-urlencoded' {
		r.check_body_limit(r.max.body)!
		return r.read_form()
	}
	if media == 'multipart/form-data' {
		r.check_body_limit(r.max.uploads)!
		return r.read_multipart(params['boundary'] or { '' })
	}
	// Go leaves another body for the handler, whose reads fail past the
	// limit. The body is in memory here, so it is checked now.
	r.check_body_limit(r.max.body)!
	return map[string]validation.Value{}
}

// check_body_limit is the 413 Go's limited body gives a body over its
// limit; the body is in memory here, so it is checked whole.
// check_upload_limit is the 413 for a body larger than Limits.uploads, for
// a handler that takes the raw body as a file.
pub fn (r &Request) check_upload_limit() ! {
	r.check_body_limit(r.max.uploads)!
}

fn (r &Request) check_body_limit(limit int) ! {
	if limit >= 0 && r.body.len > limit {
		return post_too_large('the request body is larger than its ${size_text(limit)} limit (Limits.body or Limits.uploads)')
	}
}

fn max_json_key_bytes(body_limit int) i64 {
	if body_limit < 0 {
		return -1
	}
	return i64(body_limit) * json_key_bytes_multiplier
}

fn (mut r Request) read_json() !map[string]validation.Value {
	if validation.trim_space(r.body) == '' {
		return map[string]validation.Value{}
	}
	mut numbers := map[string]string{}
	value := validation.decode_request_json(r.body, validation.JsonLimits{
		max_depth:     max_input_nesting
		max_fields:    r.max.fields
		max_key_bytes: max_json_key_bytes(r.max.body)
	}, mut numbers) or {
		if err is validation.JsonLimitError {
			match err.kind {
				'depth' {
					return bad_request('The request body is nested more than ${max_input_nesting} levels deep.',
						none)
				}
				'fields' {
					return too_many_fields(r.max.fields)
				}
				else {
					return post_too_large("the JSON body's keys add up to more than their ${size_text(max_json_key_bytes(r.max.body))} limit (Limits.body)")
				}
			}
		}
		return bad_request('The request body is not valid JSON.', err)
	}
	// Only an object has fields. An array or a scalar is still valid JSON,
	// and a handler can decode it from the body itself.
	if value is map[string]validation.Value {
		mut object := value.clone()
		r.input.number_text = exact_numbers(mut object, numbers)
		return object
	}
	return map[string]validation.Value{}
}

// exact_numbers keeps integers past 2^53 exact, as Go's request decoding
// does, and returns the text of the other numbers by JSON pointer.
fn exact_numbers(mut object map[string]validation.Value, numbers map[string]string) map[string]string {
	mut texts := map[string]string{}
	for ptr, text in numbers {
		if ptr == '' {
			continue
		}
		if n := parse_i64_exact(text) {
			if n > (i64(1) << 53) || n < -(i64(1) << 53) {
				object = replace_at(object, validation.segments_of(ptr), validation.Value(n))
				continue
			}
		}
		if u := parse_u64_exact(text) {
			if u > u64(9223372036854775807) {
				object = replace_at(object, validation.segments_of(ptr), validation.Value(u))
				continue
			}
		}
		texts[ptr] = text
	}
	return texts
}

// parse_i64_exact is Go's strconv.ParseInt(text, 10, 64) for JSON number
// text: an optional minus and digits, in range.
fn parse_i64_exact(text string) ?i64 {
	mut s := text
	neg := s.starts_with('-')
	if neg {
		s = s[1..]
	}
	if s == '' {
		return none
	}
	mut v := u64(0)
	for c in s {
		if c < `0` || c > `9` {
			return none
		}
		d := u64(c - `0`)
		if v > (u64(18446744073709551615) - d) / 10 {
			return none
		}
		v = v * 10 + d
	}
	if neg {
		if v > u64(9223372036854775808) {
			return none
		}
		return if v == u64(9223372036854775808) { i64(-9223372036854775807 - 1) } else { -i64(v) }
	}
	if v > u64(9223372036854775807) {
		return none
	}
	return i64(v)
}

fn parse_u64_exact(text string) ?u64 {
	if text == '' {
		return none
	}
	mut v := u64(0)
	for c in text {
		if c < `0` || c > `9` {
			return none
		}
		d := u64(c - `0`)
		if v > (u64(18446744073709551615) - d) / 10 {
			return none
		}
		v = v * 10 + d
	}
	return v
}

// replace_at replaces the value at a path that exists.
fn replace_at(object map[string]validation.Value, segments []string, value validation.Value) map[string]validation.Value {
	return validation.set_at(validation.Value(object), segments, value) as map[string]validation.Value
}

fn (mut r Request) read_form() !map[string]validation.Value {
	limit := r.max.fields
	if limit >= 0 && r.body.count('&') >= limit {
		return too_many_fields(limit)
	}
	values, ok := parse_query_values(r.body)
	if !ok {
		return bad_request('The request body is not a valid form.', none)
	}
	return nest(values)
}

fn (mut r Request) read_multipart(boundary string) !map[string]validation.Value {
	if boundary == '' {
		return bad_request('The multipart body has no boundary.', none)
	}
	limits := r.max
	mut reader := mime.new_multipart_reader(r.body, boundary)
	mut values := map[string][]string{}
	mut files := map[string][]&Upload{}
	mut fields := 0
	mut uploads := 0
	mut text := i64(0)
	for {
		mut part, ok := reader.next_part() or {
			return bad_request('The request body could not be read.', err)
		}
		if !ok {
			break
		}
		if part.file_name() == '' {
			if part.has_file_name() {
				// A browser sends an empty file input as a file without a
				// name, which is no file.
				continue
			}
			fields++
			if limits.fields >= 0 && fields > limits.fields {
				return too_many_fields(limits.fields)
			}
			value := part.read_all() or {
				return bad_request('The request body could not be read.', err)
			}
			text += i64(value.len)
			if limits.body >= 0 && text > i64(limits.body) {
				return post_too_large("the form's text fields are larger than their ${size_text(limits.body)} limit (Limits.body)")
			}
			name := part.form_name()
			mut list := values[name] or { []string{} }
			list << value
			values[name] = list
			continue
		}
		uploads++
		if limits.files >= 0 && uploads > limits.files {
			return post_too_large('the form uploads more than ${count_of(limits.files, 'file')} (Limits.files)')
		}
		mut path := segments(part.form_name())
		if path.len == 0 {
			continue
		}
		if path.len > 1 && path[path.len - 1] == '' {
			path = path[..path.len - 1].clone()
		}
		file := r.save_upload(mut part)!
		key := validation.pointer_of(path)
		mut list := files[key] or { []&Upload{} }
		list << file
		files[key] = list
	}
	r.input.files = listed(files)
	return nest(values)
}

// save_upload copies an uploaded file to a temporary file, removed once
// the response has been sent.
fn (mut r Request) save_upload(mut part mime.Part) !&Upload {
	data := part.read_all() or { return bad_request('The request body could not be read.', err) }
	path := os.join_path(os.temp_dir(), 'laravel-upload-${str.random(16)}')
	os.write_file(path, data)!
	r.on_finish(fn [path] () {
		os.rm(path) or {}
	})
	// The client chooses the name, so only its last element is kept.
	name := mime.base_name(part.file_name().replace('\\', '/'))
	return &Upload{
		file_name: name
		bytes:     data.len
		path:      path
	}
}

// listed moves uploads at indexed keys, such as /attachments/0 and
// /attachments/1, into their list, /attachments, in index order, as nest
// does for text. Keys that aren't exactly 0 to n-1 stay as they are.
fn listed(files map[string][]&Upload) map[string][]&Upload {
	mut out := files.clone()
	mut counts := map[string]int{}
	for key, _ in files {
		segs := validation.segments_of(key)
		if segs.len < 2 {
			continue
		}
		last := segs[segs.len - 1]
		if n := validation.atoi(last) {
			if n.str() == last {
				parent := validation.pointer_of(segs[..segs.len - 1])
				counts[parent] = (counts[parent] or { 0 }) + 1
			}
		}
	}
	mut lists := counts.keys()
	lists.sort_with_compare(fn (a &string, b &string) int {
		da := a.count('/')
		db := b.count('/')
		if da != db {
			return if da < db { -1 } else { 1 }
		}
		return if *a < *b {
			-1
		} else if *a > *b {
			1
		} else {
			0
		}
	})
	for list in lists {
		if list in out {
			continue
		}
		n := counts[list]
		mut keys := []string{}
		for i in 0 .. n {
			keys << validation.append_token(list, i.str())
		}
		if keys.all(it in out) {
			mut joined := []&Upload{}
			for key in keys {
				for u in out[key] or { []&Upload{} } {
					joined << u
				}
				out.delete(key)
			}
			unsafe {
				out[list] = joined
			}
		}
	}
	return out
}

// parse_query_values is Go's url.ParseQuery: the values by key, and false
// when a pair didn't parse (the pairs that did are kept).
fn parse_query_values(query_in string) (map[string][]string, bool) {
	mut m := map[string][]string{}
	if query_in.count('&') + 1 > 10000 {
		return m, false
	}
	mut ok := true
	mut query := query_in
	for query != '' {
		mut key := query
		i := query.index_u8(`&`)
		if i >= 0 {
			key = query[..i]
			query = query[i + 1..]
		} else {
			query = ''
		}
		if key.contains(';') {
			ok = false
			continue
		}
		if key == '' {
			continue
		}
		mut value := ''
		j := key.index_u8(`=`)
		if j >= 0 {
			value = key[j + 1..]
			key = key[..j]
		}
		k := query_unescape(key) or {
			ok = false
			continue
		}
		v := query_unescape(value) or {
			ok = false
			continue
		}
		mut list := m[k] or { []string{} }
		list << v
		m[k] = list
	}
	return m, ok
}

fn is_hex(c u8) bool {
	return (c >= `0` && c <= `9`) || (c >= `a` && c <= `f`) || (c >= `A` && c <= `F`)
}

fn unhex(c u8) u8 {
	return if c >= `0` && c <= `9` {
		c - `0`
	} else if c >= `a` && c <= `f` {
		c - `a` + 10
	} else {
		c - `A` + 10
	}
}

// query_unescape is Go's url.QueryUnescape.
fn query_unescape(s string) ?string {
	mut n := 0
	mut has_plus := false
	mut i := 0
	for i < s.len {
		if s[i] == `%` {
			n++
			if i + 2 >= s.len || !is_hex(s[i + 1]) || !is_hex(s[i + 2]) {
				return none
			}
			i += 3
		} else {
			if s[i] == `+` {
				has_plus = true
			}
			i++
		}
	}
	if n == 0 && !has_plus {
		return s
	}
	mut t := strings.new_builder(s.len - 2 * n)
	i = 0
	for i < s.len {
		match s[i] {
			`%` {
				t.write_u8((unhex(s[i + 1]) << 4) | unhex(s[i + 2]))
				i += 2
			}
			`+` {
				t.write_u8(` `)
			}
			else {
				t.write_u8(s[i])
			}
		}
		i++
	}
	return t.str()
}

// nest turns form values into nested input: user[name] is the name key of
// the user map, tags[] appends to the tags list, and items[0] and items[1]
// make a list too.
fn nest(values map[string][]string) map[string]validation.Value {
	mut data := map[string]validation.Value{}
	mut keys := values.keys()
	keys.sort()
	for key in keys {
		path := segments(key)
		if path.len == 0 {
			continue
		}
		for value in values[key] {
			data = assign(validation.Value(data), path, validation.Value(value)) as map[string]validation.Value
		}
	}
	mut out := map[string]validation.Value{}
	for key, value in data {
		out[key] = indexed(value)
	}
	return out
}

// indexed turns each map whose keys are exactly 0 to n-1 into a list in
// index order.
fn indexed(value validation.Value) validation.Value {
	match value {
		[]validation.Value {
			mut list := []validation.Value{cap: value.len}
			for item in value {
				list << indexed(item)
			}
			return list
		}
		map[string]validation.Value {
			mut m := map[string]validation.Value{}
			for key, item in value {
				m[key] = indexed(item)
			}
			mut list := []validation.Value{cap: m.len}
			for i in 0 .. m.len {
				item := m[i.str()] or { return m }
				list << item
			}
			return list
		}
		else {
			return value
		}
	}
}

// segments splits a form field's name into its path: user[name] is user
// and name, and tags[] is tags and "". A field without a name, and keys
// nested deeper than max_input_nesting, have none.
fn segments(name string) []string {
	if name == '' {
		return []
	}
	open := name.index_u8(`[`)
	if open <= 0 || !name.ends_with(']') {
		return [name]
	}
	mut path := [name[..open]]
	for part in name[open + 1..name.len - 1].split('][') {
		if path.len > max_input_nesting {
			return []
		}
		path << part
	}
	return path
}

fn assign(current validation.Value, path []string, value validation.Value) validation.Value {
	if path.len == 0 {
		return value
	}
	if path[0] == '' {
		mut list := []validation.Value{}
		if current is []validation.Value {
			list = current.clone()
		}
		list << assign(validation.null, path[1..], value)
		return list
	}
	mut node := map[string]validation.Value{}
	if current is map[string]validation.Value {
		node = current.clone()
	}
	existing := node[path[0]] or { validation.null }
	child := assign(existing, path[1..], value)
	node[path[0]] = child
	return validation.Value(node)
}

// transform registers a function that runs on every input value, the
// query's and the body's, now and when they are read later. Input
// middleware such as trim_strings uses it without reading the body early.
pub fn (mut r Request) transform(t Transform) {
	r.input.transforms << t
	one := [t]
	if r.input.query.len > 0 {
		mut none_text := map[string]string{}
		r.input.query = transform_map(r.input.query, '', '', one, false, mut none_text)
	}
	if r.input.data.len > 0 {
		track := r.input.number_text.len > 0
		r.input.data = transform_map(r.input.data, '', '', one, track, mut r.input.number_text)
	}
}

fn apply_transforms(mut data map[string]validation.Value, transforms []Transform, track bool, mut number_text map[string]string) {
	if data.len == 0 || transforms.len == 0 {
		return
	}
	data = transform_map(data, '', '', transforms, track, mut number_text)
}

fn transform_map(data map[string]validation.Value, prefix string, ptr string, transforms []Transform, track bool, mut number_text map[string]string) map[string]validation.Value {
	mut out := map[string]validation.Value{}
	for key, value in data {
		child := if track { validation.append_token(ptr, key) } else { '' }
		out[key] = transform_value(value, prefix + key, child, transforms, track, mut number_text)
	}
	return out
}

fn transform_value(value validation.Value, key string, ptr string, transforms []Transform, track bool, mut number_text map[string]string) validation.Value {
	match value {
		map[string]validation.Value {
			return transform_map(value, key + '.', ptr, transforms, track, mut number_text)
		}
		[]validation.Value {
			mut list := []validation.Value{cap: value.len}
			for i, item in value {
				index := i.str()
				child := if track { validation.append_token(ptr, index) } else { '' }
				list << transform_value(item, key + '.' + index, child, transforms, track, mut
					number_text)
			}
			return list
		}
		else {
			mut current := value
			for i, t in transforms {
				changed := t(key, current)
				if track && ptr in number_text {
					if current is f64 {
						still := changed is f64 && f64_bits(changed as f64) == f64_bits(current)
						if !still {
							number_text.delete(ptr)
						}
					}
				}
				current = changed
				if i + 1 < transforms.len {
					if current is map[string]validation.Value || current is []validation.Value {
						return transform_value(current, key, ptr, transforms[i + 1..], track, mut
							number_text)
					}
				}
			}
			return current
		}
	}
}

fn f64_bits(f f64) u64 {
	return unsafe { *(&u64(&f)) }
}
