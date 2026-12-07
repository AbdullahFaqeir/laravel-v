module web

import os
import time
import x.json2

// FileSink keeps a streamed body, dropping a HEAD request's.
struct FileSink {
	discard bool
mut:
	out []u8
}

fn (s &FileSink) hung_up() bool {
	return false
}

fn (s &FileSink) stopping() bool {
	return false
}

fn (mut s FileSink) send(data []u8) bool {
	if !s.discard {
		s.out << data
	}
	return true
}

struct ServeCase {
	method  string
	name    string
	content string
	request map[string]string
	preset  map[string]string
	status  int
	header  map[string]string
	body    string
}

// The vectors are Go 1.24's http.ServeContent behind the Go port's
// serveContent, on random requests, made by tools/web/serve.
fn test_serve_content_matches_go() {
	cases := json2.decode[[]ServeCase](os.read_file(os.join_path(@DIR, 'testdata', 'serve.json'))!)!
	assert cases.len == 1500
	dir := os.join_path(os.temp_dir(), 'serve_vectors_${os.getpid()}')
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	modified := time.new(year: 2026, month: 3, day: 4, hour: 5, minute: 6, second: 7)
	// Each case is served from a file, then from memory.
	for round in 0 .. 2 {
	for i, c in cases {
		path := os.join_path(dir, c.name)
		os.write_file(path, c.content)!
		source := if round == 0 {
			ContentSource(FileContent{path})
		} else {
			ContentSource(BytesContent{c.content})
		}
		mut r := new_request(c.method, '/')
		for k, v in c.request {
			r.header.add_custom(k, v)!
		}
		mut res := Response{}
		for k, v in c.preset {
			res.header.set_custom(k, v)!
		}
		serve_content(mut r, mut res, c.name, modified, i64(c.content.len), source)
		mut body := res.body
		mut length := res.body.len.str()
		if res.is_stream() {
			mut sink := &FileSink{
				discard: c.method == 'HEAD'
			}
			res.send_stream(mut r, mut sink)!
			body = sink.out.bytestr()
			length = if res.stream_length() >= 0 { res.stream_length().str() } else { '' }
		}
		// Go's test recorder leaves the length of a body ServeContent writes
		// itself, an error's, to the server.
		if !res.is_stream() {
			length = ''
		}
		if boundary := res.header.get_custom('Content-Type') {
			if boundary.starts_with('multipart/byteranges; boundary=') {
				b := boundary.all_after('boundary=')
				body = body.replace(b, 'BOUNDARY')
				res.header.set_custom('Content-Type', boundary.replace(b, 'BOUNDARY'))!
			}
		}
		assert res.status == c.status, '${i}: ${c}'
		assert body == c.body, '${i}: ${c}'
		for name in ['Content-Type', 'Content-Range', 'Accept-Ranges', 'Last-Modified',
			'X-Content-Type-Options', 'Etag', 'Content-Encoding', 'Cache-Control'] {
			assert (res.header.get_custom(name) or { '' }) == (c.header[name] or { '' }), '${i} ${name}: ${c}'
		}
		assert length == (c.header['Content-Length'] or { '' }), '${i} length: ${c}'
	}
	}
}
