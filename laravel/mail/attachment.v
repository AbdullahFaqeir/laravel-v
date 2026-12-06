module mail

import context
import net.http
import net.urllib
import os
import laravel.mime
import time

// attachment_limit is the most an email's attachments may hold together:
// 25 MiB.
pub const attachment_limit = 25 << 20

// Attachment is a file an email carries: bytes, a file, an upload, a file
// on one of the application's disks, a file from a Files, or a file at an
// HTTPS URL.
pub struct Attachment {
	data   []u8
	file   string
	upload bool
	// disk names the application disk file is on.
	disk string
	// files is what file is read from: a disk once the mailer opens it,
	// or the Files given to attach_files.
	files ?Files
	url   string
	// base is the application's root, which relative files are read from.
	base         string
	name         string
	content_type string
	content_id   string
}

// attach_data attaches bytes as a file with a name.
pub fn attach_data(data []u8, name string) Attachment {
	return Attachment{
		data: data
		name: name
	}
}

// Upload is a file a visitor uploaded, such as a web.Upload.
pub interface Upload {
	path string
	content_type() string
}

// attach_upload attaches an uploaded file under a name, with the content
// type read from its contents. The email reads the file when it renders,
// before the request ends and the upload is removed.
pub fn attach_upload(upload Upload, name string) Attachment {
	return Attachment{
		file:         upload.path
		upload:       true
		name:         name
		content_type: upload.content_type()
	}
}

// attach_file attaches a file on disk, read when the email is sent. A
// relative path is read from the application's root.
pub fn attach_file(path string) Attachment {
	return Attachment{
		file: path
	}
}

// Files is somewhere files are read from by a slash-separated path, as a
// storage disk is, like Go's fs.FS.
pub interface Files {
	// read_file returns the file at path, or its first limit+1 bytes when
	// it's larger.
	read_file(ctx context.Context, path string, limit i64) ![]u8
}

// attach_disk attaches the file at path on the application's disk named
// disk, read when the email is sent, so a queued email carries the path
// rather than the file:
//
//	mail.attach_disk('s3', 'contracts/8f3a.pdf').as('Contract.pdf')
pub fn attach_disk(disk string, path string) Attachment {
	return Attachment{
		disk: disk
		file: path
	}
}

// attach_files attaches the file at path in files, read when the email is
// sent. An email with one can't be queued: attach a disk's file with
// attach_disk.
pub fn attach_files(files Files, path string) Attachment {
	return Attachment{
		files: files
		file:  path
	}
}

// attach_url attaches the file at an HTTPS URL. A provider that fetches
// URLs itself, such as Resend, is given the URL; other transports
// download the file when they send the email.
pub fn attach_url(link string) Attachment {
	return Attachment{
		url: link
	}
}

// as returns the attachment under another file name.
pub fn (a Attachment) as(name string) Attachment {
	return Attachment{
		...a
		name: name
	}
}

// with_mime returns the attachment with a content type of its own, in
// place of the one its file name gives.
pub fn (a Attachment) with_mime(content_type string) Attachment {
	return Attachment{
		...a
		content_type: content_type
	}
}

// name is the attachment's file name: the one it was given, or the last
// part of its path or URL, or attachment.
pub fn (a Attachment) name() string {
	if a.name != '' {
		return a.name
	}
	mut name := ''
	if a.url != '' {
		link := a.url.all_before('?').all_before('#')
		name = path_base(link)
	} else if a.files != none || a.disk != '' {
		name = path_base(a.file)
	} else if a.file != '' {
		name = os.base(a.file)
	}
	if name == '' || name == '.' || name == '/' {
		return 'attachment'
	}
	return name
}

// path_base is the last element of a slash-separated path, as Go's
// path.Base gives it.
fn path_base(p string) string {
	if p == '' {
		return '.'
	}
	trimmed := p.trim_right('/')
	if trimmed == '' {
		return '/'
	}
	return trimmed.all_after_last('/')
}

// content_type is the attachment's MIME type: its own, or the one its
// file name's extension gives, or application/octet-stream.
pub fn (a Attachment) content_type() string {
	if a.content_type != '' {
		return a.content_type
	}
	found := mime.type_by_extension(mime.extension(a.name()))
	return if found != '' { found } else { 'application/octet-stream' }
}

