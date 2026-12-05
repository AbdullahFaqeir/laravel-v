module mimetype

import encoding.binary

// The detectors of mimetype's internal/magic package: each reports
// whether raw, the start of a file, is of its format.

type Detector = fn (raw []u8, limit u32) bool

struct XmlSig {
	// local_name is the root element of the format, such as <svg.
	local_name []u8
	// xmlns is its namespace, such as http://www.w3.org/2000/svg.
	xmlns []u8
}

fn sig_offset(raw []u8, sig []u8, offset int) bool {
	return raw.len > offset && has_prefix(raw[offset..], sig)
}

fn ci_prefix(raw []u8, sigs [][]u8) bool {
	for s in sigs {
		if ci_check(s, raw) {
			return true
		}
	}
	return false
}

// ci_check compares raw with sig, where an upper case letter of sig
// matches either case. raw needs a byte more than sig.
fn ci_check(sig []u8, raw []u8) bool {
	if raw.len < sig.len + 1 {
		return false
	}
	for i, c in sig {
		mut db := raw[i]
		if c >= `A` && c <= `Z` {
			db &= 0xdf
		}
		if c != db {
			return false
		}
	}
	return true
}

fn xml_any(given []u8, sigs []XmlSig) bool {
	mut b := unsafe { given }
	trim_lws(mut b)
	if b.len == 0 {
		return false
	}
	for s in sigs {
		if xml_check(s, b) {
			return true
		}
	}
	return false
}

fn xml_check(sig XmlSig, given []u8) bool {
	raw := given[..if given.len < 512 { given.len } else { 512 }]
	if sig.local_name.len == 0 {
		return index(raw, sig.xmlns) > 0
	}
	if sig.xmlns.len == 0 {
		return index(raw, sig.local_name) > 0
	}
	local_name_index := index(raw, sig.local_name)
	return local_name_index != -1 && local_name_index < index(raw, sig.xmlns)
}

fn markup_any(given []u8, sigs [][]u8) bool {
	mut b := unsafe { given }
	if has_prefix(b, [u8(0xef), 0xbb, 0xbf]) {
		advance(mut b, 3)
	}
	trim_lws(mut b)
	if b.len == 0 {
		return false
	}
	for s in sigs {
		if markup_check(s, b) {
			return true
		}
	}
	return false
}

fn markup_check(sig []u8, raw []u8) bool {
	if !ci_check(sig, raw) {
		return false
	}
	db := raw[sig.len]
	if !byte_is_ws(db) && db != `>` {
		return false
	}
	return true
}

fn ftyp(raw []u8, sigs []string) bool {
	if raw.len < 12 {
		return false
	}
	for s in sigs {
		if eq_bytes(raw[8..12], s.bytes()) {
			return true
		}
	}
	return false
}

struct ShebangSig {
	sig  []u8
	flag int
}

fn shebang(given []u8, sigs []ShebangSig) bool {
	mut b := unsafe { given }
	mut l := line(mut b)
	if l.len < 2 || l[0] != `#` || l[1] != `!` {
		return false
	}
	l = l[2..]
	trim_lws(mut l)
	for s in sigs {
		if match_bytes(l, s.sig, s.flag) != -1 {
			return true
		}
	}
	return false
}

// archive.go

fn seven_z(raw []u8, _ u32) bool {
	return has_prefix(raw, [u8(0x37), 0x7a, 0xbc, 0xaf, 0x27, 0x1c])
}

fn gzip(raw []u8, _ u32) bool {
	return has_prefix(raw, [u8(0x1f), 0x8b])
}

fn fits(raw []u8, _ u32) bool {
	return has_prefix(raw, 'SIMPLE  =                    T'.bytes())
}

fn xar(raw []u8, _ u32) bool {
	return has_prefix(raw, [u8(0x78), 0x61, 0x72, 0x21])
}

fn bz2(raw []u8, _ u32) bool {
	return has_prefix(raw, [u8(0x42), 0x5a, 0x68])
}

fn ar(raw []u8, _ u32) bool {
	return has_prefix(raw, '!<arch>'.bytes())
}

