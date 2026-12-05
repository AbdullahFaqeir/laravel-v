module mime

import strings
import laravel.unicode

// A port of Go 1.27's mime/multipart reader, with the header reading of
// net/textproto and the quoted-printable decoding of mime/quotedprintable,
// over a body held in memory. Go reads through 4096-byte buffers, and the
// limits that follow from them (a boundary line or a quoted-printable line
// longer than the buffer fails) are kept. After a part that can't be read,
// Go's reader stands somewhere inside the part, and this one at its end:
// read nothing more then, as the web layer doesn't.

const peek_buffer_size = 4096
const max_mime_header_size = i64(10 << 20)
const max_mime_headers = i64(10000)

// MultipartError reports a multipart body that doesn't parse.
pub struct MultipartError {
	Error
pub:
	reason string
}

pub fn (e MultipartError) msg() string {
	return e.reason
}

fn multipart_error(reason string) IError {
	return MultipartError{
		reason: reason
	}
}

// Read errors, as Go's io and bufio name them.
const err_eof = 'EOF'
const err_unexpected_eof = 'unexpected EOF'
const err_buffer_full = 'bufio: buffer full'

// Part is one part of a multipart body.
pub struct Part {
pub:
	// header holds the part's header lines by canonical name.
	header map[string][]string
mut:
	data               string
	err                string
	disposition        string
	disposition_params map[string]string
	parsed             bool
}

// MultipartReader reads the parts of a multipart body.
pub struct MultipartReader {
	body string
mut:
	pos                int
	nl                 string
	nl_dash_boundary   string
	dash_boundary_dash string
	dash_boundary      string
	parts_read         int
	current            bool
}

// new_multipart_reader reads body as parts separated by boundary.
pub fn new_multipart_reader(body string, boundary string) MultipartReader {
	b := '\r\n--' + boundary + '--'
	return MultipartReader{
		body:               body
		nl:                 b[..2]
		nl_dash_boundary:   b[..b.len - 2]
		dash_boundary_dash: b[2..]
		dash_boundary:      b[2..b.len - 2]
	}
}

// read_slice is bufio.Reader.ReadSlice: the bytes through delim, or the
// buffer's worth with buffer full, or what is left at the end.
fn (mut r MultipartReader) read_slice(delim u8) (string, string) {
	rest := r.body[r.pos..]
	window := if rest.len > peek_buffer_size { rest[..peek_buffer_size] } else { rest }
	i := window.index_u8(delim)
	if i >= 0 {
		r.pos += i + 1
		return rest[..i + 1], ''
	}
	if rest.len >= peek_buffer_size {
		r.pos += peek_buffer_size
		return window, err_buffer_full
	}
	r.pos = r.body.len
	return rest, err_eof
}

// read_line is bufio.Reader.ReadLine with its pieces joined: a line
// without its end, or EOF.
fn (mut r MultipartReader) read_line(lim i64) !string {
	if r.pos >= r.body.len {
		return error(err_eof)
	}
	rest := r.body[r.pos..]
	i := rest.index_u8(`\n`)
	mut line := ''
	if i >= 0 {
		line = rest[..i]
		r.pos += i + 1
		if line.ends_with('\r') {
			line = line[..line.len - 1]
		}
	} else {
		line = rest
		r.pos = r.body.len
	}
	if lim >= 0 && i64(line.len) > lim {
		return error('message too large')
	}
	return line
}

fn trim_lwsp(s string) string {
	mut i := 0
	for i < s.len && (s[i] == ` ` || s[i] == `\t`) {
		i++
	}
	mut n := s.len
	for n > i && (s[n - 1] == ` ` || s[n - 1] == `\t`) {
		n--
	}
	return s[i..n]
}


// read_continued_line reads a header line with its continuation lines.
fn (mut r MultipartReader) read_continued_line(lim_in i64) !string {
	line := r.read_line(lim_in)!
	if line.len == 0 {
		return line
	}
	if !line.contains(':') {
		return error('malformed MIME header: missing colon: ${go_quote(line)}')
	}
	mut buf := trim_lwsp(line)
	mut lim := if lim_in < 0 { i64(9223372036854775807) } else { lim_in }
	lim -= i64(buf.len)
	for r.skip_space() > 0 {
		buf += ' '
		if i64(buf.len) >= lim {
			return error('message too large')
		}
		more := r.read_line(lim - i64(buf.len)) or { break }
		buf += trim_lwsp(more)
	}
	return buf
}

fn (mut r MultipartReader) skip_space() int {
	mut n := 0
	for r.pos < r.body.len && (r.body[r.pos] == ` ` || r.body[r.pos] == `\t`) {
		r.pos++
		n++
	}
	return n
}

