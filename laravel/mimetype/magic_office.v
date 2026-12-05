module mimetype

import encoding.binary

// ms_office.go

fn xlsx(raw []u8, _ u32) bool {
	return msoxml(raw, [ZipEntry{'xl/'.bytes(), true}], 100)
}

fn docx(raw []u8, _ u32) bool {
	return msoxml(raw, [ZipEntry{'word/'.bytes(), true}], 100)
}

fn pptx(raw []u8, _ u32) bool {
	return msoxml(raw, [ZipEntry{'ppt/'.bytes(), true}], 100)
}

fn visio(raw []u8, _ u32) bool {
	return msoxml(raw, [ZipEntry{'visio/'.bytes(), true}], 100)
}

fn ole(raw []u8, _ u32) bool {
	return has_prefix(raw, [u8(0xd0), 0xcf, 0x11, 0xe0, 0xa1, 0xb1, 0x1a, 0xe1])
}

fn cdf_or_clsid(raw []u8, want CdfType, clsids [][]u8) bool {
	from_parsing := cdf_detect(raw)
	if from_parsing == want {
		return true
	}
	if from_parsing != .generic {
		return false
	}
	for clsid in clsids {
		if match_ole_clsid(raw, clsid) {
			return true
		}
	}
	return false
}

fn doc(raw []u8, _ u32) bool {
	return cdf_or_clsid(raw, .doc, [
		[u8(0x06), 0x09, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0xc0, 0x00, 0x00, 0x00, 0x00,
			0x00, 0x00, 0x46],
		[u8(0x00), 0x09, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0xc0, 0x00, 0x00, 0x00, 0x00,
			0x00, 0x00, 0x46],
		[u8(0x07), 0x09, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0xc0, 0x00, 0x00, 0x00, 0x00,
			0x00, 0x00, 0x46],
	])
}

fn ppt(raw []u8, _ u32) bool {
	if cdf_or_clsid(raw, .ppt, [
		[u8(0x10), 0x8d, 0x81, 0x64, 0x9b, 0x4f, 0xcf, 0x11, 0x86, 0xea, 0x00, 0xaa, 0x00,
			0xb9, 0x29, 0xe8],
		[u8(0x70), 0xae, 0x7b, 0xea, 0x3b, 0xfb, 0xcd, 0x11, 0xa9, 0x03, 0x00, 0xaa, 0x00,
			0x51, 0x0e, 0xa3],
	]) {
		return true
	}
	lin := raw.len
	if lin < 520 {
		return false
	}
	for h in [[u8(0xa0), 0x46, 0x1d, 0xf0], [u8(0x00), 0x6e, 0x1e, 0xf0],
		[u8(0x0f), 0x00, 0xe8, 0x03]] {
		if has_prefix(raw[512..], h) {
			return true
		}
	}
	return lin > 1152 && contains(raw[1152..if lin < 4096 { lin } else { 4096 }], ppt_document)
}

// ppt_document is "PowerPoint Document" in UTF-16LE as the Go port
// writes it: with no zero after the space.
const ppt_document = [u8(0x50), 0x00, 0x6f, 0x00, 0x77, 0x00, 0x65, 0x00, 0x72, 0x00, 0x50, 0x00, 0x6f, 0x00, 0x69, 0x00, 0x6e, 0x00, 0x74, 0x00, 0x20, 0x44, 0x00, 0x6f, 0x00, 0x63, 0x00, 0x75, 0x00, 0x6d, 0x00, 0x65, 0x00, 0x6e, 0x00, 0x74]

// utf16_le writes ASCII text as UTF-16LE, without the last byte, as the
// Go port's signatures are.
fn utf16_le(s string) []u8 {
	mut out := []u8{cap: 2 * s.len}
	for c in s {
		out << c
		out << 0
	}
	return out[..out.len - 1]
}

fn xls(raw []u8, _ u32) bool {
	if cdf_or_clsid(raw, .xls, [[u8(0x10), 0x08, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00],
		[u8(0x20), 0x08, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00]]) {
		return true
	}
	lin := raw.len
	if lin < 520 {
		return false
	}
	for h in [[u8(0x09), 0x08, 0x10, 0x00, 0x00, 0x06, 0x05, 0x00],
		[u8(0xfd), 0xff, 0xff, 0xff, 0x10], [u8(0xfd), 0xff, 0xff, 0xff, 0x1f],
		[u8(0xfd), 0xff, 0xff, 0xff, 0x22], [u8(0xfd), 0xff, 0xff, 0xff, 0x23],
		[u8(0xfd), 0xff, 0xff, 0xff, 0x28], [u8(0xfd), 0xff, 0xff, 0xff, 0x29]] {
		if has_prefix(raw[512..], h) {
			return true
		}
	}
	return lin > 1152 && contains(raw[1152..if lin < 4096 { lin } else { 4096 }], utf16_le('WksSSWorkBook'))
}

