module mime

import compress.gzip
import encoding.base64
import os
import x.json2

// The writers checked against Go's mime packages: 3,012 texts through
// quotedprintable.Writer, 2,000 media types through FormatMediaType and
// the built-in types by extension, written by tools/mime/writer.
fn writer_vectors() map[string]json2.Any {
	raw := gzip.decompress(os.read_bytes(os.join_path(@DIR, 'testdata', 'writer.json.gz')) or {
		panic(err)
	}) or { panic(err) }
	return (json2.decode[json2.Any](raw.bytestr()) or { panic(err) }).as_map()
}

// b64 reads Go's JSON of a []byte: base64, or null for an empty one.
fn b64(v json2.Any) []u8 {
	if v is string {
		return base64.decode(v)
	}
	return []u8{}
}

fn test_quoted_printable_matches_go() {
	cases := writer_vectors()['qp'] or { panic('no qp') }.as_array()
	assert cases.len > 3000
	for c in cases {
		m := c.as_map()
		input := b64(m['in'] or { json2.Any('') })
		want := b64(m['out'] or { json2.Any('') })
		got := quoted_printable(input)
		assert got == want, 'quoted_printable(${input.bytestr()})'
	}
}

fn test_format_media_type_matches_go() {
	cases := writer_vectors()['format'] or { panic('no format') }.as_array()
	assert cases.len == 2000
	for c in cases {
		m := c.as_map()
		t := (m['type'] or { json2.Any('') }).str()
		mut params := map[string]string{}
		for k, v in (m['params'] or { json2.Any(map[string]json2.Any{}) }).as_map() {
			params[k] = b64(v).bytestr()
		}
		want := b64(m['out'] or { json2.Any('') }).bytestr()
		assert format_media_type(t, params) == want, 'format_media_type(${t}, ${params})'
	}
}

fn test_type_by_extension_matches_gos_table() {
	cases := writer_vectors()['ext'] or { panic('no ext') }.as_map()
	for ext, want in cases {
		assert type_by_extension(ext) == want.str(), ext
	}
	assert extension('a/b.c/report.CSV') == '.CSV'
	assert extension('a.b/report') == ''
}

fn test_multipart_writer_writes_gos_layout() {
	mut w := MultipartWriter{
		boundary: 'xyz'
	}
	w.create_part({
		'Content-Type': ['text/plain']
		'A':            ['1', '2']
	})
	w.write('hello'.bytes())
	w.create_part({})
	w.write('bye'.bytes())
	assert w.close().bytestr() == '--xyz\r\nA: 1\r\nA: 2\r\nContent-Type: text/plain\r\n\r\nhello\r\n--xyz\r\n\r\nbye\r\n--xyz--\r\n'
	assert new_multipart_writer().boundary.len == 60
}
