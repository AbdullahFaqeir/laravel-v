module mimetype

import encoding.binary

// database.go

fn sqlite(raw []u8, _ u32) bool {
	return has_prefix(raw, [u8(0x53), 0x51, 0x4c, 0x69, 0x74, 0x65, 0x20, 0x66, 0x6f, 0x72,
		0x6d, 0x61, 0x74, 0x20, 0x33, 0x00])
}

fn ms_access_ace(raw []u8, _ u32) bool {
	return sig_offset(raw, 'Standard ACE DB'.bytes(), 4)
}

fn ms_access_mdb(raw []u8, _ u32) bool {
	return sig_offset(raw, 'Standard Jet DB'.bytes(), 4)
}

// document.go

fn fdf(raw []u8, _ u32) bool {
	return has_prefix(raw, '%FDF'.bytes())
}

fn mobi(raw []u8, _ u32) bool {
	return sig_offset(raw, 'BOOKMOBI'.bytes(), 60)
}

fn lit(raw []u8, _ u32) bool {
	return has_prefix(raw, 'ITOLITLS'.bytes())
}

// pdf finds %PDF- in the first 1024 bytes.
fn pdf(raw []u8, _ u32) bool {
	return contains(raw[..if raw.len < 1024 { raw.len } else { 1024 }], '%PDF-'.bytes())
}

fn djvu(raw []u8, _ u32) bool {
	if raw.len < 12 {
		return false
	}
	if !has_prefix(raw, [u8(0x41), 0x54, 0x26, 0x54, 0x46, 0x4f, 0x52, 0x4d]) {
		return false
	}
	rest := raw[12..]
	return has_prefix(rest, 'DJVM'.bytes()) || has_prefix(rest, 'DJVU'.bytes())
		|| has_prefix(rest, 'DJVI'.bytes()) || has_prefix(rest, 'THUM'.bytes())
}

fn p7s(raw []u8, _ u32) bool {
	if has_prefix(raw, '-----BEGIN PKCS7'.bytes()) {
		return true
	}
	if raw.len < 20 {
		return false
	}
	start_header := [[u8(0x30), 0x80], [u8(0x30), 0x81], [u8(0x30), 0x82], [u8(0x30), 0x83],
		[u8(0x30), 0x84]]
	signed_data_match := [u8(0x06), 0x09, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x07]
	for i, m in start_header {
		if has_prefix(raw, m) {
			if has_prefix(raw[i + 2..], signed_data_match) {
				return true
			}
		}
	}
	return false
}

fn lotus123(raw []u8, _ u32) bool {
	if raw.len <= 20 {
		return false
	}
	version := binary.big_endian_u32(raw)
	if version == 0x00000200 {
		return raw[6] != 0 && raw[7] == 0
	}
	return version == 0x00001a00 && raw[20] > 0 && raw[20] < 32
}

fn chm(raw []u8, _ u32) bool {
	return has_prefix(raw, [u8(`I`), `T`, `S`, `F`, 3, 0, 0, 0, 0x60, 0, 0, 0])
}

fn inf(raw []u8, _ u32) bool {
	return has_prefix(raw, [u8(`H`), `S`, `P`, 0x01, 0x9b, 0x00])
}

fn hlp(raw []u8, _ u32) bool {
	return has_prefix(raw, [u8(`H`), `S`, `P`, 0x10, 0x9b, 0x00])
}

fn frame_maker(raw []u8, _ u32) bool {
	if !has_prefix(raw, '<MakerFile'.bytes()) && !has_prefix(raw, '<MakerDictionary'.bytes())
		&& match_bytes(raw, '<BOOKFILE'.bytes(), ignore_case) == -1 {
		return false
	}
	return index_byte(raw[..if raw.len < 512 { raw.len } else { 512 }], 0x00) != -1
}

// font.go

fn woff(raw []u8, _ u32) bool {
	return has_prefix(raw, 'wOFF'.bytes())
}

