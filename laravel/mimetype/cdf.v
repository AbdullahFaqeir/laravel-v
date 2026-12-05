module mimetype

import encoding.binary

// The Compound File Binary format reader of mimetype's internal/cdf
// package, which tells the Microsoft Office formats that use it apart.

enum CdfType {
	generic
	installer
	doc
	ppt
	xls
	msg
}

const cdf_magic = u64(0xE11AB1A1E011CFD0)
const dir_type_user_storage = u8(1)
const dir_type_user_stream = u8(2)
const dir_type_root_storage = u8(5)
const dir_entry_size = 128
// master_sat_size is how many SAT sector ids the file header holds.
const master_sat_size = 109

// cdf_detect tells which format a compound file is.
fn cdf_detect(raw []u8) CdfType {
	if raw.len < 512 {
		return .generic
	}
	mut c := Cdf{}
	if !cdf_parse(raw, mut c) {
		return .generic
	}
	return c.detect()
}

struct Int32s {
	b []u8
}

fn (b Int32s) at(i int) i32 {
	return i32(binary.little_endian_u32(b.b[4 * i..]))
}

fn (b Int32s) len() int {
	return b.b.len / 4
}

fn read_sec_id(b []u8) i32 {
	return i32(binary.little_endian_u32(b))
}

struct Cdf {
mut:
	data              []u8
	sec_size          int
	short_sec_size    int
	min_std_stream    u32
	sat_secs          Int32s
	sat_entries       int
	first_ssat        i32
	ssat_secs         Int32s
	dir_raw           []u8
	sst               []u8
	sst_nil           bool = true
	sst_built         bool
	root_stream_first i32
	root_stream_size  u32
	root_child        i32
	root_storage_uuid []u8 = []u8{len: 16}
}

struct DirEntry {
mut:
	name         []u8 = []u8{len: 32}
	name_len     u8
	typ          u8
	left         i32
	right        i32
	child        i32
	stream_first i32
	size         u32
	storage_uuid []u8 = []u8{len: 16}
}

fn (d &DirEntry) name_bytes() []u8 {
	return d.name[..d.name_len]
}

fn cdf_parse(raw []u8, mut c Cdf) bool {
	if raw.len < 512 || binary.little_endian_u64(raw) != cdf_magic {
		return false
	}
	sec_p2 := binary.little_endian_u16(raw[30..32])
	short_p2 := binary.little_endian_u16(raw[32..34])
	if sec_p2 > 20 || short_p2 > 20 {
		return false
	}
	c.data = raw
	c.sec_size = 1 << sec_p2
	c.short_sec_size = 1 << short_p2
	c.min_std_stream = binary.little_endian_u32(raw[56..60])
	if c.sec_size < dir_entry_size {
		return false
	}
	first_dir_sec := read_sec_id(raw[48..52])
	c.first_ssat = read_sec_id(raw[60..64])
	first_msat := read_sec_id(raw[68..72])
	n_msat := binary.little_endian_u32(raw[72..76])
	master_sat := Int32s{
		b: raw[76..76 + 4 * master_sat_size]
	}
	c.build_sat(master_sat, first_msat, n_msat)
	c.build_ssat()
	c.dir_raw = c.read_long(first_dir_sec, 0)
	c.root_stream_first = -1
	c.root_child = -1
	mut d := DirEntry{}
	n := c.dir_len()
	for i in 0 .. n {
		c.dir_at(i, mut d)
		if d.typ != dir_type_root_storage {
			continue
		}
		for j in 0 .. 16 {
			c.root_storage_uuid[j] = d.storage_uuid[j]
		}
		c.root_child = d.child
		if d.stream_first >= 0 {
			c.root_stream_first = d.stream_first
			c.root_stream_size = d.size
		}
		break
	}
	return true
}

// RootChildIter walks the children of the root storage, by its tree or,
// when it has none to use, by every entry.
struct RootChildIter {
mut:
	d       DirEntry
	n       int
	i       int
	flat    bool
	visited int
	sp      int
	stack   []i32 = []i32{len: 64}
}