fn publisher(raw []u8, _ u32) bool {
	return match_ole_clsid(raw, [u8(0x01), 0x12, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xc0,
		0x00, 0x00, 0x00, 0x00, 0x00, 0x46])
}

fn outlook_msg(raw []u8, _ u32) bool {
	return cdf_or_clsid(raw, .msg, [
		[u8(0x0b), 0x0d, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0xc0, 0x00, 0x00, 0x00, 0x00,
			0x00, 0x00, 0x46],
	])
}

fn msi(raw []u8, _ u32) bool {
	return cdf_detect(raw) == .installer
}

fn one_note(raw []u8, _ u32) bool {
	return has_prefix(raw, [u8(0xe4), 0x52, 0x5c, 0x7b, 0x8c, 0xd8, 0xa7, 0x4d, 0xae, 0xb1,
		0x53, 0x78, 0xd0, 0x29, 0x96, 0xd3])
}

fn match_ole_clsid(raw []u8, clsid []u8) bool {
	mut sector_length := i64(512)
	if raw.len < 512 {
		return false
	}
	if raw[26] == 0x04 && raw[27] == 0x00 {
		sector_length = 4096
	}
	first_sec_id := i64(binary.little_endian_u32(raw[48..52]))
	clsid_offset := sector_length * (1 + first_sec_id) + 80
	if i64(raw.len) <= clsid_offset + 16 || clsid_offset < 0 {
		return false
	}
	return has_prefix(raw[clsid_offset..], clsid)
}

fn wpd(raw []u8, _ u32) bool {
	if raw.len < 10 {
		return false
	}
	if !has_prefix(raw, [u8(0xff), `W`, `P`, `C`]) {
		return false
	}
	return raw[8] == 1 && raw[9] == 10
}

// netpbm.go

fn net_pbm(raw []u8, _ u32) bool {
	return netp(raw, ['P1\n', 'P4\n'])
}

fn net_pgm(raw []u8, _ u32) bool {
	return netp(raw, ['P2\n', 'P5\n'])
}

fn net_ppm(raw []u8, _ u32) bool {
	return netp(raw, ['P3\n', 'P6\n'])
}

fn net_pam(raw []u8, _ u32) bool {
	if !has_prefix(raw, 'P7\n'.bytes()) {
		return false
	}
	mut w, mut h, mut d, mut m, mut e := false, false, false, false, false
	mut s := unsafe { raw }
	for _ in 0 .. 128 {
		l := line(mut s)
		if l.len == 0 || peek(l) == `#` {
			if s.len == 0 {
				return false
			}
			continue
		} else if has_prefix(l, 'TUPLTYPE'.bytes()) {
			continue
		} else if has_prefix(l, 'WIDTH '.bytes()) {
			w = true
		} else if has_prefix(l, 'HEIGHT '.bytes()) {
			h = true
		} else if has_prefix(l, 'DEPTH '.bytes()) {
			d = true
		} else if has_prefix(l, 'MAXVAL '.bytes()) {
			m = true
		} else if has_prefix(l, 'ENDHDR'.bytes()) {
			e = true
		}
		if e {
			return w && h && d && m
		}
	}
	return false
}

fn netp(given []u8, prefixes []string) bool {
	mut s := unsafe { given }
	mut found_prefix := ''
	for p in prefixes {
		if has_prefix(s, p.bytes()) {
			found_prefix = p
		}
	}
	if found_prefix == '' {
		return false
	}
	advance(mut s, found_prefix.len)
	mut l := []u8{}
	for _ in 0 .. 128 {
		l = line(mut s)
		if peek(l) == `#` {
			continue
		}
		for byte_is_ws(peek(l)) {
			advance(mut l, 1)
		}
		if s.len == 0 || l.len > 0 {
			break
		}
	}
	width := pop_until(mut l, ascii_spaces)
	for byte_is_ws(peek(l)) {
		advance(mut l, 1)
	}
	height := pop_until(mut l, ascii_spaces)
	w := parse_int10(width) or { return false }
	h := parse_int10(height) or { return false }
	return w > 0 && h > 0
}

