module httpclient

import crypto.rand
import io
import net.http.mime as types
import os

// Payload is the body a client sends: bytes, a form or a file.
struct Payload {
	bytes        []u8
	has_bytes    bool
	form         Values
	has_form     bool
	file         string
	content_type string
}

// Attachment is a file uploaded in a multipart form with Client.attach.
// attach_data makes one from bytes, and attach_file from a file on disk.
pub struct Attachment {
	name         string
	content_type string
	data         []u8
	path         string
}

// attach_data makes an attachment of data, sent as the file name.
pub fn attach_data(data []u8, name string) Attachment {
	return Attachment{
		name: name
		data: data.clone()
	}
}

// attach_file makes an attachment of the file at path, read as the
// request is sent, again for each retry. A relative path is read from
// the application's base path, and the file name is the path's last
// element.
pub fn attach_file(path string) Attachment {
	return Attachment{
		name: os.base(path)
		path: path
	}
}

// as returns the attachment sent as another file name. A name with a line
// break or another control character fails the request.
pub fn (a Attachment) as(name string) Attachment {
	return Attachment{
		...a
		name: name
	}
}

// with_mime returns the attachment sent with content_type, in place of
// the type its file name gives.
pub fn (a Attachment) with_mime(content_type string) Attachment {
	return Attachment{
		...a
		content_type: content_type
	}
}

// name returns the file name the attachment is sent as.
pub fn (a Attachment) name() string {
	return a.name
}

// content_type returns the attachment's MIME type: the one with_mime set,
// or the one its file name's extension gives, or
// application/octet-stream.
pub fn (a Attachment) content_type() string {
	if a.content_type != '' {
		return a.content_type
	}
	dot := a.name.last_index('.') or { -1 }
	if dot >= 0 {
		found := types.get_mime_type(a.name[dot + 1..].to_lower())
		if found != '' {
			return found.all_before(';').trim_space()
		}
	}
	return 'application/octet-stream'
}

// AttachedFile is an attachment and the form field it's sent under.
struct AttachedFile {
	field string
	file  Attachment
}

// BodyOf is the body a client sends, if any.
struct BodyOf {
	body ?&Outgoing
}

// outgoing returns the body c sends, if any.
fn (c Client) outgoing() !BodyOf {
	if c.attachments.len > 0 {
		return BodyOf{
			body: c.multipart()!
		}
	}
	p := c.payload
	if p.has_form {
		return BodyOf{
			body: bytes_body(p.form.encode().bytes(), 'application/x-www-form-urlencoded')
		}
	}
	if p.file != '' {
		path := c.path(p.file)
		if !os.is_file(path) {
			return error("httpclient: the body file can't be read: open ${path}: no such file or directory")
		}
		size := os.file_size(path)
		return BodyOf{
			body: &Outgoing{
				length:       i64(size)
				content_type: p.content_type
				write:        fn [path] (mut w io.Writer) ! {
					copy_file(mut w, path)!
				}
			}
		}
	}
	if p.has_bytes {
		return BodyOf{
			body: bytes_body(p.bytes, p.content_type)
		}
	}
	return BodyOf{}
}

fn bytes_body(body []u8, content_type string) &Outgoing {
	return &Outgoing{
		length:       body.len
		content_type: content_type
		write:        fn [body] (mut w io.Writer) ! {
			if body.len > 0 {
				w.write(body)!
			}
		}
	}
}

fn copy_file(mut w io.Writer, path string) ! {
	mut f := os.open(path)!
	defer {
		f.close()
	}
	mut buf := []u8{len: 32 * 1024}
	for {
		n := read_or_end(mut f, mut buf)!
		if n <= 0 {
			break
		}
		w.write(buf[..n])!
	}
}

// read_or_end reads into buf, and returns 0 at the end of the file.
fn read_or_end(mut f os.File, mut buf []u8) !int {
	return f.read(mut buf) or {
		if err is os.Eof || err is io.Eof {
			return 0
		}
		return err
	}
}

// multipart returns a multipart form of c's fields and attachments, which
// reads the files as the request is sent.
fn (c Client) multipart() !&Outgoing {
	if c.payload.has_bytes || c.payload.file != '' {
		return error("httpclient: files can't be attached to a JSON or raw body: give the other fields to form instead")
	}
	for attached in c.attachments {
		// A line break in a file name would let it rewrite its part's
		// headers.
		for r in attached.file.name.runes() {
			if r < 0x20 || (r >= 0x7f && r < 0xa0) {
				return error("httpclient: the file name of the ${attached.field} attachment can't hold a line break or another control character")
			}
		}
	}
	boundary := random_boundary()
	fields := c.payload.form
	attachments := c.attachments.clone()
	base := c.base_path
	return &Outgoing{
		length:       -1
		content_type: 'multipart/form-data; boundary=' + boundary
		write:        fn [boundary, fields, attachments, base] (mut w io.Writer) ! {
			write_multipart(mut w, boundary, fields, attachments, base)!
		}
	}
}

// random_boundary returns a boundary as Go's multipart writer makes one:
// 30 random bytes in hex.
fn random_boundary() string {
	bytes := rand.bytes(30) or { []u8{len: 30} }
	return bytes.hex()
}

fn write_multipart(mut w io.Writer, boundary string, fields Values, attachments []AttachedFile, base string) ! {
	mut first := true
	mut keys := map[string][]string(fields).keys()
	keys.sort()
	for key in keys {
		for value in fields[key] or { []string{} } {
			write_part_head(mut w, boundary, first, ['Content-Disposition: form-data; name="${escape_quotes(key)}"'])!
			first = false
			w.write(value.bytes())!
		}
	}
	for attached in attachments {
		write_part_head(mut w, boundary, first, [
			'Content-Disposition: form-data; name="${escape_quotes(attached.field)}"; filename="${escape_quotes(attached.file.name)}"',
			'Content-Type: ${attached.file.content_type()}',
		])!
		first = false
		if attached.file.path == '' {
			if attached.file.data.len > 0 {
				w.write(attached.file.data)!
			}
			continue
		}
		path := if os.is_abs_path(attached.file.path) {
			attached.file.path
		} else {
			os.join_path(base, attached.file.path)
		}
		copy_file(mut w, path) or {
			return error("httpclient: the ${attached.file.name} attachment can't be read: ${err.msg()}")
		}
	}
	w.write('\r\n--${boundary}--\r\n'.bytes())!
}

fn write_part_head(mut w io.Writer, boundary string, first bool, lines []string) ! {
	mut head := if first { '--${boundary}\r\n' } else { '\r\n--${boundary}\r\n' }
	for line in lines {
		head += line + '\r\n'
	}
	head += '\r\n'
	w.write(head.bytes())!
}

fn escape_quotes(s string) string {
	return s.replace('\\', '\\\\').replace('"', '\\"')
}

// path returns path, relative to the base path unless it's absolute.
fn (c Client) path(path string) string {
	if os.is_abs_path(path) {
		return path
	}
	return os.join_path(c.base_path, path)
}