fn (c &Cdf) root_children() RootChildIter {
	mut it := RootChildIter{
		n: c.dir_len()
	}
	if c.root_child >= 0 && int(c.root_child) < it.n {
		it.stack[0] = c.root_child
		it.sp = 1
	} else {
		it.flat = true
	}
	return it
}

fn (mut it RootChildIter) next(c &Cdf) bool {
	if it.flat {
		if it.i >= it.n {
			return false
		}
		c.dir_at(it.i, mut it.d)
		it.i++
		return true
	}
	for it.sp > 0 {
		it.sp--
		id := it.stack[it.sp]
		if id < 0 || int(id) >= it.n {
			continue
		}
		it.visited++
		if it.visited > it.n {
			// Sibling pointers of a broken directory go round.
			return false
		}
		c.dir_at(int(id), mut it.d)
		for sib in [it.d.left, it.d.right] {
			if sib >= 0 && it.sp < it.stack.len {
				it.stack[it.sp] = sib
				it.sp++
			}
		}
		return true
	}
	return false
}

fn (mut c Cdf) detect() CdfType {
	for name in ['\x05SummaryInformation', '\x05DocumentSummaryInformation'] {
		t, ok := c.detect_from_summary(name)
		if ok {
			return t
		}
	}
	mut it := c.root_children()
	for it.next(c) {
		t, ok := lookup_section(it.d.name_bytes(), it.d.typ)
		if ok {
			return t
		}
	}
	return .generic
}

fn (mut c Cdf) detect_from_summary(stream_name string) (CdfType, bool) {
	if eq_bytes(c.root_storage_uuid, msi_clsid) {
		return .installer, true
	}
	raw := c.user_stream(stream_name) or { return .generic, false }
	app := summary_app_name(raw)
	if app.len > 0 {
		t, ok := lookup_substring(app, app2type)
		if ok {
			return t, true
		}
	}
	mut it := c.root_children()
	for it.next(c) {
		if it.d.name_len == 0 {
			continue
		}
		t, ok := lookup_substring(it.d.name_bytes(), name2type)
		if ok {
			return t, true
		}
	}
	return .generic, true
}

fn (mut c Cdf) build_ssat() {
	max_ids := c.data.len / c.sec_size + 1
	mut buf := []u8{cap: 32}
	mut sid := c.first_ssat
	for sid >= 0 {
		if int(sid) >= c.sat_len() {
			break
		}
		if _ := c.sector(sid) {
		} else {
			break
		}
		mut tmp := []u8{len: 4}
		binary.little_endian_put_u32(mut tmp, u32(sid))
		buf << tmp
		if buf.len / 4 > max_ids {
			break
		}
		sid = c.sat_at(sid)
	}
	c.ssat_secs = Int32s{
		b: buf
	}
}

fn (c &Cdf) ssat_at(i i32) i32 {
	if i < 0 {
		return -1
	}
	per_sec := i32(c.sec_size / 4)
	sec_idx := int(i / per_sec)
	if sec_idx >= c.ssat_secs.len() {
		return -1
	}
	sid := c.ssat_secs.at(sec_idx)
	buf := c.sector(sid) or { return -1 }
	entry_idx := i % per_sec
	if entry_idx >= i32(buf.len / 4) {
		return -1
	}
	return i32(binary.little_endian_u32(buf[4 * entry_idx..]))
}

// short_stream returns the short-stream pool, or none where Go's is nil.
fn (mut c Cdf) short_stream() ?[]u8 {
	if !c.sst_built {
		c.sst_built = true
		if c.root_stream_first >= 0 {
			if sst := c.read_long_or_none(c.root_stream_first, c.root_stream_size) {
				c.sst = sst
				c.sst_nil = false
			}
		}
	}
	if c.sst_nil {
		return none
	}
	return c.sst
}

fn (c &Cdf) sat_len() int {
	return c.sat_entries
}

