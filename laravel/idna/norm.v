module idna

import strings

// The normalization below is Unicode's NFC, as golang.org/x/text/unicode/norm
// computes it, stream-safe format included: after 30 non-starters in a row
// it inserts U+034F COMBINING GRAPHEME JOINER.

const hangul_s_base = 0xAC00
const hangul_l_base = 0x1100
const hangul_v_base = 0x1161
const hangul_t_base = 0x11A7
const hangul_l_count = 19
const hangul_v_count = 21
const hangul_t_count = 28
const hangul_n_count = hangul_v_count * hangul_t_count
const hangul_s_count = hangul_l_count * hangul_n_count
const max_non_starters = 30
const grapheme_joiner = rune(0x034F)

struct NormData {
mut:
	decompositions map[u32][]rune
	compositions   map[u64]rune
	mappings       map[u32]string
}

const norm_data = &NormData{}

fn init() {
	mut d := unsafe { norm_data }
	mut i := 0
	for i < canonical_decompositions.len {
		r := canonical_decompositions[i]
		n := int(canonical_decompositions[i + 1])
		mut runes := []rune{cap: n}
		for k in 0 .. n {
			runes << rune(canonical_decompositions[i + 2 + k])
		}
		d.decompositions[r] = runes
		i += 2 + n
	}
	for j := 0; j < compositions.len; j += 3 {
		d.compositions[(u64(compositions[j]) << 32) | u64(compositions[j + 1])] = rune(compositions[j + 2])
	}
	mut m := 0
	for r in idna_mapped_runes {
		n := int(idna_mappings[m])
		mut b := strings.new_builder(n * 2)
		for k in 0 .. n {
			b.write_string(rune(idna_mappings[m + 1 + k]).str())
		}
		d.mappings[r] = b.str()
		m += 1 + n
	}
}

// lookup_range finds r in a table of lo, hi, value triples; 0 when it isn't
// there.
fn lookup_range(table []u32, r rune) u32 {
	c := u32(r)
	mut lo := 0
	mut hi := table.len / 3
	for lo < hi {
		m := (lo + hi) / 2
		if c < table[3 * m] {
			hi = m
		} else if c > table[3 * m + 1] {
			lo = m + 1
		} else {
			return table[3 * m + 2]
		}
	}
	return 0
}

fn in_table(table []u32, r rune) bool {
	c := u32(r)
	mut lo := 0
	mut hi := table.len / 3
	for lo < hi {
		m := (lo + hi) / 2
		if c < table[3 * m] {
			hi = m
		} else if c > table[3 * m + 1] {
			lo = m + 1
		} else {
			return true
		}
	}
	return false
}

// ccc returns a rune's canonical combining class.
fn ccc(r rune) int {
	return int(lookup_range(combining_classes[..], r))
}

fn decompose_rune(r rune, mut out []rune) {
	if r >= hangul_s_base && r < hangul_s_base + hangul_s_count {
		s := r - hangul_s_base
		out << rune(hangul_l_base + s / hangul_n_count)
		out << rune(hangul_v_base + (s % hangul_n_count) / hangul_t_count)
		t := s % hangul_t_count
		if t != 0 {
			out << rune(hangul_t_base + t)
		}
		return
	}
	if d := norm_data.decompositions[u32(r)] {
		out << d
		return
	}
	out << r
}

fn compose_pair(a rune, b rune) ?rune {
	// Hangul: L + V, and LV + T.
	if a >= hangul_l_base && a < hangul_l_base + hangul_l_count && b >= hangul_v_base
		&& b < hangul_v_base + hangul_v_count {
		return rune(hangul_s_base + ((a - hangul_l_base) * hangul_v_count + (b - hangul_v_base)) * hangul_t_count)
	}
	if a >= hangul_s_base && a < hangul_s_base + hangul_s_count
		&& (a - hangul_s_base) % hangul_t_count == 0 && b > hangul_t_base
		&& b < hangul_t_base + hangul_t_count {
		return a + (b - hangul_t_base)
	}
	return norm_data.compositions[(u64(u32(a)) << 32) | u64(u32(b))] or { return none }
}

