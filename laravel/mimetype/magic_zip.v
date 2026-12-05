module mimetype

// zip.go

fn od(raw []u8, mime string) bool {
	return sig_offset(raw, ('mimetype' + mime).bytes(), 30)
}

fn odt(raw []u8, _ u32) bool {
	return od(raw, 'application/vnd.oasis.opendocument.text')
}

fn ott(raw []u8, _ u32) bool {
	return od(raw, 'application/vnd.oasis.opendocument.text-template')
}

fn ods(raw []u8, _ u32) bool {
	return od(raw, 'application/vnd.oasis.opendocument.spreadsheet')
}

fn ots(raw []u8, _ u32) bool {
	return od(raw, 'application/vnd.oasis.opendocument.spreadsheet-template')
}

fn odp(raw []u8, _ u32) bool {
	return od(raw, 'application/vnd.oasis.opendocument.presentation')
}

fn otp(raw []u8, _ u32) bool {
	return od(raw, 'application/vnd.oasis.opendocument.presentation-template')
}

fn odg(raw []u8, _ u32) bool {
	return od(raw, 'application/vnd.oasis.opendocument.graphics')
}

fn otg(raw []u8, _ u32) bool {
	return od(raw, 'application/vnd.oasis.opendocument.graphics-template')
}

fn odf(raw []u8, _ u32) bool {
	return od(raw, 'application/vnd.oasis.opendocument.formula')
}

fn odc(raw []u8, _ u32) bool {
	return od(raw, 'application/vnd.oasis.opendocument.chart')
}

fn epub(raw []u8, _ u32) bool {
	return od(raw, 'application/epub+zip')
}

fn sxc(raw []u8, _ u32) bool {
	return od(raw, 'application/vnd.sun.xml.calc')
}

fn zip(raw []u8, _ u32) bool {
	return raw.len > 3 && raw[0] == 0x50 && raw[1] == 0x4b
		&& (raw[2] == 0x3 || raw[2] == 0x5 || raw[2] == 0x7)
		&& (raw[3] == 0x4 || raw[3] == 0x6 || raw[3] == 0x8)
}

fn jar(raw []u8, _ u32) bool {
	return executable_jar(raw)
		|| zip_has(raw, [ZipEntry{'META-INF/'.bytes(), false}, ZipEntry{'META-INF/MANIFEST.MF'.bytes(), false}], 1)
}

fn kmz(raw []u8, _ u32) bool {
	return zip_has(raw, [ZipEntry{'doc.kml'.bytes(), false}], 100)
}

fn executable_jar(raw []u8) bool {
	mut b := unsafe { raw }
	advance(mut b, 0x1a)
	offset := read_u16(mut b) or { return false }
	advance(mut b, int(offset) + 2)
	cafe := read_u16(mut b) or { return false }
	return cafe == 0xcafe
}

// ZipEntry is a file a zip holds, by its whole path, or by a prefix when
// dir is set.
struct ZipEntry {
	name []u8
	dir  bool
}

fn zip_entries_match(z []ZipEntry, file []u8) bool {
	for e in z {
		if e.dir {
			if has_prefix(file, e.name) {
				return true
			}
		} else if eq_bytes(file, e.name) {
			return true
		}
	}
	return false
}

fn zip_has(raw []u8, search_for []ZipEntry, stop_after int) bool {
	mut iter := ZipIterator{
		b: raw
	}
	for _ in 0 .. stop_after {
		f := iter.next()
		if f.len == 0 {
			break
		}
		if zip_entries_match(search_for, f) {
			return true
		}
	}
	return false
}

fn msoxml(raw []u8, search_for []ZipEntry, stop_after int) bool {
	mut iter := ZipIterator{
		b: raw
	}
	for i in 0 .. stop_after {
		f := iter.next()
		if f.len == 0 {
			break
		}
		if zip_entries_match(search_for, f) {
			return true
		}
		if i == 0 {
			if !eq_bytes(f, '[Content_Types].xml'.bytes()) && !has_prefix(f, '_rels/'.bytes())
				&& !has_prefix(f, 'docProps/'.bytes()) && !has_prefix(f, 'customXml/'.bytes())
				&& !has_prefix(f, '[trash]/'.bytes()) {
				return false
			}
		}
	}
	return false
}

const zip_local_file_header = [u8(`P`), `K`, 3, 4]

struct ZipIterator {
mut:
	b []u8
}

// next returns the name of the next file of the zip, or nothing.
fn (mut i ZipIterator) next() []u8 {
	n := index(i.b, zip_local_file_header)
	if n == -1 {
		return []u8{}
	}
	advance(mut i.b, n)
	if !advance(mut i.b, 0x1a) {
		return []u8{}
	}
	l := read_u16(mut i.b) or { return []u8{} }
	if !advance(mut i.b, 0x02) {
		return []u8{}
	}
	if i.b.len < int(l) {
		return []u8{}
	}
	return i.b[..l]
}

// skip_zipflinger_entry moves past the empty first entry that Android's
// zipflinger writes, and reports whether it was there.
fn (mut i ZipIterator) skip_zipflinger_entry() bool {
	saved := i.b
	if !i.try_skip_zipflinger_entry() {
		i.b = saved
		return false
	}
	return true
}

fn (mut i ZipIterator) try_skip_zipflinger_entry() bool {
	if index(i.b, zip_local_file_header) == -1 {
		return false
	}
	if !advance(mut i.b, 0x08) {
		return false
	}
	cm := read_u16(mut i.b) or { return false }
	if cm != 0 {
		return false
	}
	if !advance(mut i.b, 0x04) {
		return false
	}
	crc32 := read_u32(mut i.b) or { return false }
	if crc32 != 0 {
		return false
	}
	compressed := read_u32(mut i.b) or { return false }
	if compressed != 0 {
		return false
	}
	uncompressed := read_u32(mut i.b) or { return false }
	if uncompressed != 0 {
		return false
	}
	name_len := read_u16(mut i.b) or { return false }
	if name_len != 0 {
		return false
	}
	l := read_u16(mut i.b) or { return false }
	if !advance(mut i.b, int(l)) {
		return false
	}
	return true
}

fn apk(raw []u8, _ u32) bool {
	mut iter := ZipIterator{
		b: raw
	}
	if iter.skip_zipflinger_entry() {
		return true
	}
	return zip_has(iter.b, [
		ZipEntry{'AndroidManifest.xml'.bytes(), false},
		ZipEntry{'META-INF/com/android/build/gradle/app-metadata.properties'.bytes(), false},
		ZipEntry{'classes.dex'.bytes(), false},
		ZipEntry{'resources.arsc'.bytes(), false},
		ZipEntry{'res/drawable'.bytes(), false},
	], 100)
}