fn valid_header_field_byte(c u8) bool {
	if (c >= `0` && c <= `9`) || (c >= `a` && c <= `z`) || (c >= `A` && c <= `Z`) {
		return true
	}
	return c in [`!`, `#`, `$`, `%`, `&`, `'`, `*`, `+`, `-`, `.`, `^`, `_`, `\``, `|`, `~`]
}

fn valid_header_value_byte(c u8) bool {
	return (c >= 0x21 && c <= 0x7e) || c == 0x20 || c == 0x09 || c >= 0x80
}


// canonical_header_key is Go's canonicalMIMEHeaderKey.
fn canonical_header_key(a string) (string, bool) {
	if a.len == 0 {
		return '', false
	}
	mut no_canon := false
	for c in a {
		if valid_header_field_byte(c) {
			continue
		}
		if c == ` ` {
			no_canon = true
			continue
		}
		return a, false
	}
	if no_canon {
		return a, true
	}
	mut b := a.bytes()
	mut upper := true
	for i, c0 in b {
		mut c := c0
		if upper && c >= `a` && c <= `z` {
			c -= 32
		} else if !upper && c >= `A` && c <= `Z` {
			c += 32
		}
		b[i] = c
		upper = c == `-`
	}
	return b.bytestr(), true
}

// read_mime_header is Go's readMIMEHeader with multipart's limits.
fn (mut r MultipartReader) read_mime_header() !map[string][]string {
	mut m := map[string][]string{}
	mut max_memory := max_mime_header_size - 400
	mut max_headers := max_mime_headers
	if r.pos < r.body.len && (r.body[r.pos] == ` ` || r.body[r.pos] == `\t`) {
		line := r.read_line(80)!
		return error('malformed MIME header initial line: ${go_quote(line)}')
	}
	for {
		kv := r.read_continued_line(max_memory) or {
			if err.msg() == err_eof {
				return error(err_eof)
			}
			return err
		}
		if kv.len == 0 {
			return m
		}
		colon := kv.index_u8(`:`)
		if colon < 0 {
			return error('malformed MIME header line: ${go_quote(kv)}')
		}
		key, ok := canonical_header_key(kv[..colon])
		if !ok {
			return error('malformed MIME header line: ${go_quote(kv)}')
		}
		v := kv[colon + 1..]
		for c in v {
			if !valid_header_value_byte(c) {
				return error('malformed MIME header line: ${go_quote(kv)}')
			}
		}
		max_headers--
		if max_headers < 0 {
			return error('message too large')
		}
		value := v.trim_left(' \t')
		if key !in m {
			max_memory -= i64(key.len)
			max_memory -= 200
		}
		max_memory -= i64(value.len)
		if max_memory < 0 {
			return error('message too large')
		}
		mut list := m[key] or { []string{} }
		list << value
		m[key] = list
	}
	return m
}

// scan_until_boundary is Go's scanUntilBoundary over what is left of the
// body: how many bytes are the part's, and the error that ends them.
fn (r &MultipartReader) scan_until_boundary(buf string, total i64) (int, string) {
	read_err := err_unexpected_eof
	if total == 0 {
		if buf.starts_with(r.dash_boundary) {
			match r.match_after_prefix(buf, r.dash_boundary) {
				-1 { return r.dash_boundary.len, '' }
				0 { return 0, '' }
				else { return 0, err_eof }
			}
		}
		if r.dash_boundary.starts_with(buf) {
			return 0, read_err
		}
	}
	i := buf.index(r.nl_dash_boundary) or { -1 }
	if i >= 0 {
		match r.match_after_prefix(buf[i..], r.nl_dash_boundary) {
			-1 { return i + r.nl_dash_boundary.len, '' }
			0 { return i, '' }
			else { return i, err_eof }
		}
	}
	if r.nl_dash_boundary.starts_with(buf) {
		return 0, read_err
	}
	j := buf.last_index_u8(r.nl_dash_boundary[0])
	if j >= 0 && r.nl_dash_boundary.starts_with(buf[j..]) {
		return j, ''
	}
	return buf.len, read_err
}

// match_after_prefix reports whether buf, which starts with prefix, is a
// boundary: +1 yes, -1 no. All of the body is at hand, so the answer is
// never "read more".
fn (r &MultipartReader) match_after_prefix(buf string, prefix string) int {
	if buf.len == prefix.len {
		return 1
	}
	c := buf[prefix.len]
	if c == ` ` || c == `\t` || c == `\r` || c == `\n` {
		return 1
	}
	if c == `-` {
		if buf.len == prefix.len + 1 {
			return -1
		}
		if buf[prefix.len + 1] == `-` {
			return 1
		}
	}
	return -1
}