// decompose returns the canonical decomposition of runes, in canonical
// order, with a grapheme joiner after every 30 non-starters in a row.
fn decompose(input []rune) []rune {
	mut out := []rune{cap: input.len + 8}
	mut ss := 0
	mut segment_start := 0
	for r in input {
		props := lookup_range(non_starters[..], r)
		lead := int(props & 0xFF)
		trail := int(props >> 8)
		if lead == 0 {
			ss = trail
		} else {
			ss += lead
			if ss > max_non_starters {
				out << grapheme_joiner
				segment_start = out.len
				ss = trail
			}
		}
		start := out.len
		decompose_rune(r, mut out)
		// Canonical ordering: insertion sort of the new runes by class,
		// stable, never moving past a starter.
		for i in start .. out.len {
			c := ccc(out[i])
			if c == 0 {
				continue
			}
			mut j := i
			for j > segment_start && j > 0 {
				prev := ccc(out[j - 1])
				if prev == 0 || prev <= c {
					break
				}
				out[j], out[j - 1] = out[j - 1], out[j]
				j--
			}
		}
	}
	return out
}

// nfc returns s in Normalization Form C. Invalid UTF-8 reads as U+FFFD.
pub fn nfc(s string) string {
	d := decompose(runes_of(s))
	if d.len == 0 {
		return ''
	}
	mut out := []rune{cap: d.len}
	mut starter_pos := -1
	mut last_class := 0
	for ch in d {
		cls := ccc(ch)
		if starter_pos >= 0 && (last_class < cls || last_class == 0) {
			if composite := compose_pair(out[starter_pos], ch) {
				out[starter_pos] = composite
				continue
			}
		}
		if cls == 0 {
			starter_pos = out.len
			last_class = 0
		} else {
			last_class = cls
		}
		out << ch
	}
	mut b := strings.new_builder(s.len)
	for r in out {
		b.write_string(encode_rune(r))
	}
	return b.str()
}

// is_nfc reports whether s is in Normalization Form C.
pub fn is_nfc(s string) bool {
	return nfc(s) == s
}

fn encode_rune(r rune) string {
	if r < 0 || r > 0x10FFFF || (r >= 0xD800 && r <= 0xDFFF) {
		return '�'
	}
	return r.str()
}

// runes_of decodes s, an invalid byte reading as U+FFFD.
fn runes_of(s string) []rune {
	mut out := []rune{cap: s.len}
	mut i := 0
	for i < s.len {
		r, size := decode_rune(s, i)
		out << r
		i += size
	}
	return out
}

// decode_rune reads the UTF-8 character at s[i..], as Go's
// utf8.DecodeRuneInString does: an invalid byte is U+FFFD, one byte long.
fn decode_rune(s string, i int) (rune, int) {
	if i >= s.len {
		return 0xFFFD, 0
	}
	b0 := s[i]
	if b0 < 0x80 {
		return rune(b0), 1
	}
	mut need := 0
	mut r := u32(0)
	mut low := u32(0)
	if b0 & 0xE0 == 0xC0 {
		need, r, low = 1, u32(b0 & 0x1F), 0x80
	} else if b0 & 0xF0 == 0xE0 {
		need, r, low = 2, u32(b0 & 0x0F), 0x800
	} else if b0 & 0xF8 == 0xF0 {
		need, r, low = 3, u32(b0 & 0x07), 0x10000
	} else {
		return 0xFFFD, 1
	}
	if i + need >= s.len {
		return 0xFFFD, 1
	}
	for k in 1 .. need + 1 {
		c := s[i + k]
		if c & 0xC0 != 0x80 {
			return 0xFFFD, 1
		}
		r = (r << 6) | u32(c & 0x3F)
	}
	if r < low || r > 0x10FFFF || (r >= 0xD800 && r <= 0xDFFF) {
		return 0xFFFD, 1
	}
	return rune(r), need + 1
}