fn deb(raw []u8, _ u32) bool {
	return sig_offset(raw, 'debian-binary'.bytes(), 8)
}

fn warc(raw []u8, _ u32) bool {
	return has_prefix(raw, 'WARC/1.0'.bytes()) || has_prefix(raw, 'WARC/1.1'.bytes())
}

fn cab(raw []u8, _ u32) bool {
	return has_prefix(raw, [u8(`M`), `S`, `C`, `F`, 0, 0, 0, 0])
}

fn xz(raw []u8, _ u32) bool {
	return has_prefix(raw, [u8(0xfd), 0x37, 0x7a, 0x58, 0x5a, 0x00])
}

fn lzip(raw []u8, _ u32) bool {
	return has_prefix(raw, [u8(0x4c), 0x5a, 0x49, 0x50])
}

fn rpm(raw []u8, _ u32) bool {
	return has_prefix(raw, [u8(0xed), 0xab, 0xee, 0xdb]) || has_prefix(raw, 'drpm'.bytes())
}

fn rar(raw []u8, _ u32) bool {
	return has_prefix(raw, [u8(`R`), `a`, `r`, `!`, 0x1a, 0x07, 0x00])
		|| has_prefix(raw, [u8(`R`), `a`, `r`, `!`, 0x1a, 0x07, 0x01, 0x00])
}

fn install_shield_cab(raw []u8, _ u32) bool {
	return raw.len > 7 && eq_bytes(raw[0..4], 'ISc('.bytes()) && raw[6] == 0
		&& (raw[7] == 1 || raw[7] == 2 || raw[7] == 4)
}

fn zstd(raw []u8, _ u32) bool {
	if raw.len < 4 {
		return false
	}
	sig := binary.little_endian_u32(raw)
	return (sig >= 0xfd2fb522 && sig <= 0xfd2fb528) || (sig >= 0x184d2a50 && sig <= 0x184d2a5f)
}

fn crx(raw []u8, limit u32) bool {
	min_header_len := 16
	if raw.len < min_header_len || !has_prefix(raw, 'Cr24'.bytes()) {
		return false
	}
	pubkey_len := i64(binary.little_endian_u32(raw[8..12]))
	sig_len := i64(binary.little_endian_u32(raw[12..16]))
	zip_offset := i64(min_header_len) + pubkey_len + sig_len
	if zip_offset < 0 || i64(raw.len) < zip_offset {
		return false
	}
	return zip(raw[zip_offset..], limit)
}

fn cpio(raw []u8, _ u32) bool {
	if raw.len < 6 {
		return false
	}
	return binary.little_endian_u16(raw) == 0o70707 || has_prefix(raw, '070707'.bytes())
		|| has_prefix(raw, '070701'.bytes()) || has_prefix(raw, '070702'.bytes())
}

fn tar(given []u8, _ u32) bool {
	size_record := 512
	if given.len < size_record {
		return false
	}
	raw := given[..size_record]
	if contains(raw[..100], [u8(`/`), `g`, `p`, `k`, `g`, `-`, `1`, 0]) {
		return false
	}
	recsum := tar_parse_octal(raw[148..156])
	if recsum == -1 {
		return false
	}
	sum1, sum2 := tar_chksum(raw)
	return recsum == sum1 || recsum == sum2
}

fn tar_parse_octal(given []u8) i64 {
	b := trim_cutset(given, [u8(` `), 0])
	if b.len == 0 {
		return -1
	}
	mut ret := i64(0)
	for c in b {
		if c == 0 {
			break
		}
		if c < `0` || c > `7` {
			return -1
		}
		ret = i64(u64(ret) << 3) | i64(c - `0`)
	}
	return ret
}

// trim_cutset trims the bytes of cutset from both ends of b, as Go's
// bytes.Trim does with an ASCII cutset.
fn trim_cutset(b []u8, cutset []u8) []u8 {
	mut start := 0
	for start < b.len && b[start] in cutset {
		start++
	}
	mut end := b.len
	for end > start && b[end - 1] in cutset {
		end--
	}
	return b[start..end]
}

