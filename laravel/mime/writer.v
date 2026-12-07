module mime

import crypto.rand
import net.http.mime as types
import strings

// Writing MIME, after Go's mime and mime/multipart packages: media types
// with parameters, quoted-printable text and multipart bodies.

const upperhex = '0123456789ABCDEF'

// builtin_types is Go's built-in table of types by extension.
const builtin_types = {
	'.ai':    'application/postscript'
	'.apk':   'application/vnd.android.package-archive'
	'.apng':  'image/apng'
	'.avif':  'image/avif'
	'.bin':   'application/octet-stream'
	'.bmp':   'image/bmp'
	'.com':   'application/octet-stream'
	'.css':   'text/css; charset=utf-8'
	'.csv':   'text/csv; charset=utf-8'
	'.doc':   'application/msword'
	'.docx':  'application/vnd.openxmlformats-officedocument.wordprocessingml.document'
	'.ehtml': 'text/html; charset=utf-8'
	'.eml':   'message/rfc822'
	'.eps':   'application/postscript'
	'.exe':   'application/octet-stream'
	'.flac':  'audio/flac'
	'.gif':   'image/gif'
	'.gz':    'application/gzip'
	'.htm':   'text/html; charset=utf-8'
	'.html':  'text/html; charset=utf-8'
	'.ico':   'image/vnd.microsoft.icon'
	'.ics':   'text/calendar; charset=utf-8'
	'.jfif':  'image/jpeg'
	'.jpeg':  'image/jpeg'
	'.jpg':   'image/jpeg'
	'.js':    'text/javascript; charset=utf-8'
	'.json':  'application/json'
	'.m4a':   'audio/mp4'
	'.mjs':   'text/javascript; charset=utf-8'
	'.mp3':   'audio/mpeg'
	'.mp4':   'video/mp4'
	'.oga':   'audio/ogg'
	'.ogg':   'audio/ogg'
	'.ogv':   'video/ogg'
	'.opus':  'audio/ogg'
	'.pdf':   'application/pdf'
	'.pjp':   'image/jpeg'
	'.pjpeg': 'image/jpeg'
	'.png':   'image/png'
	'.ppt':   'application/vnd.ms-powerpoint'
	'.pptx':  'application/vnd.openxmlformats-officedocument.presentationml.presentation'
	'.ps':    'application/postscript'
	'.rdf':   'application/rdf+xml'
	'.rtf':   'application/rtf'
	'.shtml': 'text/html; charset=utf-8'
	'.svg':   'image/svg+xml'
	'.text':  'text/plain; charset=utf-8'
	'.tif':   'image/tiff'
	'.tiff':  'image/tiff'
	'.txt':   'text/plain; charset=utf-8'
	'.vtt':   'text/vtt; charset=utf-8'
	'.wasm':  'application/wasm'
	'.wav':   'audio/wav'
	'.weba':  'audio/webm'
	'.webm':  'video/webm'
	'.webp':  'image/webp'
}

// type_by_extension returns the type of a file extension with its dot, such
// as .csv, as Go's mime.TypeByExtension does: Go's built-in table first,
// matched as written and then in lower case, then V's table, standing in
// for the system's database that Go adds on Unix, with text types in UTF-8.
// It's empty for an unknown extension.
pub fn type_by_extension(ext string) string {
	if found := builtin_types[ext] {
		return found
	}
	lower := ext.to_lower()
	if found := builtin_types[lower] {
		return found
	}
	if !lower.starts_with('.') || lower.len < 2 {
		return ''
	}
	found := types.get_mime_type(lower[1..])
	if found.starts_with('text/') && !found.contains('charset') {
		return found + '; charset=utf-8'
	}
	return found
}

// extension returns the extension of a file name, from its last dot, as
// Go's path.Ext does, or an empty string.
pub fn extension(name string) string {
	mut i := name.len - 1
	for i >= 0 && name[i] != `/` {
		if name[i] == `.` {
			return name[i..]
		}
		i--
	}
	return ''
}

fn is_token(s string) bool {
	return s != '' && s.bytes().all(is_token_char(it))
}

// needs_encoding reports whether s has a character other than printable
// ASCII and tab, as Go's mime package checks it.
fn needs_encoding(s string) bool {
	for c in s.bytes() {
		if (c < ` ` || c > `~`) && c != `\t` {
			return true
		}
	}
	return false
}