fn woff2(raw []u8, _ u32) bool {
	return has_prefix(raw, 'wOF2'.bytes())
}

fn otf(raw []u8, _ u32) bool {
	return raw.len > 48 && has_prefix(raw, [u8(`O`), `T`, `T`, `O`, 0])
		&& contains(raw[12..48], 'CFF '.bytes())
}

fn ttf(raw []u8, _ u32) bool {
	if !has_prefix(raw, [u8(0x00), 0x01, 0x00, 0x00]) {
		return false
	}
	return has_sfnt_table(raw)
}

const sfnt_tables = ['acnt', 'ankr', 'avar', 'bdat', 'bhed', 'bloc', 'bsln', 'cmap', 'cvar',
	'cvt ', 'EBSC', 'fdsc', 'feat', 'fmtx', 'fond', 'fpgm', 'fvar', 'gasp', 'gcid', 'glyf',
	'gvar', 'hdmx', 'head', 'hhea', 'hmtx', 'hvgl', 'hvpm', 'just', 'kern', 'kerx', 'lcar',
	'loca', 'ltag', 'maxp', 'meta', 'mort', 'morx', 'name', 'opbd', 'OS/2', 'GSUB', 'GPOS',
	'BASE', 'JSTF', 'GDEF', 'MATH', 'CBDT', 'CBLC', 'CFF ', 'CFF2', 'COLR', 'CPAL', 'DSIG',
	'EBDT', 'EBLC', 'HVAR', 'LTSH', 'MERG', 'MVAR', 'PCLT', 'post', 'prep', 'sbix', 'STAT',
	'SVG ', 'VDMX', 'vhea', 'vmtx', 'VORG', 'VVAR']

fn has_sfnt_table(raw []u8) bool {
	if raw.len < 16 {
		return false
	}
	return raw[12..16].bytestr() in sfnt_tables
}

fn eot(raw []u8, _ u32) bool {
	return raw.len > 35 && eq_bytes(raw[34..36], [u8(0x4c), 0x50])
		&& (eq_bytes(raw[8..11], [u8(0x02), 0x00, 0x01])
		|| eq_bytes(raw[8..11], [u8(0x01), 0x00, 0x00])
		|| eq_bytes(raw[8..11], [u8(0x02), 0x00, 0x02]))
}

fn ttc(raw []u8, _ u32) bool {
	return raw.len > 7 && has_prefix(raw, 'ttcf'.bytes())
		&& (eq_bytes(raw[4..8], [u8(0x00), 0x01, 0x00, 0x00])
		|| eq_bytes(raw[4..8], [u8(0x00), 0x02, 0x00, 0x00]))
}

// ftyp.go

fn avif(raw []u8, _ u32) bool {
	return ftyp(raw, ['avif', 'avis'])
}

fn three_gp(raw []u8, _ u32) bool {
	return ftyp(raw, ['3gp1', '3gp2', '3gp3', '3gp4', '3gp5', '3gp6', '3gp7', '3gs7', '3ge6',
		'3ge7', '3gg6'])
}

fn three_g2(raw []u8, _ u32) bool {
	return ftyp(raw, ['3g24', '3g25', '3g26', '3g2a', '3g2b', '3g2c', 'KDDI'])
}

fn a_mp4(raw []u8, _ u32) bool {
	return ftyp(raw, ['F4A ', 'F4B ', 'M4B ', 'M4P ', 'MSNV', 'NDAS'])
}

fn mqv(raw []u8, _ u32) bool {
	return ftyp(raw, ['mqt '])
}

fn m4a(raw []u8, _ u32) bool {
	return ftyp(raw, ['M4A '])
}

fn m4v(raw []u8, _ u32) bool {
	return ftyp(raw, ['M4V ', 'M4VH', 'M4VP'])
}

fn heic(raw []u8, _ u32) bool {
	return ftyp(raw, ['heic', 'heix'])
}

fn heic_sequence(raw []u8, _ u32) bool {
	return ftyp(raw, ['hevc', 'hevx'])
}