fn tar_chksum(b []u8) (i64, i64) {
	mut unsigned := i64(0)
	mut signed := i64(0)
	for i, given in b {
		c := if i >= 148 && i < 156 { u8(` `) } else { given }
		unsigned += i64(c)
		signed += i64(i8(c))
	}
	return unsigned, signed
}

fn zlib(raw []u8, _ u32) bool {
	is_zlib := raw.len > 1 && raw[0] == `x` && binary.big_endian_u16(raw) % 31 == 0
	return is_zlib && !text(raw, 0)
}

// audio.go

fn flac(raw []u8, _ u32) bool {
	return has_prefix(raw, [u8(0x66), 0x4c, 0x61, 0x43, 0x00, 0x00, 0x00, 0x22])
}

fn midi(raw []u8, _ u32) bool {
	return has_prefix(raw, [u8(0x4d), 0x54, 0x68, 0x64])
}

fn ape(raw []u8, _ u32) bool {
	return has_prefix(raw, [u8(0x4d), 0x41, 0x43, 0x20, 0x96, 0x0f, 0x00, 0x00, 0x34, 0x00,
		0x00, 0x00, 0x18, 0x00, 0x00, 0x00, 0x90, 0xe3])
}

fn muse_pack(raw []u8, _ u32) bool {
	return has_prefix(raw, 'MPCK'.bytes())
}

fn au(raw []u8, _ u32) bool {
	return has_prefix(raw, [u8(0x2e), 0x73, 0x6e, 0x64])
}

fn amr(raw []u8, _ u32) bool {
	return has_prefix(raw, [u8(0x23), 0x21, 0x41, 0x4d, 0x52])
}

fn voc(raw []u8, _ u32) bool {
	return has_prefix(raw, 'Creative Voice File'.bytes())
}

fn m3u(raw []u8, _ u32) bool {
	return has_prefix(raw, '#EXTM3U\n'.bytes()) || has_prefix(raw, '#EXTM3U\r\n'.bytes())
}

fn aac(raw []u8, _ u32) bool {
	return raw.len > 1 && raw[0] == 0xff && (raw[1] == 0xf1 || raw[1] == 0xf9)
}

fn mp3(raw []u8, _ u32) bool {
	if raw.len < 3 {
		return false
	}
	if id3v2(raw) {
		return true
	}
	match binary.big_endian_u16(raw[..2]) & 0xfffe {
		0xfffa, 0xfff2, 0xffe2, 0xfffc, 0xfff4, 0xfff5 {
			return true
		}
		else {}
	}
	if has_prefix(raw, 'MO3'.bytes()) {
		return false
	}
	if has_prefix(raw, [u8(0x00), 0x00, 0x01, 0x40, 0x00, 0x00, 0x00, 0x03, 0x00, 0x00]) {
		return false
	}
	_, size := extract_frame(raw)
	return size > 0
}

fn id3v2(raw []u8) bool {
	if raw.len < 10 || !has_prefix(raw, 'ID3'.bytes()) {
		return false
	}
	if raw[3] < 2 || raw[3] > 4 {
		return false
	}
	if raw[4] != 0 {
		return false
	}
	if raw[5] & 0b1111 != 0 {
		return false
	}
	if raw[6] & 0x80 != 0 || raw[7] & 0x80 != 0 || raw[8] & 0x80 != 0 || raw[9] & 0x80 != 0 {
		return false
	}
	size := u32(raw[6]) << 21 | u32(raw[7]) << 14 | u32(raw[8]) << 7 | u32(raw[9])
	return size > 0
}

fn iff(raw []u8, container string, format string) bool {
	return raw.len > 12 && eq_bytes(raw[..4], container.bytes())
		&& eq_bytes(raw[8..12], format.bytes())
}

fn wav(raw []u8, _ u32) bool {
	return iff(raw, 'RIFF', 'WAVE')
}

fn aiff(raw []u8, _ u32) bool {
	return iff(raw, 'FORM', 'AIFF')
}

fn qcp(raw []u8, _ u32) bool {
	return iff(raw, 'RIFF', 'QLCM')
}

// binary.go

fn lnk(raw []u8, _ u32) bool {
	return has_prefix(raw, [u8(0x4c), 0x00, 0x00, 0x00, 0x01, 0x14, 0x02, 0x00])
}