fn (c &Cdf) sat_at(i i32) i32 {
	per_sec := c.sec_size / 4
	sec_idx := int(i) / per_sec
	entry_idx := int(i) % per_sec
	sec_id := c.sat_secs.at(sec_idx)
	off := c.sec_size * (1 + int(sec_id)) + 4 * entry_idx
	return read_sec_id(c.data[off..])
}

fn (c &Cdf) sector(secid i32) ?[]u8 {
	if secid < 0 {
		return none
	}
	off := i64(c.sec_size) * (1 + i64(secid))
	if off >= i64(c.data.len) {
		return none
	}
	end := if off + i64(c.sec_size) < i64(c.data.len) {
		off + i64(c.sec_size)
	} else {
		i64(c.data.len)
	}
	if end - off < 4 {
		return none
	}
	return c.data[off..end]
}

fn (mut c Cdf) build_sat(master_sat Int32s, first_msat i32, n_msat u32) {
	if first_msat < 0 || n_msat == 0 {
		c.sat_secs = master_sat
		c.sat_entries = c.compute_sat_len()
		return
	}
	max_ids := c.data.len / c.sec_size + 1
	mut buf := []u8{cap: 4 * master_sat_size}
	for i in 0 .. master_sat.len() {
		if master_sat.at(i) < 0 {
			break
		}
		buf << master_sat.b[4 * i..4 * i + 4]
	}
	per_sec := c.sec_size / 4 - 1
	mut mid := first_msat
	mut j := u32(0)
	chain: for j < n_msat && mid >= 0 {
		buf_sec := c.sector(mid) or { break }
		msa := Int32s{
			b: buf_sec
		}
		for k in 0 .. per_sec {
			if k >= msa.len() || msa.at(k) < 0 {
				break chain
			}
			buf << msa.b[4 * k..4 * k + 4]
			if buf.len / 4 > max_ids {
				break chain
			}
		}
		if per_sec >= msa.len() {
			break
		}
		mid = msa.at(per_sec)
		j++
	}
	c.sat_secs = Int32s{
		b: buf
	}
	c.sat_entries = c.compute_sat_len()
}

fn (c &Cdf) compute_sat_len() int {
	per_sec := c.sec_size / 4
	mut total := 0
	for i in 0 .. c.sat_secs.len() {
		sec := c.sat_secs.at(i)
		if sec < 0 {
			break
		}
		off := i64(c.sec_size) * (1 + i64(sec))
		if off >= i64(c.data.len) {
			break
		}
		avail := i64(c.data.len) - off
		if avail >= i64(c.sec_size) {
			total += per_sec
			continue
		}
		total += int(avail / 4)
		break
	}
	return total
}

fn (c &Cdf) read_long(first i32, length u32) []u8 {
	mut sid := first
	if sid >= 0 {
		max_sec := c.data.len / c.sec_size + 1
		mut n := 0
		mut s := sid
		mut contiguous := true
		for s >= 0 {
			if int(s) >= c.sat_len() {
				break
			}
			n++
			if n > max_sec {
				contiguous = false
				break
			}
			next := c.sat_at(s)
			if next >= 0 && i64(next) != i64(s) + 1 {
				contiguous = false
				break
			}
			s = next
		}
		if contiguous {
			off := i64(c.sec_size) * (1 + i64(sid))
			if off >= i64(c.data.len) {
				return []u8{}
			}
			end := if off + i64(n) * i64(c.sec_size) < i64(c.data.len) {
				off + i64(n) * i64(c.sec_size)
			} else {
				i64(c.data.len)
			}
			mut out := unsafe { c.data[off..end] }
			if length > 0 && i64(length) < i64(out.len) {
				out = out[..length]
			}
			return out
		}
	}
	max_bytes := c.data.len
	mut out := []u8{cap: c.sec_size}
	for sid >= 0 {
		if int(sid) >= c.sat_len() {
			break
		}
		buf := c.sector(sid) or { break }
		out << buf
		if out.len >= max_bytes {
			break
		}
		sid = c.sat_at(sid)
	}
	if length > 0 && i64(length) < i64(out.len) {
		out = out[..length]
	}
	return out
}