fn heif(raw []u8, _ u32) bool {
	return ftyp(raw, ['mif1', 'heim', 'heis', 'avic'])
}

fn heif_sequence(raw []u8, _ u32) bool {
	return ftyp(raw, ['msf1', 'hevm', 'hevs', 'avcs'])
}

fn mj2(raw []u8, _ u32) bool {
	return ftyp(raw, ['mj2s', 'mjp2', 'MFSM', 'MGSV'])
}

fn dvb(raw []u8, _ u32) bool {
	return ftyp(raw, ['dby1', 'dsms', 'dts1', 'dts2', 'dts3', 'dxo ', 'dmb1', 'dmpf', 'drc1',
		'dv1a', 'dv1b', 'dv2a', 'dv2b', 'dv3a', 'dv3b', 'dvr1', 'dvt1', 'emsg'])
}

fn quick_time(raw []u8, _ u32) bool {
	if raw.len < 12 {
		return false
	}
	if eq_bytes(raw[4..12], 'ftypqt  '.bytes()) || eq_bytes(raw[4..12], 'ftypmoov'.bytes()) {
		return raw[0] == 0x00
	}
	for atom in ['moov', 'mdat', 'free', 'skip', 'pnot'] {
		mut a := atom.bytes()
		a << 0
		if eq_bytes(raw[4..9], a) {
			return true
		}
	}
	return eq_bytes(raw[..8], [u8(0), 0, 0, 8, `w`, `i`, `d`, `e`])
}

fn mp4(raw []u8, _ u32) bool {
	if raw.len < 12 {
		return false
	}
	if raw[0] != 0 {
		return false
	}
	return eq_bytes(raw[4..8], 'ftyp'.bytes())
}

// geo.go

const shape_types = [0, 1, 3, 5, 8, 11, 13, 15, 18, 21, 23, 25, 28, 31]

fn shp(raw []u8, _ u32) bool {
	if raw.len < 112 {
		return false
	}
	if binary.big_endian_u32(raw[0..4]) != 9994 || binary.big_endian_u32(raw[4..8]) != 0
		|| binary.big_endian_u32(raw[8..12]) != 0 || binary.big_endian_u32(raw[12..16]) != 0
		|| binary.big_endian_u32(raw[16..20]) != 0 || binary.big_endian_u32(raw[20..24]) != 0
		|| binary.little_endian_u32(raw[28..32]) != 1000 {
		return false
	}
	return int(binary.little_endian_u32(raw[108..112])) in shape_types
}

fn shx(raw []u8, _ u32) bool {
	return has_prefix(raw, [u8(0x00), 0x00, 0x27, 0x0a])
}

// image.go

fn png(raw []u8, _ u32) bool {
	return has_prefix(raw, [u8(0x89), 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])
}

fn apng(raw []u8, _ u32) bool {
	mut b := unsafe { raw }
	advance(mut b, 8)
	mut i := 0
	for i < 32 && b.len > 0 {
		sz := read_u32be(mut b) or { u32(0) }
		if has_prefix(b, 'acTL'.bytes()) {
			return true
		}
		if has_prefix(b, 'IDAT'.bytes()) {
			return false
		}
		if !advance(mut b, int(sz + 8)) {
			return false
		}
		i++
	}
	return false
}

fn jpg(raw []u8, _ u32) bool {
	return has_prefix(raw, [u8(0xff), 0xd8, 0xff])
}

fn jp2(raw []u8, _ u32) bool {
	return jpeg2k(raw, [u8(0x6a), 0x70, 0x32, 0x20])
}

fn jpx(raw []u8, _ u32) bool {
	return jpeg2k(raw, [u8(0x6a), 0x70, 0x78, 0x20])
}

fn jpm(raw []u8, _ u32) bool {
	return jpeg2k(raw, [u8(0x6a), 0x70, 0x6d, 0x20])
}

fn gif(raw []u8, _ u32) bool {
	return has_prefix(raw, 'GIF87a'.bytes()) || has_prefix(raw, 'GIF89a'.bytes())
}

