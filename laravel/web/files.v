module web

import io
import os
import time
import laravel.foundation
import laravel.httpclient
import laravel.mime

// file answers with a local file to show in the browser, answering range
// and conditional requests. The type comes from the file's extension, or
// its first bytes, unless the response sets one. A relative path is read
// from the application's root, and a file that isn't there is a 404.
pub fn file(path string) Response {
	return file_response(path, 'inline', '')
}

// download answers with a local file as a download saved as name, or as
// the file's own name when name is empty, as file does otherwise. To
// remove a temporary file once it is sent, use the request's on_finish:
//
//	r.on_finish(fn [path] () { os.rm(path) or {} })
pub fn download(path string, name string) Response {
	return file_response(path, 'attachment', if name != '' { name } else { os.base(path) })
}

fn file_response(path string, kind string, name string) Response {
	mut res := Response{}
	if name != '' {
		res.header.set_custom('Content-Disposition', content_disposition(kind, name)) or {}
	}
	return res.then(fn [path] (mut r Request, mut res Response) ! {
		mut full := path
		if !os.is_abs_path(full) {
			if app := foundation.app_from(r.ctx) {
				full = os.join_path(app.config.app.base_path, full)
			}
		}
		if !os.is_file(full) {
			return HttpError{
				status: 404
				cause:  error('web: no file at ${full}')
			}
		}
		res.stream = &Streamed{
			produce: fn (mut _ StreamWriter, mut _ Request) ! {}
			prepare: fn [full] (mut r Request, mut res Response) {
				serve_file(mut r, mut res, full)
			}
		}
	})
}

// content answers with data named name, as Go's http.ServeContent does
// with no modification time: range and conditional requests are answered,
// against an ETag the response sets, and the type comes from the name's
// extension, or the data's first bytes, unless the response sets one.
pub fn content(name string, data string) Response {
	return Response{
		stream: &Streamed{
			produce: fn (mut _ StreamWriter, mut _ Request) ! {}
			prepare: fn [name, data] (mut r Request, mut res Response) {
				serve_content(mut r, mut res, name, time.Time{}, i64(data.len), BytesContent{data})
			}
		}
	}
}

// prepare settles a streamed response once the middleware has seen it,
// as the Go port's server does when it writes it: a file response answers
// the request's range and conditional headers here. The kernel calls it.
pub fn (mut res Response) prepare(mut r Request) {
	s := res.stream or { return }
	if !isnil(s.prepare) {
		settle := s.prepare
		settle(mut r, mut res)
	}
}

// serve_file answers with the file at path, as Go's http.ServeFile does.
fn serve_file(mut r Request, mut res Response, path string) {
	modified := os.file_last_mod_unix(path)
	size := os.file_size(path)
	serve_content(mut r, mut res, os.base(path), if modified > 0 {
		time.unix(modified)
	} else {
		time.Time{}
	}, i64(size), FileContent{path})
}

// ByteRange is a range of a body.
struct ByteRange {
	start  i64
	length i64
}

fn (b ByteRange) content_range(size i64) string {
	return 'bytes ${b.start}-${b.start + b.length - 1}/${size}'
}

fn (b ByteRange) mime_header(content_type string, size i64) map[string][]string {
	return {
		'Content-Range': [b.content_range(size)]
		'Content-Type':  [content_type]
	}
}

const no_overlap = 'invalid range: failed to overlap'