// read_part_data reads a part's bytes up to its boundary, and the error
// that ends them: EOF at the boundary.
fn (mut r MultipartReader) read_part_data() (string, string) {
	mut total := i64(0)
	mut out := strings.new_builder(256)
	for {
		buf := r.body[r.pos..]
		n, err := r.scan_until_boundary(buf, total)
		if n == 0 && err == '' {
			// Only at a boundary that ends the body exactly; Go reads
			// on and finds the end.
			return out.str(), err_unexpected_eof
		}
		out.write_string(buf[..n])
		r.pos += n
		total += i64(n)
		if err != '' {
			return out.str(), err
		}
	}
	return out.str(), ''
}

// next_part returns the next part, and false after the last one.
pub fn (mut r MultipartReader) next_part() !(Part, bool) {
	if r.current {
		// Go's Part.Close reads what is left of the part.
		r.read_part_data()
		r.current = false
	}
	if r.dash_boundary == '--' {
		return multipart_error('multipart: boundary is empty')
	}
	mut expect_new_part := false
	for {
		line, err := r.read_slice(`\n`)
		if err == err_eof && r.is_final_boundary(line) {
			return Part{}, false
		}
		if err != '' {
			return multipart_error('multipart: NextPart: ${err}')
		}
		if r.is_boundary_delimiter_line(line) {
			r.parts_read++
			header := r.read_mime_header() or {
				// Go returns io.EOF itself, which ends the parts.
				if err.msg() == err_eof {
					return Part{}, false
				}
				return err
			}
			r.current = true
			mut data, mut data_err := r.read_part_data()
			if cte := header['Content-Transfer-Encoding'] {
				if cte.len > 0 && cte[0].to_lower() == 'quoted-printable' {
					mut h := header.clone()
					h.delete('Content-Transfer-Encoding')
					data, data_err = decode_quoted_printable(data, data_err)
					r.current = false
					return Part{
						header: h
						data:   data
						err:    data_err
					}, true
				}
			}
			r.current = false
			return Part{
				header: header
				data:   data
				err:    data_err
			}, true
		}
		if r.is_final_boundary(line) {
			return Part{}, false
		}
		if expect_new_part {
			return multipart_error('multipart: expecting a new Part; got line ${go_quote(line)}')
		}
		if r.parts_read == 0 {
			continue
		}
		if line == r.nl {
			expect_new_part = true
			continue
		}
		return multipart_error('multipart: unexpected line in Next(): ${go_quote(line)}')
	}
	return Part{}, false
}

fn skip_lwsp_char(b string) string {
	mut i := 0
	for i < b.len && (b[i] == ` ` || b[i] == `\t`) {
		i++
	}
	return b[i..]
}

fn (r &MultipartReader) is_final_boundary(line string) bool {
	if !line.starts_with(r.dash_boundary_dash) {
		return false
	}
	rest := skip_lwsp_char(line[r.dash_boundary_dash.len..])
	return rest.len == 0 || rest == r.nl
}

fn (mut r MultipartReader) is_boundary_delimiter_line(line string) bool {
	if !line.starts_with(r.dash_boundary) {
		return false
	}
	rest := skip_lwsp_char(line[r.dash_boundary.len..])
	if r.parts_read == 0 && rest.len == 1 && rest[0] == `\n` {
		r.nl = r.nl[1..]
		r.nl_dash_boundary = r.nl_dash_boundary[1..]
	}
	return rest == r.nl
}

// read_all returns the part's data, or the error that cut it short.
pub fn (p &Part) read_all() !string {
	if p.err != '' && p.err != err_eof {
		return error(p.err)
	}
	return p.data
}

fn (mut p Part) parse_content_disposition() {
	v := (p.header['Content-Disposition'] or { [''] })[0]
	p.parsed = true
	disposition, params := parse_media_type(v) or {
		p.disposition = ''
		p.disposition_params = map[string]string{}
		return
	}
	p.disposition = disposition
	p.disposition_params = params.clone()
}

// form_name is the part's name in a form-data Content-Disposition.
pub fn (mut p Part) form_name() string {
	if !p.parsed {
		p.parse_content_disposition()
	}
	if p.disposition != 'form-data' {
		return ''
	}
	return p.disposition_params['name'] or { '' }
}

// file_name is the last element of the part's filename parameter.
pub fn (mut p Part) file_name() string {
	if !p.parsed {
		p.parse_content_disposition()
	}
	filename := p.disposition_params['filename'] or { '' }
	if filename == '' {
		return ''
	}
	return base_name(filename)
}

// has_file_name reports whether the Content-Disposition names a file, even
// an empty one: a browser's empty file input.
pub fn (p &Part) has_file_name() bool {
	v := (p.header['Content-Disposition'] or { [''] })[0]
	_, params := parse_media_type(v) or { return false }
	return 'filename' in params
}

