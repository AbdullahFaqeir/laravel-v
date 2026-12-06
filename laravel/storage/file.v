module storage

import io
import os

// Content is an open file's contents, which read and seek move through.
pub interface Content {
mut:
	read(mut buf []u8) !int
	// seek moves to offset from the start (whence 0), the current place
	// (1) or the end (2), and returns the new place.
	seek(offset i64, whence int) !i64
	close()
}

// File is an open stored file, read as it's needed. seek moves without
// reading what it skips, so a range of a large file reads only that range.
@[heap]
pub struct File {
	Metadata
pub:
	path string
mut:
	content Content
}

// read reads up to buf.len bytes, and fails with io.Eof at the end.
pub fn (mut f File) read(mut buf []u8) !int {
	return f.content.read(mut buf)
}

// seek sets where the next read starts: offset from the start (0), the
// current place (1) or the end (2).
pub fn (mut f File) seek(offset i64, whence int) !i64 {
	return f.content.seek(offset, whence)
}

// close closes the file, or its connection.
pub fn (mut f File) close() {
	f.content.close()
}

// name returns the file's name, its path's last element.
pub fn (f &File) name() string {
	return f.path.all_after_last('/')
}

// read_all reads the rest of a file.
pub fn (mut f File) read_all() ![]u8 {
	return read_all_limited(mut f, -1)
}

// read_all_limited reads to the end, or to limit bytes when limit isn't
// negative.
fn read_all_limited(mut r io.Reader, limit i64) ![]u8 {
	mut out := []u8{}
	mut buf := []u8{len: 64 * 1024}
	for {
		if limit >= 0 && i64(out.len) >= limit {
			break
		}
		n := read_some(mut r, mut buf)!
		if n < 0 {
			break
		}
		if limit >= 0 && i64(out.len + n) > limit {
			out << buf[..int(limit) - out.len]
			break
		}
		out << buf[..n]
	}
	return out
}

// read_some reads into buf, and returns -1 at the end.
fn read_some(mut r io.Reader, mut buf []u8) !int {
	n := r.read(mut buf) or {
		if err is io.Eof || err is os.Eof {
			return -1
		}
		return err
	}
	if n == 0 {
		return -1
	}
	return n
}

// BytesReader reads a byte list.
@[heap]
pub struct BytesReader {
mut:
	data []u8
	pos  int
}

// bytes_reader returns a reader of data, such as for write_stream.
pub fn bytes_reader(data []u8) &BytesReader {
	return &BytesReader{
		data: data
	}
}

pub fn (mut b BytesReader) read(mut buf []u8) !int {
	if b.pos >= b.data.len {
		return io.Eof{}
	}
	n := if b.data.len - b.pos < buf.len { b.data.len - b.pos } else { buf.len }
	for i in 0 .. n {
		buf[i] = b.data[b.pos + i]
	}
	b.pos += n
	return n
}

// FileContent is a local file's contents.
@[heap]
struct FileContent {
mut:
	file os.File
	// remove is removed when the content closes, for a spooled copy.
	remove string
}

fn (mut c FileContent) read(mut buf []u8) !int {
	n := c.file.read(mut buf) or {
		if err is os.Eof {
			return io.Eof{}
		}
		return err
	}
	if n == 0 {
		return io.Eof{}
	}
	return n
}

fn (mut c FileContent) seek(offset i64, whence int) !i64 {
	mode := match whence {
		1 { os.SeekMode.current }
		2 { os.SeekMode.end }
		else { os.SeekMode.start }
	}
	c.file.seek(offset, mode)!
	return c.file.tell()
}

fn (mut c FileContent) close() {
	c.file.close()
	if c.remove != '' {
		os.rm(c.remove) or {}
	}
}