// serve_content answers with content of size bytes, named name, as Go's
// http.ServeContent does: its preconditions, its type from the name or
// its first bytes, and a range, several in a multipart body, or all of
// it. Range and conditional headers describe a GET, so on another method
// the whole file is the answer.
fn serve_content(mut r Request, mut res Response, name string, modified time.Time, size i64, source ContentSource) {
	set_last_modified(mut res, modified)
	done, range_header := check_preconditions(r, mut res, modified)
	if done {
		return
	}
	mut content_type := res.header.get(.content_type) or { '' }
	if !res.header.contains(.content_type) {
		content_type = mime.type_by_extension(mime.extension(name))
		if content_type == '' {
			// A chunk tells UTF-8 text from binary.
			head := source.head(mime.sniff_len) or {
				serve_error(mut res, err.msg(), 500)
				return
			}
			content_type = mime.detect_content_type(head)
		}
		res.header.set_custom('Content-Type', content_type) or {}
	}
	mut ranges := parse_range(range_header, size) or {
		if err.msg() == no_overlap && size == 0 {
			// Some clients send a range with every request: an empty
			// file is all sent rather than refused.
			[]ByteRange{}
		} else {
			if err.msg() == no_overlap {
				res.header.set_custom('Content-Range', 'bytes */${size}') or {}
			}
			serve_error(mut res, err.msg(), 416)
			return
		}
	}
	mut total := i64(0)
	for b in ranges {
		total += b.length
	}
	if total > size {
		// More than the whole file: an attack, or a confused client.
		ranges = []
	}
	mut status := 200
	mut send_size := size
	mut produce := StreamProducer(fn [source, size] (mut w StreamWriter, mut _ Request) ! {
		source.copy_range(0, size, w)!
	})
	if ranges.len == 1 {
		b := ranges[0]
		send_size = b.length
		status = 206
		res.header.set_custom('Content-Range', b.content_range(size)) or {}
		produce = fn [source, b] (mut w StreamWriter, mut _ Request) ! {
			source.copy_range(b.start, b.length, w)!
		}
	} else if ranges.len > 1 {
		send_size = ranges_mime_size(ranges, content_type, size)
		status = 206
		mut parts := mime.new_multipart_writer()
		res.header.set_custom('Content-Type', 'multipart/byteranges; boundary=${parts.boundary}') or {}
		produce = fn [source, ranges, parts, content_type, size] (mut w StreamWriter, mut _ Request) ! {
			mut writer := parts
			for b in ranges {
				writer.create_part(b.mime_header(content_type, size))
				w.write(writer.take())!
				source.copy_range(b.start, b.length, w)!
			}
			w.write(writer.close())!
		}
	}
	res.header.set_custom('Accept-Ranges', 'bytes') or {}
	// A body the middleware compresses has another length, unless it is a
	// range, which would not work anyway.
	length := if ranges.len > 0 || (res.header.get_custom('Content-Encoding') or { '' }) == '' {
		send_size
	} else {
		i64(-1)
	}
	res.status = status
	res.body = ''
	res.stream = &Streamed{
		produce: produce
		length:  length
	}
}

// ContentSource is what serve_content sends: a file, or bytes in memory.
interface ContentSource {
	head(n int) ![]u8
	copy_range(start i64, length i64, w StreamWriter) !
}

// FileContent is a file opened for each send.
struct FileContent {
	path string
}

fn (c FileContent) head(n int) ![]u8 {
	mut f := os.open(c.path)!
	defer {
		f.close()
	}
	mut buf := []u8{len: n}
	mut got := 0
	for got < buf.len {
		mut rest := unsafe { buf[got..] }
		k := f.read(mut rest) or { break }
		if k <= 0 {
			break
		}
		got += k
	}
	return buf[..got]
}

fn (c FileContent) copy_range(start i64, length i64, w StreamWriter) ! {
	copy_file_range(c.path, start, length, w)!
}

// BytesContent is content held in memory.
struct BytesContent {
	data string
}

fn (c BytesContent) head(n int) ![]u8 {
	return c.data[..if n < c.data.len { n } else { c.data.len }].bytes()
}

fn (c BytesContent) copy_range(start i64, length i64, w StreamWriter) ! {
	w.write(c.data[int(start)..int(start + length)].bytes())!
}