// content_id is the ID an inline image is shown by, or empty.
pub fn (a Attachment) content_id() string {
	return a.content_id
}

// url is the URL the attachment was attached from, or empty.
pub fn (a Attachment) url() string {
	return a.url
}

// read returns the attachment's contents, at most attachment_limit bytes.
pub fn (a Attachment) read(ctx context.Context) ![]u8 {
	return a.read_within(ctx, attachment_limit)
}

fn (a Attachment) read_within(ctx context.Context, limit i64) ![]u8 {
	mut contents := []u8{}
	if a.url != '' {
		contents = download(a.url, limit) or {
			return error("mail: couldn't read the attachment ${a.name()}: ${err.msg()}")
		}
	} else if files := a.files {
		contents = files.read_file(ctx, a.file, limit) or {
			return error("mail: couldn't read the attachment ${a.name()}: ${err.msg()}")
		}
	} else if a.disk != '' {
		return error("mail: couldn't read the attachment ${a.name()}: the disk ${a.disk} isn't open: send the email with a mailer that has disks")
	} else if a.file != '' {
		path := if os.is_abs_path(a.file) { a.file } else { os.join_path(a.base, a.file) }
		contents = read_limited(path, limit) or {
			return error("mail: couldn't read the attachment ${a.name()}: ${err.msg()}")
		}
	} else {
		contents = a.data
	}
	if contents.len > limit {
		return too_large(a.name())
	}
	return contents
}

// read_limited reads a file's first limit+1 bytes.
fn read_limited(path string, limit i64) ![]u8 {
	mut f := os.open(path)!
	defer {
		f.close()
	}
	mut out := []u8{}
	mut buf := []u8{len: 32 * 1024}
	for i64(out.len) <= limit {
		n := f.read(mut buf) or { break }
		if n <= 0 {
			break
		}
		out << buf[..n]
	}
	if i64(out.len) > limit + 1 {
		return out[..limit + 1]
	}
	return out
}

fn download(link string, limit i64) ![]u8 {
	res := http.fetch(
		url:           link
		method:        .get
		read_timeout:  30 * time.second
		write_timeout: 30 * time.second
		max_retries:   1
	)!
	if res.status_code < 200 || res.status_code > 299 {
		return error('${link} answered ${res.status_code} ${res.status_msg}')
	}
	if i64(res.body.len) > limit + 1 {
		return res.body[..limit + 1].bytes()
	}
	return res.body.bytes()
}

// bind gives the attachment the application's root, reads an upload into
// memory, and opens a disk's file with disks.
fn (a Attachment) bind(base string, disks ?DiskOpener) !Attachment {
	mut bound := Attachment{
		...a
		base: base
	}
	if a.upload {
		contents := bound.read(context.background())!
		return Attachment{
			...bound
			data:   contents
			file:   ''
			upload: false
		}
	}
	if a.disk == '' || a.files != none {
		return bound
	}
	open := disks or {
		return error('mail: the attachment ${a.name()} is on the disk ${a.disk}, but the mailer has no disks')
	}
	files := open(a.disk) or {
		return error('mail: the attachment ${a.name()} is on the disk ${a.disk}: ${err.msg()}')
	}
	return Attachment{
		...bound
		files: files
	}
}

// DiskOpener opens an application's disk by name for attachments.
pub type DiskOpener = fn (name string) !Files

fn (a Attachment) check() ! {
	check_line(a.name(), "an attachment's file name")!
	check_media_type(a.content_type()) or {
		return error("mail: the attachment ${a.name()} has the content type ${go_quote(a.content_type())}, which isn't valid: ${err.msg()}")
	}
	if a.content_id != '' {
		check_token(a.content_id, "an inline image's content ID")!
	}
	if a.url != '' {
		parsed := urllib.parse(a.url) or {
			return error("mail: the attachment ${a.name()} must use HTTPS and can't include credentials in its URL")
		}
		// An @ in the authority carries credentials, even empty ones.
		authority := a.url.all_after('//').all_before('/').all_before('?').all_before('#')
		if parsed.scheme != 'https' || parsed.host == '' || authority.contains('@') {
			return error("mail: the attachment ${a.name()} must use HTTPS and can't include credentials in its URL")
		}
	}
}

fn too_large(name string) IError {
	return error("mail: the attachment ${name} takes the email's attachments over ${attachment_limit >> 20} MiB")
}