// base_name is Go's filepath.Base on Unix.
pub fn base_name(path_in string) string {
	if path_in == '' {
		return '.'
	}
	mut path := path_in
	for path.len > 0 && path[path.len - 1] == `/` {
		path = path[..path.len - 1]
	}
	i := path.last_index_u8(`/`)
	if i >= 0 {
		path = path[i + 1..]
	}
	if path == '' {
		return '/'
	}
	return path
}

// decode_quoted_printable is Go's quotedprintable.Reader read to its end
// over data that ended with source_err.
fn decode_quoted_printable(data string, source_err string) (string, string) {
	mut out := []u8{cap: data.len}
	mut pos := 0
	for {
		// ReadSlice('\n') through a 4096-byte buffer.
		if pos >= data.len && source_err != '' {
			return out.bytestr(), source_err
		}
		rest := data[pos..]
		window := if rest.len > peek_buffer_size { rest[..peek_buffer_size] } else { rest }
		mut whole := ''
		mut rerr := ''
		i := window.index_u8(`\n`)
		if i >= 0 {
			whole = rest[..i + 1]
		} else if rest.len >= peek_buffer_size {
			whole = window
			rerr = err_buffer_full
		} else {
			whole = rest
			rerr = source_err
		}
		pos += whole.len
		has_lf := whole.ends_with('\n')
		has_cr := whole.ends_with('\r\n')
		mut line := whole.trim_right('\n\r \t')
		if line.ends_with('=') {
			right_stripped := whole[line.len..].trim_left(' \t')
			line = line[..line.len - 1]
			if !right_stripped.starts_with('\n') && !right_stripped.starts_with('\r\n')
				&& !(right_stripped.len == 0 && line.len > 0 && rerr == err_eof) {
				rerr = 'quotedprintable: invalid bytes after =: ${go_quote(right_stripped)}'
			}
		} else if has_lf {
			line += if has_cr { '\r\n' } else { '\n' }
		}
		mut k := 0
		for k < line.len {
			mut b := line[k]
			if b == `=` {
				if hb := read_hex_byte(line[k + 1..]) {
					b = hb
					k += 2
				} else {
					if line.len - k >= 2 && line[k + 1] != `\r` && line[k + 1] != `\n` {
						b = `=`
					} else {
						msg := if line.len - k < 3 {
							err_unexpected_eof
						} else {
							hex_error(line[k + 1..])
						}
						return out.bytestr(), msg
					}
				}
			} else if b == `\t` || b == `\r` || b == `\n` || b >= 0x80 {
			} else if b < ` ` || b > `~` {
				return out.bytestr(), 'quotedprintable: invalid unescaped byte 0x${b:02x} in body'
			}
			out << b
			k++
		}
		if rerr != '' {
			return out.bytestr(), rerr
		}
	}
	return out.bytestr(), ''
}

fn from_hex(b u8) ?u8 {
	return if b >= `0` && b <= `9` {
		b - `0`
	} else if b >= `A` && b <= `F` {
		b - `A` + 10
	} else if b >= `a` && b <= `f` {
		b - `a` + 10
	} else {
		none
	}
}

fn read_hex_byte(v string) ?u8 {
	if v.len < 2 {
		return none
	}
	hb := from_hex(v[0])?
	lb := from_hex(v[1])?
	return (hb << 4) | lb
}

fn hex_error(v string) string {
	bad := if _ := from_hex(v[0]) { v[1] } else { v[0] }
	return 'quotedprintable: invalid hex byte 0x${bad:02x}'
}

// go_quote is Go's strconv.Quote for the bytes of s.
pub fn go_quote(s string) string {
	mut b := strings.new_builder(s.len + 2)
	b.write_u8(`"`)
	mut i := 0
	for i < s.len {
		c := s[i]
		if c >= 0x80 {
			r, n := decode_rune(s, i)
			if r == 0xFFFD && n == 1 {
				b.write_string('\\x${c:02x}')
			} else if is_print_rune(r) {
				b.write_string(s[i..i + n])
			} else if r < 0x10000 {
				b.write_string('\\u${u32(r):04x}')
			} else {
				b.write_string('\\U${u32(r):08x}')
			}
			i += n
			continue
		}
		match c {
			`"` { b.write_string('\\"') }
			`\\` { b.write_string('\\\\') }
			`\a` { b.write_string('\\a') }
			`\b` { b.write_string('\\b') }
			`\f` { b.write_string('\\f') }
			`\n` { b.write_string('\\n') }
			`\r` { b.write_string('\\r') }
			`\t` { b.write_string('\\t') }
			`\v` { b.write_string('\\v') }
			else {
				if c < 0x20 || c == 0x7f {
					b.write_string('\\x${c:02x}')
				} else {
					b.write_u8(c)
				}
			}
		}
		i++
	}
	b.write_u8(`"`)
	return b.str()
}

fn is_print_rune(r rune) bool {
	return unicode.is_print(r)
}