// copy_file_range sends length bytes of a file from start.
fn copy_file_range(path string, start i64, length i64, w StreamWriter) ! {
	mut f := os.open(path)!
	defer {
		f.close()
	}
	f.seek(start, .start)!
	mut left := length
	mut buf := []u8{len: 32 * 1024}
	for left > 0 {
		want := if left < buf.len { int(left) } else { buf.len }
		mut part := unsafe { buf[..want] }
		n := f.read(mut part) or {
			return error('web: the file ended ${left} bytes early')
		}
		if n <= 0 {
			return error('web: the file ended ${left} bytes early')
		}
		w.write(buf[..n])!
		left -= n
	}
}

// ranges_mime_size is the length of a multipart body of ranges.
fn ranges_mime_size(ranges []ByteRange, content_type string, size i64) i64 {
	mut w := mime.new_multipart_writer()
	mut total := i64(0)
	for b in ranges {
		w.create_part(b.mime_header(content_type, size))
		total += b.length
	}
	return total + w.close().len
}

// serve_error answers with a plain text error, as Go's http.Error does,
// without the headers that described the file.
fn serve_error(mut res Response, text string, status int) {
	for name in ['Cache-Control', 'Content-Encoding', 'Etag', 'Last-Modified', 'Content-Length'] {
		res.header.delete_custom(name)
	}
	res.header.set_custom('Content-Type', 'text/plain; charset=utf-8') or {}
	res.header.set_custom('X-Content-Type-Options', 'nosniff') or {}
	res.status = status
	res.body = text + '\n'
	res.stream = none
}

fn set_last_modified(mut res Response, modified time.Time) {
	if !is_zero_time(modified) {
		res.header.set_custom('Last-Modified', modified.http_header_string()) or {}
	}
}

fn is_zero_time(t time.Time) bool {
	return t.year == 0 || t.unix() == 0
}

// conditional reads a precondition header, which only a GET or HEAD has.
fn conditional(r &Request, name string) string {
	if r.method != 'GET' && r.method != 'HEAD' {
		return ''
	}
	return r.header_value(name)
}

enum Cond {
	none
	true_
	false_
}

// check_preconditions follows RFC 7232 section 6, as Go's server does,
// and reports whether it answered, with a 304 or a 412, and the range to
// send.
fn check_preconditions(r &Request, mut res Response, modified time.Time) (bool, string) {
	mut ch := check_if_match(r, res)
	if ch == .none {
		ch = check_if_unmodified_since(r, modified)
	}
	if ch == .false_ {
		answer_without_body(mut res, 412)
		return true, ''
	}
	match check_if_none_match(r, res) {
		.false_ {
			if r.method == 'GET' || r.method == 'HEAD' {
				write_not_modified(mut res)
			} else {
				answer_without_body(mut res, 412)
			}
			return true, ''
		}
		.none {
			if check_if_modified_since(r, modified) == .false_ {
				write_not_modified(mut res)
				return true, ''
			}
		}
		else {}
	}
	mut range_header := conditional(r, 'Range')
	if range_header != '' && check_if_range(r, res, modified) == .false_ {
		range_header = ''
	}
	return false, range_header
}

fn answer_without_body(mut res Response, status int) {
	res.status = status
	res.body = ''
	res.stream = none
}

fn write_not_modified(mut res Response) {
	for name in ['Content-Type', 'Content-Length', 'Content-Encoding'] {
		res.header.delete_custom(name)
	}
	if (res.header.get_custom('Etag') or { '' }) != '' {
		res.header.delete_custom('Last-Modified')
	}
	answer_without_body(mut res, 304)
}

fn etag_of(res Response) string {
	return res.header.get_custom('Etag') or { '' }
}

fn check_if_match(r &Request, res Response) Cond {
	mut im := conditional(r, 'If-Match')
	if im == '' {
		return .none
	}
	for {
		im = trim_ows(im)
		if im.len == 0 {
			break
		}
		if im[0] == `,` {
			im = im[1..]
			continue
		}
		if im[0] == `*` {
			return .true_
		}
		etag, remain := scan_etag(im)
		if etag == '' {
			break
		}
		if etag_strong_match(etag, etag_of(res)) {
			return .true_
		}
		im = remain
	}
	return .false_
}