// read_short reads a stream from the short-stream pool. It reports false
// where Go's returns nil: when there is no pool.
fn (mut c Cdf) read_short(first i32, length u32) ?[]u8 {
	sst := c.short_stream()?
	mut sid := first
	mut out := []u8{cap: c.short_sec_size}
	for sid >= 0 {
		off := i64(sid) * i64(c.short_sec_size)
		if off + i64(c.short_sec_size) > i64(sst.len) {
			break
		}
		out << sst[int(off)..int(off) + c.short_sec_size]
		if length > 0 && i64(out.len) >= i64(length) {
			break
		}
		if out.len >= sst.len {
			break
		}
		sid = c.ssat_at(sid)
	}
	if length > 0 && i64(length) < i64(out.len) {
		out = out[..length]
	}
	return out
}

fn (mut c Cdf) read_chain(sid i32, length u32) ?[]u8 {
	if length < c.min_std_stream && c.root_stream_first >= 0 {
		return c.read_short(sid, length)
	}
	return c.read_long_or_none(sid, length)
}

// read_long_or_none is read_long, with none where Go's returns nil.
fn (c &Cdf) read_long_or_none(sid i32, length u32) ?[]u8 {
	if sid >= 0 && c.long_is_contiguous(sid) {
		off := i64(c.sec_size) * (1 + i64(sid))
		if off >= i64(c.data.len) {
			return none
		}
	}
	return c.read_long(sid, length)
}

// long_is_contiguous reports whether read_long takes its contiguous path
// for a chain.
fn (c &Cdf) long_is_contiguous(sid i32) bool {
	max_sec := c.data.len / c.sec_size + 1
	mut n := 0
	mut s := sid
	for s >= 0 {
		if int(s) >= c.sat_len() {
			break
		}
		n++
		if n > max_sec {
			return false
		}
		next := c.sat_at(s)
		if next >= 0 && i64(next) != i64(s) + 1 {
			return false
		}
		s = next
	}
	return true
}

fn (c &Cdf) dir_len() int {
	return c.dir_raw.len / dir_entry_size
}

fn (c &Cdf) dir_at(i int, mut out DirEntry) {
	raw := c.dir_raw[i * dir_entry_size..]
	l := int(binary.little_endian_u16(raw[64..]))
	name_len := if l < 64 { l } else { 64 }
	mut k := u8(0)
	for j in 0 .. name_len / 2 {
		lo, hi := raw[2 * j], raw[2 * j + 1]
		if lo == 0 && hi == 0 {
			break
		}
		out.name[k] = lo
		k++
	}
	out.name_len = k
	out.typ = raw[66]
	out.left = read_sec_id(raw[68..72])
	out.right = read_sec_id(raw[72..76])
	out.child = read_sec_id(raw[76..80])
	out.stream_first = read_sec_id(raw[116..120])
	out.size = binary.little_endian_u32(raw[120..])
	for j in 0 .. 16 {
		out.storage_uuid[j] = raw[80 + j]
	}
}

fn (mut c Cdf) user_stream(name string) ?[]u8 {
	mut it := c.root_children()
	for it.next(c) {
		if it.d.typ == dir_type_user_stream && it.d.name_bytes().bytestr() == name {
			return c.read_chain(it.d.stream_first, it.d.size)
		}
	}
	return none
}

const prop_id_name_of_application = u32(0x12)
const type_mask = u32(0x0fff)
const type_vector = u32(0x1000)
const type_string_ascii = u32(0x1e)
const type_string_wide = u32(0x1f)
// section_decl_offset is where a property set's header declares its
// section.
const section_decl_offset = 0x1c

