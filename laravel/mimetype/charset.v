module mimetype

import laravel.unicode

// The charset detection of mimetype's internal/charset package.

const char_f = u8(0) // never appears in text
const char_t = u8(1) // appears in plain ASCII text
const char_i = u8(2) // appears in ISO-8859 text
const char_x = u8(3) // appears in non-ISO extended ASCII (Mac, IBM PC)

struct Bom {
	bom []u8
	enc string
}

const boms = [
	Bom{[u8(0xef), 0xbb, 0xbf], 'utf-8'},
	Bom{[u8(0x00), 0x00, 0xfe, 0xff], 'utf-32be'},
	Bom{[u8(0xff), 0xfe, 0x00, 0x00], 'utf-32le'},
	Bom{[u8(0xfe), 0xff], 'utf-16be'},
	Bom{[u8(0xff), 0xfe], 'utf-16le'},
]

// text_chars says how each byte appears in text, after file's encoding.c.
const text_chars = build_text_chars()

fn build_text_chars() []u8 {
	mut t := []u8{len: 256, init: char_f}
	for c in [7, 8, 9, 10, 11, 12, 13, 0x1b] {
		t[c] = char_t
	}
	for c in 0x20 .. 0x7f {
		t[c] = char_t
	}
	for c in 0x80 .. 0xa0 {
		t[c] = char_x
	}
	t[0x85] = char_t
	for c in 0xa0 .. 0x100 {
		t[c] = char_i
	}
	return t
}

// from_bom returns the charset that the BOM of content names.
fn from_bom(content []u8) string {
	for bom in boms {
		if has_prefix(content, bom.bom) {
			return bom.enc
		}
	}
	return ''
}

// from_plain returns the charset of plain text: its BOM's, UTF-8, or a
// Latin one.
fn from_plain(given []u8) string {
	if given.len == 0 {
		return ''
	}
	cset := from_bom(given)
	if cset != '' {
		return cset
	}
	mut content := unsafe { given }
	// A partial rune at the end isn't held against UTF-8.
	mut i := content.len - 1
	for i >= 0 && i > content.len - 4 {
		c := content[i]
		if c < 0x80 {
			break
		}
		if c & 0xc0 != 0x80 {
			content = content[..i]
			break
		}
		i--
	}
	if utf8_valid(content) {
		return 'utf-8'
	}
	return latin(given)
}

fn latin(content []u8) string {
	mut has_control_bytes := false
	for c in content {
		t := text_chars[c]
		if t != char_t && t != char_i {
			return ''
		}
		if c >= 0x80 && c <= 0x9f {
			has_control_bytes = true
		}
	}
	// ISO-8859-1 keeps 0x80 to 0x9F for control characters, where
	// Windows-1252 has punctuation.
	if has_control_bytes {
		return 'windows-1252'
	}
	return 'iso-8859-1'
}

// utf8_valid is Go's utf8.Valid.
fn utf8_valid(b []u8) bool {
	mut i := 0
	for i < b.len {
		if b[i] < 0x80 {
			i++
			continue
		}
		r, size := decode_rune(b[i..])
		if r == rune_error && size == 1 {
			return false
		}
		i += size
	}
	return true
}

// from_xml returns the charset of an XML document: its declaration's, or
// that of its text.
fn from_xml(content []u8) string {
	cset := from_xml_declaration(content)
	if cset != '' {
		return cset
	}
	return from_plain(content)
}

fn from_xml_declaration(given []u8) string {
	mut s := unsafe { given }
	decl := '<?xml'.bytes()
	for {
		trim_lws(mut s)
		if s.len <= decl.len {
			return ''
		}
		i, k := search(s, decl, 0)
		if i == -1 {
			return ''
		}
		advance(mut s, i + k)
		mut has_more := true
		for has_more {
			a := get_an_attribute(mut s)
			has_more = a.has_more
			if match_bytes(a.name, 'encoding'.bytes(), 0) != -1 && a.val.len != 0 {
				return a.val.bytestr()
			}
		}
	}
	return ''
}

// from_html returns the charset of an HTML document: its BOM's, its meta
// tag's, or that of its text.
fn from_html(content []u8) string {
	mut cset := from_bom(content)
	if cset != '' {
		return cset
	}
	cset = from_html_meta(content)
	if cset != '' {
		return cset
	}
	return from_plain(content)
}

const dont_know = 0
const do_need_pragma = 1
const do_not_need_pragma = 2

fn from_html_meta(given []u8) string {
	mut s := unsafe { given }
	meta := '<META'.bytes()
	body := '<BODY'.bytes()
	for {
		if skip_a_comment(mut s) {
			continue
		}
		if s.len <= meta.len {
			return ''
		}
		// The search stops at the body.
		if match_bytes(s, body, ignore_case) != -1 {
			return ''
		}
		if match_bytes(s, meta, ignore_case) == -1 {
			s = s[1..]
			continue
		}
		s = s[meta.len..]
		c := pop(mut s)
		if c == 0 || (!byte_is_ws(c) && c != `/`) {
			return ''
		}
		mut attr_list := map[string]bool{}
		mut got_pragma := false
		mut need_pragma := dont_know
		mut charset := ''
		mut has_more := true
		for has_more {
			a := get_an_attribute(mut s)
			has_more = a.has_more
			name := go_to_lower(a.name)
			if attr_list[name] {
				continue
			}
			if name.len == 0 && a.val.len == 0 {
				if need_pragma == dont_know {
					continue
				}
				if need_pragma == do_need_pragma && !got_pragma {
					continue
				}
			}
			attr_list[name] = true
			match name {
				'http-equiv' {
					if match_bytes(a.val, 'CONTENT-TYPE'.bytes(), ignore_case) != -1 {
						got_pragma = true
					}
				}
				'content' {
					charset = extract_charset_from_meta(a.val).bytestr()
					if charset.len != 0 {
						need_pragma = do_need_pragma
					}
				}
				'charset' {
					charset = a.val.bytestr()
					need_pragma = do_not_need_pragma
				}
				else {}
			}
		}
		if need_pragma == dont_know || (need_pragma == do_need_pragma && !got_pragma) {
			continue
		}
		return charset
	}
	return ''
}

// go_to_lower is Go's strings.ToLower of the bytes: invalid UTF-8 becomes
// U+FFFD.
fn go_to_lower(b []u8) string {
	mut ascii := true
	for c in b {
		if c >= 0x80 {
			ascii = false
			break
		}
	}
	if ascii {
		return to_lower_ascii(b).bytestr()
	}
	mut out := []u8{cap: b.len}
	mut i := 0
	for i < b.len {
		r, size := decode_rune(b[i..])
		i += size
		lowered := unicode.to_lower(r)
		out << lowered.str().bytes()
	}
	return out.bytestr()
}

// extract_charset_from_meta reads the charset of a meta tag's content.
fn extract_charset_from_meta(given []u8) []u8 {
	mut s := unsafe { given }
	for {
		i := index(s, 'charset'.bytes())
		if i == -1 {
			return []u8{}
		}
		advance(mut s, i + 'charset'.len)
		for byte_is_ws(peek(s)) {
			advance(mut s, 1)
		}
		if pop(mut s) != `=` {
			continue
		}
		for byte_is_ws(peek(s)) {
			advance(mut s, 1)
		}
		quote := peek(s)
		if quote == 0 {
			return []u8{}
		}
		if quote == `"` || quote == `'` {
			advance(mut s, 1)
			return trim_space(pop_until(mut s, [quote]))
		}
		return trim_space(pop_until(mut s, [u8(`;`), `\t`, `\n`, 0x0c, `\r`, ` `]))
	}
	return []u8{}
}