fn check_if_unmodified_since(r &Request, modified time.Time) Cond {
	ius := conditional(r, 'If-Unmodified-Since')
	if ius == '' || is_zero_time(modified) {
		return .none
	}
	t := httpclient.parse_http_time(ius) or { return .none }
	return if modified.unix() <= t.unix() { .true_ } else { .false_ }
}

fn check_if_none_match(r &Request, res Response) Cond {
	mut buf := conditional(r, 'If-None-Match')
	if buf == '' {
		return .none
	}
	for {
		buf = trim_ows(buf)
		if buf.len == 0 {
			break
		}
		if buf[0] == `,` {
			buf = buf[1..]
			continue
		}
		if buf[0] == `*` {
			return .false_
		}
		etag, remain := scan_etag(buf)
		if etag == '' {
			break
		}
		if etag_weak_match(etag, etag_of(res)) {
			return .false_
		}
		buf = remain
	}
	return .true_
}

fn check_if_modified_since(r &Request, modified time.Time) Cond {
	ims := conditional(r, 'If-Modified-Since')
	if ims == '' || is_zero_time(modified) {
		return .none
	}
	t := httpclient.parse_http_time(ims) or { return .none }
	return if modified.unix() <= t.unix() { .false_ } else { .true_ }
}

fn check_if_range(r &Request, res Response, modified time.Time) Cond {
	ir := conditional(r, 'If-Range')
	if ir == '' {
		return .none
	}
	etag, _ := scan_etag(ir)
	if etag != '' {
		return if etag_strong_match(etag, etag_of(res)) { .true_ } else { .false_ }
	}
	// The If-Range value may also be the modification date.
	if modified.year == 0 {
		return .false_
	}
	t := httpclient.parse_http_time(ir) or { return .false_ }
	return if t.unix() == modified.unix() { .true_ } else { .false_ }
}

// scan_etag reads an ETag at the start of s, W/"text" or "text", and what
// follows it, or '' when there is none.
fn scan_etag(text string) (string, string) {
	s := trim_ows(text)
	start := if s.starts_with('W/') { 2 } else { 0 }
	if s.len - start < 2 || s[start] != `"` {
		return '', ''
	}
	for i := start + 1; i < s.len; i++ {
		c := s[i]
		if c == 0x21 || (c >= 0x23 && c <= 0x7E) || c >= 0x80 {
			continue
		}
		if c == `"` {
			return s[..i + 1], s[i + 1..]
		}
		return '', ''
	}
	return '', ''
}

fn etag_strong_match(a string, b string) bool {
	return a == b && a != '' && a[0] == `"`
}

fn etag_weak_match(a string, b string) bool {
	return a.trim_string_left('W/') == b.trim_string_left('W/')
}

// trim_ows trims the spaces and tabs HTTP allows around values, as Go's
// textproto.TrimString does with ASCII space.
fn trim_ows(s string) string {
	return s.trim(' \t\n\r')
}

// parse_range reads a Range header as RFC 7233 defines it, for a body of
// size bytes. A range that starts past the end fails with no_overlap.
fn parse_range(s string, size i64) ![]ByteRange {
	if s == '' {
		return []ByteRange{}
	}
	if !s.starts_with('bytes=') {
		return error('invalid range')
	}
	mut ranges := []ByteRange{}
	mut overlap_missing := false
	for part in s['bytes='.len..].split(',') {
		ra := trim_ows(part)
		if ra == '' {
			continue
		}
		if !ra.contains('-') {
			return error('invalid range')
		}
		first := trim_ows(ra.all_before('-'))
		last := trim_ows(ra.all_after('-'))
		if first == '' {
			// The last bytes of the body.
			if last == '' || last[0] == `-` {
				return error('invalid range')
			}
			mut n := parse_range_int(last) or { return error('invalid range') }
			if n > size {
				n = size
			}
			ranges << ByteRange{
				start:  size - n
				length: n
			}
			continue
		}
		start := parse_range_int(first) or { return error('invalid range') }
		if start >= size {
			overlap_missing = true
			continue
		}
		if last == '' {
			ranges << ByteRange{
				start:  start
				length: size - start
			}
			continue
		}
		mut end := parse_range_int(last) or { return error('invalid range') }
		if start > end {
			return error('invalid range')
		}
		if end >= size {
			end = size - 1
		}
		ranges << ByteRange{
			start:  start
			length: end - start + 1
		}
	}
	if overlap_missing && ranges.len == 0 {
		return error(no_overlap)
	}
	return ranges
}