fn wasm(raw []u8, _ u32) bool {
	return has_prefix(raw, [u8(0x00), 0x61, 0x73, 0x6d])
}

fn exe(raw []u8, _ u32) bool {
	return raw.len > 1 && raw[0] == 0x4d && raw[1] == 0x5a
}

fn elf(raw []u8, _ u32) bool {
	return has_prefix(raw, [u8(0x7f), 0x45, 0x4c, 0x46])
}

fn nes(raw []u8, _ u32) bool {
	return has_prefix(raw, [u8(0x4e), 0x45, 0x53, 0x1a])
}

fn swf(raw []u8, _ u32) bool {
	return has_prefix(raw, 'CWS'.bytes()) || has_prefix(raw, 'FWS'.bytes())
		|| has_prefix(raw, 'ZWS'.bytes())
}

fn torrent(raw []u8, _ u32) bool {
	return has_prefix(raw, 'd8:announce'.bytes())
}

fn par1(raw []u8, _ u32) bool {
	return has_prefix(raw, [u8(0x50), 0x41, 0x52, 0x31])
}

fn cbor(raw []u8, _ u32) bool {
	return has_prefix(raw, [u8(0xd9), 0xd9, 0xf7])
}

const macho_magic_fat = u32(0xcafebabe)
const macho_magic32 = u32(0xfeedface)
const macho_magic64 = u32(0xfeedfacf)

fn class_or_macho_fat(raw []u8) bool {
	if raw.len < 8 {
		return false
	}
	return binary.big_endian_u32(raw) == macho_magic_fat
}

fn class(raw []u8, _ u32) bool {
	return class_or_macho_fat(raw) && raw[7] > 30
}

fn macho(raw []u8, _ u32) bool {
	if class_or_macho_fat(raw) && raw[7] < 0x14 {
		return true
	}
	if raw.len < 4 {
		return false
	}
	be := binary.big_endian_u32(raw)
	le := binary.little_endian_u32(raw)
	return be == macho_magic32 || le == macho_magic32 || be == macho_magic64 || le == macho_magic64
}

const dbf_types = [u8(0x02), 0x03, 0x04, 0x05, 0x30, 0x31, 0x32, 0x42, 0x62, 0x7b, 0x82,
	0x83, 0x87, 0x8a, 0x8b, 0x8e, 0xb3, 0xcb, 0xe5, 0xf5, 0xf4, 0xfb]

fn dbf(raw []u8, _ u32) bool {
	if raw.len < 68 {
		return false
	}
	if raw[2] == 0 || raw[2] > 12 || raw[3] == 0 || raw[3] > 31 {
		return false
	}
	if raw[12] != 0x00 || raw[13] != 0x00 || raw[30] != 0x00 || raw[31] != 0x00 {
		return false
	}
	if raw[28] > 0x01 {
		return false
	}
	return raw[0] in dbf_types
}

fn elf_type(raw []u8, t u8) bool {
	return raw.len > 17 && ((raw[16] == t && raw[17] == 0x00) || (raw[16] == 0x00 && raw[17] == t))
}

fn elf_obj(raw []u8, _ u32) bool {
	return elf_type(raw, 0x01)
}

fn elf_exe(raw []u8, _ u32) bool {
	return elf_type(raw, 0x02)
}

fn elf_lib(raw []u8, _ u32) bool {
	return elf_type(raw, 0x03)
}

fn elf_dump(raw []u8, _ u32) bool {
	return elf_type(raw, 0x04)
}

fn dcm(raw []u8, _ u32) bool {
	return raw.len > 131 && eq_bytes(raw[128..132], [u8(0x44), 0x49, 0x43, 0x4d])
}

fn marc(raw []u8, _ u32) bool {
	if raw.len < 24 {
		return false
	}
	if !eq_bytes(raw[20..24], '4500'.bytes()) {
		return false
	}
	for i in 0 .. 5 {
		if raw[i] < `0` || raw[i] > `9` {
			return false
		}
	}
	return contains(raw[..if raw.len < 2048 { raw.len } else { 2048 }], [u8(0x1e)])
}