// format_media_type writes a media type and its parameters, as Go's
// mime.FormatMediaType does: in lower case, with the parameters sorted, a
// value quoted when it isn't a token, and one with other than printable
// ASCII written as RFC 2231 UTF-8. It's empty when the type or a
// parameter's name isn't a token.
pub fn format_media_type(t string, params map[string]string) string {
	mut b := strings.new_builder(t.len + 32)
	if !t.contains('/') {
		if !is_token(t) {
			return ''
		}
		b.write_string(t.to_lower())
	} else {
		major := t.all_before('/')
		sub := t.all_after('/')
		if !is_token(major) || !is_token(sub) {
			return ''
		}
		b.write_string(major.to_lower())
		b.write_u8(`/`)
		b.write_string(sub.to_lower())
	}
	mut names := params.keys()
	names.sort()
	for attribute in names {
		value := params[attribute]
		b.write_string('; ')
		if !is_token(attribute) {
			return ''
		}
		b.write_string(attribute.to_lower())
		if needs_encoding(value) {
			b.write_string("*=utf-8''")
			for ch in value.bytes() {
				if ch <= ` ` || ch >= 0x7f || ch == `*` || ch == `'` || ch == `%` || is_tspecial(ch) {
					b.write_u8(`%`)
					b.write_u8(upperhex[ch >> 4])
					b.write_u8(upperhex[ch & 0x0f])
				} else {
					b.write_u8(ch)
				}
			}
			continue
		}
		b.write_u8(`=`)
		if is_token(value) {
			b.write_string(value)
			continue
		}
		b.write_u8(`"`)
		for ch in value.bytes() {
			if ch == `"` || ch == `\\` {
				b.write_u8(`\\`)
			}
			b.write_u8(ch)
		}
		b.write_u8(`"`)
	}
	return b.str()
}

// quoted_printable encodes text as Go's quotedprintable.Writer does, not
// in binary mode: lines of at most 76 characters with soft breaks, CRLF
// line ends for CR, LF and CRLF, and spaces and tabs before a line end
// encoded.
pub fn quoted_printable(text []u8) []u8 {
	mut w := QPWriter{}
	w.write(text)
	w.close()
	return w.out
}

const line_max_len = 76

struct QPWriter {
mut:
	out  []u8
	line []u8 = []u8{len: 78}
	i    int
	cr   bool
}

fn (mut w QPWriter) write(p []u8) {
	mut n := 0
	for i, c in p {
		if (c >= `!` && c <= `~` && c != `=`) || c == ` ` || c == `\t` || c == `\n` || c == `\r` {
			continue
		}
		if i > n {
			w.write_plain(p[n..i])
			n = i
		}
		w.encode(c)
		n++
	}
	if n < p.len {
		w.write_plain(p[n..])
	}
}

fn (mut w QPWriter) close() {
	w.check_last_byte()
	w.flush()
}

fn (mut w QPWriter) write_plain(p []u8) {
	for c in p {
		if c == `\n` || c == `\r` {
			if w.cr && c == `\n` {
				w.cr = false
				continue
			}
			if c == `\r` {
				w.cr = true
			}
			w.check_last_byte()
			w.insert_crlf()
			continue
		}
		if w.i == line_max_len - 1 {
			w.insert_soft_line_break()
		}
		w.line[w.i] = c
		w.i++
		w.cr = false
	}
}

fn (mut w QPWriter) encode(c u8) {
	if line_max_len - 1 - w.i < 3 {
		w.insert_soft_line_break()
	}
	w.line[w.i] = `=`
	w.line[w.i + 1] = upperhex[c >> 4]
	w.line[w.i + 2] = upperhex[c & 0x0f]
	w.i += 3
}

fn (mut w QPWriter) check_last_byte() {
	if w.i == 0 {
		return
	}
	c := w.line[w.i - 1]
	if c == ` ` || c == `\t` {
		w.i--
		w.encode(c)
	}
}

fn (mut w QPWriter) insert_soft_line_break() {
	w.line[w.i] = `=`
	w.i++
	w.insert_crlf()
}

fn (mut w QPWriter) insert_crlf() {
	w.line[w.i] = `\r`
	w.line[w.i + 1] = `\n`
	w.i += 2
	w.flush()
}

fn (mut w QPWriter) flush() {
	w.out << w.line[..w.i]
	w.i = 0
}

// MultipartWriter writes a multipart body, as Go's multipart.Writer does.
pub struct MultipartWriter {
pub:
	// boundary is 30 random bytes in hex, unless one is given.
	boundary string
mut:
	out   []u8
	parts int
}

// new_multipart_writer returns a writer with a random boundary.
pub fn new_multipart_writer() MultipartWriter {
	bytes := rand.bytes(30) or { panic('mime: no random bytes for a boundary: ${err}') }
	return MultipartWriter{
		boundary: bytes.hex()
	}
}

// create_part starts a part with its headers, written sorted by name.
pub fn (mut w MultipartWriter) create_part(header map[string][]string) {
	if w.parts > 0 {
		w.out << '\r\n--${w.boundary}\r\n'.bytes()
	} else {
		w.out << '--${w.boundary}\r\n'.bytes()
	}
	w.parts++
	mut names := header.keys()
	names.sort()
	for name in names {
		for value in header[name] {
			w.out << '${name}: ${value}\r\n'.bytes()
		}
	}
	w.out << '\r\n'.bytes()
}

// write writes to the part create_part started.
pub fn (mut w MultipartWriter) write(data []u8) {
	w.out << data
}

// take returns what was written since the last take, for a body sent as
// it is written.
pub fn (mut w MultipartWriter) take() []u8 {
	out := w.out.clone()
	w.out.clear()
	return out
}

// close ends the body and returns it.
pub fn (mut w MultipartWriter) close() []u8 {
	w.out << '\r\n--${w.boundary}--\r\n'.bytes()
	return w.out
}
