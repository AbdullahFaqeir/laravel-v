module mime

import encoding.hex
import os
import strings

// The vectors come from Go 1.27's mime and mime/multipart packages
// (tools/mime/mimevec.go): media types with what ParseMediaType returns,
// and multipart bodies with the parts NextPart reads.
fn vectors_path() string {
	return os.getenv_opt('MIME_VECTORS') or { os.join_path(@DIR, 'testdata', 'vectors.txt') }
}

fn unhex_text(s string) string {
	return (hex.decode(s) or { panic(err) }).bytestr()
}

fn describe_media(v string) string {
	mt, params := parse_media_type(v) or {
		// Go returns the media type with an invalid parameter.
		base := trim_space(to_lower(v.all_before(';')))
		mut shown := ''
		if err.msg() == 'mime: invalid media parameter' {
			shown = base
		}
		return 'ERR ${shown}\n'
	}
	mut b := strings.new_builder(64)
	b.write_string('OK ${mt}\n')
	mut keys := params.keys()
	keys.sort()
	for k in keys {
		b.write_string('${k}=${params[k]}\n')
	}
	return b.str()
}

fn describe_parts(body string, boundary string) string {
	mut r := new_multipart_reader(body, boundary)
	mut b := strings.new_builder(256)
	for _ in 0 .. 200 {
		mut p, ok := r.next_part() or {
			b.write_string('FAIL\n')
			return b.str()
		}
		if !ok {
			b.write_string('END\n')
			return b.str()
		}
		b.write_string('PART\n')
		mut keys := p.header.keys()
		keys.sort()
		for k in keys {
			b.write_string('H ${k}: ${p.header[k].join('\x00')}\n')
		}
		b.write_string('NAME ${p.form_name()}\nFILE ${p.file_name()}\n')
		data := p.read_all() or {
			// The web layer stops at a part it can't read.
			b.write_string('DATA ${hex.encode(p.data.bytes())}\nERR\n')
			return b.str()
		}
		b.write_string('DATA ${hex.encode(data.bytes())}\n')
	}
	return b.str()
}

fn test_go_vectors() {
	lines := os.read_lines(vectors_path()) or { panic(err) }
	mut failures := []string{}
	for line in lines {
		parts := line.split('\t')
		input := unhex_text(parts[1])
		want := unhex_text(parts[3])
		got := if parts[0] == 'm' {
			describe_media(input)
		} else {
			describe_parts(input, unhex_text(parts[2]))
		}
		if got != want {
			mut d := 0
			for d < got.len && d < want.len && got[d] == want[d] {
				d++
			}
			failures << '${parts[0]} ${go_quote(input#[..300])} (${go_quote(unhex_text(parts[2]))}):\n got ${go_quote(got#[d - 40..d + 200])}\nwant ${go_quote(want#[d - 40..d + 200])}'
		}
	}
	for f in failures#[..10] {
		eprintln(f)
	}
	assert failures.len == 0, '${failures.len} of ${lines.len} differ'
}

// media_type is the first result of Go's ParseMediaType, which keeps the
// type when only a parameter is wrong.
fn test_media_type_keeps_the_type_when_a_parameter_fails() {
	assert media_type('Text/HTML; charset=utf-8') == 'text/html'
	assert media_type('text/html; charset') == 'text/html'
	assert media_type('text/html; a=1; a=2') == ''
	assert media_type('text/') == ''
	assert media_type('') == ''
}