// parse_range_int reads a whole number as Go's strconv.ParseInt does in
// base 10: a sign is allowed, and a negative number is refused by the
// caller's checks.
fn parse_range_int(s string) ?i64 {
	digits := if s.starts_with('+') || s.starts_with('-') { s[1..] } else { s }
	if digits == '' || !digits.bytes().all(it.is_digit()) || digits.len > 18 {
		return none
	}
	n := digits.i64()
	if s.starts_with('-') {
		return none
	}
	return n
}

// stream_download streams a made body as a download named name, such as a
// CSV export, as stream does:
//
//	return web.stream_download('users.csv', fn (mut w web.StreamWriter) ! {
//		w.write_string('name\nTaylor\n')!
//	})
//
// The type comes from name's extension unless the response sets one.
pub fn stream_download(name string, produce fn (mut w StreamWriter) !) Response {
	mut content_type := mime.type_by_extension(mime.extension(name))
	if content_type == '' {
		content_type = 'application/octet-stream'
	}
	return stream(produce).with_header('Content-Type', content_type).with_header('Content-Disposition',
		content_disposition('attachment', name))
}

// AttachmentCloser is a reader that attachment closes when it is done.
interface AttachmentCloser {
mut:
	close()
}

// attachment streams what content reads as a download named name, without
// holding it all in memory, and closes it when it has a close method. The
// type comes from name's extension unless the response sets one. For a
// file on disk, download also answers ranges.
pub fn attachment(name string, content io.Reader) Response {
	return stream_download(name, fn [content] (mut w StreamWriter) ! {
		mut reader := content
		defer {
			mut closing := content
			if mut closing is AttachmentCloser {
				closing.close()
			}
		}
		mut buf := []u8{len: 32 * 1024}
		for {
			n := reader.read(mut buf) or {
				if err is io.Eof || err is os.Eof {
					break
				}
				return err
			}
			if n <= 0 {
				break
			}
			w.write(buf[..n])!
		}
	})
}

// proxy passes an upstream response on: its status, its headers and its
// body as it arrives, which it closes when done. It leaves out the
// headers that describe one connection (Connection and the ones it names,
// Keep-Alive, Transfer-Encoding...) and Set-Cookie, so the upstream can't
// set cookies on the application's domain. Changes chained on the
// response apply.
pub fn proxy(upstream &httpclient.Stream) Response {
	mut source := unsafe { upstream }
	mut res := stream(fn [mut source] (mut w StreamWriter) ! {
		mut body := source.body
		defer {
			body.close()
		}
		mut buf := []u8{len: 32 * 1024}
		for {
			n := body.read(mut buf) or {
				if err is io.Eof || err is os.Eof {
					break
				}
				return err
			}
			if n <= 0 {
				break
			}
			w.write(buf[..n])!
		}
	})
	res.status = upstream.status
	res.header.delete_custom('Content-Type')
	for key, values in map[string][]string(upstream.header) {
		for value in values {
			res.header.add_custom(key, value) or {}
		}
	}
	for names in upstream.header.values('Connection') {
		for name in names.split(',') {
			res.header.delete_custom(name.trim_space())
		}
	}
	for name in ['Connection', 'Proxy-Connection', 'Keep-Alive', 'Proxy-Authenticate',
		'Proxy-Authorization', 'Te', 'Trailer', 'Transfer-Encoding', 'Upgrade', 'Set-Cookie'] {
		res.header.delete_custom(name)
	}
	return res
}