fn summary_app_name(stream []u8) []u8 {
	if stream.len < section_decl_offset + 20 {
		return []u8{}
	}
	sd_off := binary.little_endian_u32(stream[section_decl_offset + 16..])
	if u64(sd_off) + 8 > u64(stream.len) {
		return []u8{}
	}
	section := stream[sd_off..]
	sh_len := binary.little_endian_u32(section[0..])
	n_props := binary.little_endian_u32(section[4..])
	if u64(sh_len) > u64(section.len) || n_props > 1 << 16 || 8 + 8 * n_props > sh_len {
		return []u8{}
	}
	for i in u32(0) .. n_props {
		base := 8 + 8 * i
		id := binary.little_endian_u32(section[base..])
		if id != prop_id_name_of_application {
			continue
		}
		off := binary.little_endian_u32(section[base + 4..])
		if u64(off) + 8 > u64(sh_len) {
			return []u8{}
		}
		typ := binary.little_endian_u32(section[off..])
		if typ & type_vector != 0 {
			return []u8{}
		}
		step := match typ & type_mask {
			type_string_ascii { u32(1) }
			type_string_wide { u32(2) }
			else { return []u8{} }
		}
		slen := binary.little_endian_u32(section[off + 4..])
		start := u64(off) + 8
		end := start + u64(slen) * u64(step)
		if end > u64(sh_len) {
			return []u8{}
		}
		return printable_low_bytes(section[start..end], int(step))
	}
	return []u8{}
}

fn printable_low_bytes(b []u8, step int) []u8 {
	mut out := []u8{cap: b.len / step}
	mut i := 0
	for i + step <= b.len {
		c := b[i]
		if c == 0 {
			break
		}
		if c >= 0x20 && c < 0x7f {
			out << c
		}
		i += step
	}
	return out
}

struct CdfPattern {
	needle []u8
	typ    CdfType
}

const app2type = [
	CdfPattern{'WORD'.bytes(), CdfType.doc},
	CdfPattern{'EXCEL'.bytes(), CdfType.xls},
	CdfPattern{'POWERPOINT'.bytes(), CdfType.ppt},
	CdfPattern{'ADVANCED INSTALLER'.bytes(), CdfType.installer},
	CdfPattern{'INSTALLSHIELD'.bytes(), CdfType.installer},
	CdfPattern{'MICROSOFT PATCH COMPILER'.bytes(), CdfType.installer},
	CdfPattern{'NANT'.bytes(), CdfType.installer},
	CdfPattern{'WINDOWS INSTALLER'.bytes(), CdfType.installer},
]

const name2type = [
	CdfPattern{'BOOK'.bytes(), CdfType.xls},
	CdfPattern{'WORKBOOK'.bytes(), CdfType.xls},
	CdfPattern{'WORDDOCUMENT'.bytes(), CdfType.doc},
	CdfPattern{'POWERPOINT'.bytes(), CdfType.ppt},
	CdfPattern{'DIGITALSIGNATURE'.bytes(), CdfType.installer},
]

fn lookup_substring(v []u8, t []CdfPattern) (CdfType, bool) {
	for p in t {
		i, _ := search(v, p.needle, ignore_case)
		if i != -1 {
			return p.typ, true
		}
	}
	return .generic, false
}

const msi_clsid = [u8(0x84), 0x10, 0x0c, 0x00, 0x00, 0x00, 0x00, 0x00, 0xc0, 0x00, 0x00,
	0x00, 0x00, 0x00, 0x00, 0x46]

struct CdfSection {
	name string
	typ  u8
	cdf  CdfType
}

const section_types = [
	CdfSection{'Book', dir_type_user_stream, CdfType.xls},
	CdfSection{'Workbook', dir_type_user_stream, CdfType.xls},
	CdfSection{'WordDocument', dir_type_user_stream, CdfType.doc},
	CdfSection{'PowerPoint Document', dir_type_user_stream, CdfType.ppt},
	CdfSection{'__properties_version1.0', dir_type_user_stream, CdfType.msg},
	CdfSection{'__recip_version1.0_#00000000', dir_type_user_storage, CdfType.msg},
]

fn lookup_section(name []u8, typ u8) (CdfType, bool) {
	for s in section_types {
		if s.typ == typ && name.bytestr() == s.name {
			return s.cdf, true
		}
	}
	return .generic, false
}
