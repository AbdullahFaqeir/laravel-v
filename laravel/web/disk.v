module web

import context
import io
import os
import laravel.storage
import laravel.str

// disk_file answers with a file from a disk, to show in the browser, such
// as a PDF or an image:
//
//	return web.disk_file(storage.from(r), 'reports/monthly.pdf')
//
// The type is the one the disk gives, unless the response sets one. It
// answers a single byte range, a file that isn't there is a 404, and a
// sandboxing Content-Security-Policy keeps stored HTML from running
// scripts on the application's origin.
pub fn disk_file(disk storage.Disk, path string) Response {
	return disk_response(disk, path, 'inline', '')
}

// disk_download answers with a file from a disk as a download saved as
// name, or as the path's last element when name is empty, as disk_file
// does otherwise:
//
//	return web.disk_download(storage.from(r), 'invoices/${invoice.id}.pdf', 'Invoice.pdf')
//
// Authorize the visitor first.
pub fn disk_download(disk storage.Disk, path string, name string) Response {
	return disk_response(disk, path, 'attachment', name)
}

fn disk_response(disk storage.Disk, path string, kind string, name_in string) Response {
	name := if name_in != '' { name_in } else { path.all_after_last('/') }
	return Response{}.with_header('Content-Disposition', content_disposition(kind, name)).then(fn [disk, path] (mut r Request, mut res Response) ! {
		mut file := disk.read_stream(r.ctx, path) or {
			if storage.is_not_exist(err) || storage.is_invalid(err) {
				return HttpError{
					status: 404
					cause:  err
				}
			}
			return err
		}
		defer {
			file.close()
		}
		if res.header.get(.content_type) or { '' } == '' {
			res.header.set_custom('Content-Type', if file.content_type != '' {
				file.content_type
			} else {
				'application/octet-stream'
			}) or {}
		}
		res.header.set_custom('X-Content-Type-Options', 'nosniff') or {}
		res.header.set_custom('Content-Security-Policy', "sandbox; default-src 'none'") or {}
		res.header.set_custom('Accept-Ranges', 'bytes') or {}
		size := file.size
		start, end, ranged := byte_range(r.header.get_custom('Range') or { '' }, size)
		if ranged {
			if start < 0 {
				res.status = 416
				res.header.set_custom('Content-Range', 'bytes */${size}') or {}
				res.body = ''
				return
			}
			file.seek(start, 0)!
			mut part := []u8{len: int(end - start + 1)}
			mut read := 0
			for read < part.len {
				mut rest := unsafe { part[read..] }
				n := file.read(mut rest) or { break }
				read += n
			}
			res.status = 206
			res.header.set_custom('Content-Range', 'bytes ${start}-${end}/${size}') or {}
			res.body = part[..read].bytestr()
			return
		}
		res.body = file.read_all()!.bytestr()
	})
}

// byte_range reads a Range header for one range of a file of size bytes:
// its first and last byte, and whether it asked for a range. A range that
// can't be met has a start of -1.
fn byte_range(header string, size i64) (i64, i64, bool) {
	if !header.starts_with('bytes=') || header.contains(',') || size < 0 {
		return 0, 0, false
	}
	spec := header['bytes='.len..].trim_space()
	first := spec.all_before('-').trim_space()
	last := spec.all_after('-').trim_space()
	if !spec.contains('-') {
		return 0, 0, false
	}
	if first == '' {
		n := last.i64()
		if n <= 0 {
			return -1, 0, true
		}
		start := if n > size { i64(0) } else { size - n }
		return start, size - 1, true
	}
	start := first.i64()
	if start >= size {
		return -1, 0, true
	}
	mut end := if last == '' { size - 1 } else { last.i64() }
	if end >= size {
		end = size - 1
	}
	if end < start {
		return -1, 0, true
	}
	return start, end, true
}

// content_disposition builds a Content-Disposition, as the Go port does:
// an ASCII file name, and an exact UTF-8 one when they differ.
fn content_disposition(kind string, name string) string {
	mut fallback := []u8{}
	for r in name.runes() {
		if r == `%` {
			continue
		}
		if r < ` ` || r >= 0x7f || r == `"` || r == `\\` || r == `/` {
			fallback << `_`
		} else {
			fallback << u8(r)
		}
	}
	value := '${kind}; filename="${fallback.bytestr()}"'
	if fallback.bytestr() == name {
		return value
	}
	mut exact := []u8{}
	hex := '0123456789ABCDEF'
	for b in name.bytes() {
		if b < 0x80 && (b.is_letter() || b.is_digit() || '!#$&+-.^_`|~'.contains_u8(b)) {
			exact << b
		} else {
			exact << `%`
			exact << hex[b >> 4]
			exact << hex[b & 15]
		}
	}
	return value + "; filename*=UTF-8''" + exact.bytestr()
}

// store writes the upload to a disk under directory, named 40 random
// characters and its extension, and returns its path on the disk:
//
//	path := form.avatar.store(r, storage.from(r).disk('public'), 'avatars')!
//
// An empty directory is the disk's root.
pub fn (u &Upload) store(ctx context.Context, disk storage.Disk, directory string) !string {
	mut name := str.random(40)
	extension := u.extension()
	if extension != '' {
		name += '.' + extension
	}
	return u.store_as(ctx, disk, directory, name)
}

// store_as writes the upload to a disk at directory/name, replacing what's
// there, and returns its path on the disk. Don't use the name the client
// sent.
pub fn (u &Upload) store_as(ctx context.Context, disk storage.Disk, directory string, name string) !string {
	dir := directory.trim_right('/')
	path := if dir != '' { dir + '/' + name } else { name }
	mut file := os.open(u.path)!
	defer {
		file.close()
	}
	mut reader := &UploadReader{
		file: file
	}
	disk.write_stream(ctx, path, mut reader)!
	return path
}

// UploadReader reads an upload's file.
@[heap]
struct UploadReader {
mut:
	file os.File
}

fn (mut u UploadReader) read(mut buf []u8) !int {
	return u.file.read(mut buf) or {
		if err is os.Eof {
			return io.Eof{}
		}
		return err
	}
}
