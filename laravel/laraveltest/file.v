module laraveltest

import compress.zlib
import encoding.binary
import hash.crc32
import os

// fake_file is a file of kilobytes*1024 zero bytes to upload as field with
// client.upload, for size rules such as max:
//
//	client.upload('/documents', {}, laraveltest.fake_file('document', 'report.pdf', 6000)).assert_invalid('document')
//
// Its bytes are zeros, so sniffing finds no media type in it: upload a
// real file, or fake_image, to test media types or images.
pub fn fake_file(field string, name string, kilobytes int) UploadFile {
	return UploadFile{
		field:   field
		name:    name
		content: []u8{len: kilobytes * 1024}.bytestr()
	}
}

// fake_image is a valid PNG of width by height pixels to upload as field
// with client.upload, for image rules such as dimensions:
//
//	client.upload('/avatar', {}, laraveltest.fake_image('avatar', 'taylor.png', 640, 480)).assert_redirect('/profile')
//
// Its name ends in .png: upload a file of your own for other formats.
pub fn fake_image(field string, name string, width int, height int) UploadFile {
	if os.file_ext(name).to_lower() != '.png' {
		panic('laraveltest: a fake image is a PNG, so its name ends in .png, not "${name}": upload a file of your own for other formats')
	}
	return UploadFile{
		field:   field
		name:    name
		content: png_rgba(width, height).bytestr()
	}
}

// png_rgba encodes a transparent RGBA image, as Go's png.Encode writes an
// image.NewRGBA: 8-bit RGBA rows, each with filter byte 0.
fn png_rgba(width int, height int) []u8 {
	mut out := [u8(0x89), `P`, `N`, `G`, `\r`, `\n`, 0x1a, `\n`]
	mut header := []u8{len: 13}
	binary.big_endian_put_u32_at(mut header, u32(width), 0)
	binary.big_endian_put_u32_at(mut header, u32(height), 4)
	header[8] = 8 // bit depth
	header[9] = 6 // RGBA
	png_chunk(mut out, 'IHDR', header)
	raw := []u8{len: height * (1 + width * 4)}
	data := zlib.compress(raw) or { panic('laraveltest: compressing a fake image: ${err.msg()}') }
	png_chunk(mut out, 'IDAT', data)
	png_chunk(mut out, 'IEND', []u8{})
	return out
}

fn png_chunk(mut out []u8, kind string, data []u8) {
	mut length := []u8{len: 4}
	binary.big_endian_put_u32(mut length, u32(data.len))
	out << length
	mut body := kind.bytes()
	body << data
	out << body
	mut sum := []u8{len: 4}
	binary.big_endian_put_u32(mut sum, crc32.sum(body))
	out << sum
}