// parse_int10 is Go's strconv.ParseInt(s, 10, 64): an optional sign, then
// decimal digits, in range.
fn parse_int10(b []u8) ?i64 {
	if b.len == 0 {
		return none
	}
	mut s := unsafe { b }
	mut neg := false
	if s[0] == `+` || s[0] == `-` {
		neg = s[0] == `-`
		s = s[1..]
		if s.len == 0 {
			return none
		}
	}
	mut n := u64(0)
	for c in s {
		if c < `0` || c > `9` {
			return none
		}
		if n > (max_u64 - 9) / 10 {
			return none
		}
		n = n * 10 + u64(c - `0`)
	}
	if !neg && n > u64(max_i64) {
		return none
	}
	if neg && n > u64(max_i64) + 1 {
		return none
	}
	return if neg { -i64(n) } else { i64(n) }
}

// ogg.go

fn ogg(raw []u8, _ u32) bool {
	return has_prefix(raw, [u8(0x4f), 0x67, 0x67, 0x53, 0x00])
}

fn ogg_audio(raw []u8, _ u32) bool {
	if raw.len < 37 {
		return false
	}
	r := raw[28..]
	return has_prefix(r, [u8(0x7f), `F`, `L`, `A`, `C`]) || has_prefix(r, [u8(0x01), `v`, `o`, `r`, `b`, `i`, `s`])
		|| has_prefix(r, 'OpusHead'.bytes()) || has_prefix(r, 'Speex   '.bytes())
}

fn ogg_video(raw []u8, _ u32) bool {
	if raw.len < 37 {
		return false
	}
	r := raw[28..]
	return has_prefix(r, [u8(0x80), `t`, `h`, `e`, `o`, `r`, `a`])
		|| has_prefix(r, [u8(`f`), `i`, `s`, `h`, `e`, `a`, `d`, 0])
		|| has_prefix(r, [u8(0x01), `v`, `i`, `d`, `e`, `o`, 0, 0, 0])
}

// meteo.go

fn grib(raw []u8, _ u32) bool {
	return raw.len > 7 && has_prefix(raw, 'GRIB'.bytes()) && (raw[7] == 1 || raw[7] == 2)
}

fn bufr(raw []u8, _ u32) bool {
	return raw.len > 7 && has_prefix(raw, 'BUFR'.bytes()) && (raw[7] == 0x03 || raw[7] == 0x04)
}

// video.go

fn flv(raw []u8, _ u32) bool {
	return has_prefix(raw, [u8(0x46), 0x4c, 0x56, 0x01])
}

fn asf(raw []u8, _ u32) bool {
	return has_prefix(raw, [u8(0x30), 0x26, 0xb2, 0x75, 0x8e, 0x66, 0xcf, 0x11, 0xa6, 0xd9,
		0x00, 0xaa, 0x00, 0x62, 0xce, 0x6c])
}

fn rmvb(raw []u8, _ u32) bool {
	return has_prefix(raw, [u8(0x2e), 0x52, 0x4d, 0x46])
}

fn web_m(raw []u8, _ u32) bool {
	return is_matroska_file_type_matched(raw, 'webm')
}

fn mkv(raw []u8, _ u32) bool {
	return is_matroska_file_type_matched(raw, 'matroska')
}

fn is_matroska_file_type_matched(raw []u8, fl_type string) bool {
	if has_prefix(raw, [u8(0x1a), 0x45, 0xdf, 0xa3]) {
		return is_file_type_name_present(raw, fl_type)
	}
	return false
}

fn is_file_type_name_present(raw []u8, fl_type string) bool {
	len_in := raw.len
	max_ind := if len_in < 4096 { len_in } else { 4096 }
	mut ind := index(raw[..max_ind], [u8(0x42), 0x82])
	if ind > 0 && len_in > ind + 2 {
		ind += 2
		n := vint_width(int(raw[ind]))
		if len_in > ind + n {
			return has_prefix(raw[ind + n..], fl_type.bytes())
		}
	}
	return false
}

fn vint_width(v int) int {
	mut mask, n_times, mut num := 128, 8, 1
	for num < n_times && v & mask == 0 {
		mask >>= 1
		num++
	}
	return num
}

fn mpeg(raw []u8, _ u32) bool {
	return raw.len > 3 && has_prefix(raw, [u8(0x00), 0x00, 0x01]) && raw[3] >= 0xb0
		&& raw[3] <= 0xbf
}

fn avi(raw []u8, _ u32) bool {
	return raw.len > 16 && eq_bytes(raw[..4], 'RIFF'.bytes())
		&& eq_bytes(raw[8..16], 'AVI LIST'.bytes())
}
