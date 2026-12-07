module flate

import hash.crc32
import io

const ieee_table = crc32.new(crc32.ieee)

const gzip_id1 = u8(0x1f)

const gzip_id2 = u8(0x8b)

const gzip_deflate = u8(8)

const flag_hdr_crc = u8(1 << 1)

const flag_extra = u8(1 << 2)

const flag_name = u8(1 << 3)

const flag_comment = u8(1 << 4)

// GzipHeaderError is gzip data whose header isn't valid, Go's
// gzip.ErrHeader.
pub struct GzipHeaderError {
	Error
}

pub fn (e GzipHeaderError) msg() string {
	return 'gzip: invalid header'
}

// GzipChecksumError is gzip data whose checksum or size doesn't match
// what it decompressed to, Go's gzip.ErrChecksum.
pub struct GzipChecksumError {
	Error
}

pub fn (e GzipChecksumError) msg() string {
	return 'gzip: invalid checksum'
}

// GzipReader decompresses gzip data as it is read, a port of Go's
// gzip.Reader: one member after another (multistream), each checked
// against its CRC-32 and size.
@[heap]
pub struct GzipReader {
mut:
	r            &BufReader
	decompressor &Decompressor = unsafe { nil }
	digest       u32
	size         u32
	err          ?IError
pub:
	// name, comment and mod_time are the first member's header's.
	name     string
	comment  string
	mod_time i64
	os       u8
}

// new_gzip_reader reads src's gzip header and returns its reader. It fails
// as Go's gzip.NewReader does: io.Eof for no data, GzipHeaderError for
// data that isn't gzip.
pub fn new_gzip_reader(src io.Reader) !&GzipReader {
	mut z := &GzipReader{
		r: new_buf_reader(src)
	}
	header := z.read_header()!
	return &GzipReader{
		...*z
		name:     header.name
		comment:  header.comment
		mod_time: header.mod_time
		os:       header.os
	}
}

struct GzipHeader {
	name     string
	comment  string
	mod_time i64
	os       u8
}

fn (mut z GzipReader) read_string() !string {
	mut bytes := []u8{}
	mut need_conv := false
	for i := 0; true; i++ {
		if i >= 512 {
			return GzipHeaderError{}
		}
		c := z.r.read_byte()!
		bytes << c
		if c > 0x7f {
			need_conv = true
		}
		if c == 0 {
			z.digest = ieee_table.update(z.digest, bytes)
			text := bytes[..bytes.len - 1]
			if need_conv {
				// Latin-1, one rune per byte.
				mut runes := []rune{cap: text.len}
				for v in text {
					runes << rune(v)
				}
				return runes.string()
			}
			return text.bytestr()
		}
	}
	return GzipHeaderError{}
}

fn (mut z GzipReader) read_header() !GzipHeader {
	mut buf := []u8{len: 10}
	z.r.read_full(mut buf)!
	if buf[0] != gzip_id1 || buf[1] != gzip_id2 || buf[2] != gzip_deflate {
		return GzipHeaderError{}
	}
	flg := buf[3]
	t := i64(u32(buf[4]) | u32(buf[5]) << 8 | u32(buf[6]) << 16 | u32(buf[7]) << 24)
	os := buf[9]
	z.digest = ieee_table.update(0, buf)
	if flg & flag_extra != 0 {
		mut l := []u8{len: 2}
		z.r.read_full(mut l) or { return no_eof(err) }
		z.digest = ieee_table.update(z.digest, l)
		mut data := []u8{len: int(u16(l[0]) | u16(l[1]) << 8)}
		z.r.read_full(mut data) or { return no_eof(err) }
		z.digest = ieee_table.update(z.digest, data)
	}
	mut name := ''
	if flg & flag_name != 0 {
		name = z.read_string() or { return no_eof(err) }
	}
	mut comment := ''
	if flg & flag_comment != 0 {
		comment = z.read_string() or { return no_eof(err) }
	}
	if flg & flag_hdr_crc != 0 {
		mut c := []u8{len: 2}
		z.r.read_full(mut c) or { return no_eof(err) }
		if u16(c[0]) | u16(c[1]) << 8 != u16(z.digest) {
			return GzipHeaderError{}
		}
	}
	z.digest = 0
	z.decompressor = new_reader_buffered(z.r)
	return GzipHeader{
		name:     name
		comment:  comment
		mod_time: if t > 0 { t } else { 0 }
		os:       os
	}
}

// read decompresses into buf; io.Eof once the last member ends.
pub fn (mut z GzipReader) read(mut buf []u8) !int {
	if failed := z.err {
		return failed
	}
	for {
		n := z.decompressor.read(mut buf) or {
			if !is_eof(err) {
				z.err = err
				return err
			}
			// The member ended: its trailer checks it.
			mut trailer := []u8{len: 8}
			z.r.read_full(mut trailer) or {
				z.err = no_eof(err)
				return z.err or { err }
			}
			digest := u32(trailer[0]) | u32(trailer[1]) << 8 | u32(trailer[2]) << 16 | u32(trailer[3]) << 24
			size := u32(trailer[4]) | u32(trailer[5]) << 8 | u32(trailer[6]) << 16 | u32(trailer[7]) << 24
			if digest != z.digest || size != z.size {
				z.err = GzipChecksumError{}
				return GzipChecksumError{}
			}
			z.digest = 0
			z.size = 0
			// Another member, or the end.
			z.read_header() or {
				z.err = err
				return err
			}
			continue
		}
		z.digest = ieee_table.update(z.digest, buf[..n])
		z.size += u32(n)
		if n > 0 {
			return n
		}
	}
	return 0
}