fn glb(raw []u8, _ u32) bool {
	return has_prefix(raw, [u8(0x67), 0x6c, 0x54, 0x46, 0x02, 0x00, 0x00, 0x00])
		|| has_prefix(raw, [u8(0x67), 0x6c, 0x54, 0x46, 0x01, 0x00, 0x00, 0x00])
}

fn tzif(raw []u8, _ u32) bool {
	if raw.len < 44 {
		return false
	}
	if !has_prefix(raw, 'TZif'.bytes()) {
		return false
	}
	if binary.big_endian_u32(raw[36..40]) == 0 {
		return false
	}
	return raw[4] == 0x00 || raw[4] == 0x32 || raw[4] == 0x33
}

const pyc_magic = [u32(0x02099900), 0x03099900, 0x892e0d0a, 0x04170d0a, 0x994e0d0a, 0xfcc40d0a,
	0xfdc40d0a, 0x87c60d0a, 0x88c60d0a, 0x2aeb0d0a, 0x2beb0d0a, 0x2ded0d0a, 0x2eed0d0a,
	0x3bf20d0a, 0x3cf20d0a, 0x45f20d0a, 0x59f20d0a, 0x63f20d0a, 0x6df20d0a, 0x6ef20d0a,
	0x77f20d0a, 0x81f20d0a, 0x8bf20d0a, 0x8cf20d0a, 0x95f20d0a, 0x9ff20d0a, 0xa9f20d0a,
	0xb3f20d0a, 0xb4f20d0a, 0xc7f20d0a, 0xd1f20d0a, 0xd2f20d0a, 0xdbf20d0a, 0xe5f20d0a,
	0xeff20d0a, 0xf9f20d0a, 0x03f30d0a, 0x04f30d0a, 0x0af30d0a, 0xb80b0d0a, 0xc20b0d0a,
	0xcc0b0d0a, 0xd60b0d0a, 0xe00b0d0a, 0xea0b0d0a, 0xf40b0d0a, 0xf50b0d0a, 0xff0b0d0a,
	0x090c0d0a, 0x130c0d0a, 0x1d0c0d0a, 0x1f0c0d0a, 0x270c0d0a, 0x3b0c0d0a, 0x450c0d0a,
	0x4f0c0d0a, 0x580c0d0a, 0x620c0d0a, 0x6c0c0d0a, 0x760c0d0a, 0x800c0d0a, 0x8a0c0d0a,
	0x940c0d0a, 0x9e0c0d0a, 0xb20c0d0a, 0xbc0c0d0a, 0xc60c0d0a, 0xd00c0d0a, 0xda0c0d0a,
	0xe40c0d0a, 0xee0c0d0a, 0xf80c0d0a, 0x020d0d0a, 0x0c0d0d0a, 0x160d0d0a, 0x170d0d0a,
	0x200d0d0a, 0x210d0d0a, 0x2a0d0d0a, 0x2b0d0d0a, 0x2c0d0d0a, 0x2d0d0d0a, 0x2f0d0d0a,
	0x300d0d0a, 0x310d0d0a, 0x320d0d0a, 0x330d0d0a, 0x3e0d0d0a, 0x3f0d0d0a]

fn pyc(raw []u8, _ u32) bool {
	if raw.len < 8 {
		return false
	}
	n := binary.big_endian_u32(raw)
	if n in pyc_magic {
		return true
	}
	if raw[2] == 0x0d && raw[3] == 0x0a {
		if binary.little_endian_u32(raw[4..]) > 3 {
			return false
		}
		if raw[1] == 0x0d || raw[1] == 0x0e {
			return true
		}
		m := binary.little_endian_u16(raw)
		return m == 240 || m == 256 || m == 336 || m == 384 || m == 416
	}
	return false
}

fn pcap(raw []u8, _ u32) bool {
	if raw.len < 4 {
		return false
	}
	be := binary.big_endian_u32(raw)
	le := binary.little_endian_u32(raw)
	return be == 0xa1b2c3d4 || be == 0xa1b23c4d || le == 0xa1b2c3d4 || le == 0xa1b23c4d
}