const bmp_formats = [u32(48), 24, 16, 64, 52, 56, 40, 124, 108]

fn bmp(raw []u8, _ u32) bool {
	if raw.len < 18 {
		return false
	}
	if raw[0] != `B` || raw[1] != `M` {
		return false
	}
	return binary.little_endian_u32(raw[14..]) in bmp_formats
}

fn ps(raw []u8, _ u32) bool {
	return has_prefix(raw, '%!PS-Adobe-'.bytes())
}

fn psd(raw []u8, _ u32) bool {
	return has_prefix(raw, '8BPS'.bytes())
}

fn ico(raw []u8, _ u32) bool {
	return has_prefix(raw, [u8(0x00), 0x00, 0x01, 0x00]) || has_prefix(raw, [u8(0x00), 0x00, 0x02, 0x00])
}

fn icns(raw []u8, _ u32) bool {
	return has_prefix(raw, 'icns'.bytes())
}

fn tiff(raw []u8, _ u32) bool {
	return has_prefix(raw, [u8(0x49), 0x49, 0x2a, 0x00]) || has_prefix(raw, [u8(0x4d), 0x4d, 0x00, 0x2a])
}

fn bpg(raw []u8, _ u32) bool {
	return has_prefix(raw, [u8(0x42), 0x50, 0x47, 0xfb])
}

fn xcf(raw []u8, _ u32) bool {
	return has_prefix(raw, 'gimp xcf'.bytes())
}

fn pat(raw []u8, _ u32) bool {
	return sig_offset(raw, 'GPAT'.bytes(), 20)
}

fn gbr(raw []u8, _ u32) bool {
	return sig_offset(raw, 'GIMP'.bytes(), 20)
}

fn hdr(raw []u8, _ u32) bool {
	return has_prefix(raw, '#?RADIANCE\n'.bytes())
}

fn xpm(raw []u8, _ u32) bool {
	return has_prefix(raw, '/* XPM */'.bytes())
}

fn jxs(raw []u8, _ u32) bool {
	return has_prefix(raw, [u8(0x00), 0x00, 0x00, 0x0c, 0x4a, 0x58, 0x53, 0x20, 0x0d, 0x0a,
		0x87, 0x0a])
}

fn jxr(raw []u8, _ u32) bool {
	return has_prefix(raw, [u8(0x49), 0x49, 0xbc, 0x01])
}

fn jpeg2k(raw []u8, sig []u8) bool {
	if raw.len < 24 {
		return false
	}
	if !eq_bytes(raw[4..8], [u8(0x6a), 0x50, 0x20, 0x20])
		&& !eq_bytes(raw[4..8], [u8(0x6a), 0x50, 0x32, 0x20]) {
		return false
	}
	return eq_bytes(raw[20..24], sig)
}

fn webp(raw []u8, _ u32) bool {
	return iff(raw, 'RIFF', 'WEBP')
}

const dwg_versions = ['1.40', '1.50', '2.10', '1002', '1003', '1004', '1006', '1009', '1012',
	'1014', '1015', '1018', '1021', '1024', '1032']

fn dwg(raw []u8, _ u32) bool {
	if raw.len < 6 || raw[0] != 0x41 || raw[1] != 0x43 {
		return false
	}
	return raw[2..6].bytestr() in dwg_versions
}

fn jxl(raw []u8, _ u32) bool {
	return has_prefix(raw, [u8(0xff), 0x0a])
		|| has_prefix(raw, [u8(0), 0, 0, 0x0c, `J`, `X`, `L`, 0x20, 0x0d, 0x0a, 0x87, 0x0a])
}

fn dxf(raw []u8, _ u32) bool {
	return has_prefix(raw, '  0\nSECTION\n'.bytes()) || has_prefix(raw, '  0\r\nSECTION\r\n'.bytes())
		|| has_prefix(raw, '0\nSECTION\n'.bytes()) || has_prefix(raw, '0\r\nSECTION\r\n'.bytes())
}
