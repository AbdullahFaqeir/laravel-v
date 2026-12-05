// Module mime reads media types and multipart bodies as Go 1.27's mime and
// mime/multipart packages do, for request input.
module mime

import strings
import laravel.unicode

// MediaTypeError reports a media type that doesn't parse.
pub struct MediaTypeError {
	Error
pub:
	reason string
}

pub fn (e MediaTypeError) msg() string {
	return 'mime: ${e.reason}'
}

fn media_error(reason string) IError {
	return MediaTypeError{
		reason: reason
	}
}

fn is_tspecial(c u8) bool {
	return c in [`(`, `)`, `<`, `>`, `@`, `,`, `;`, `:`, `\\`, `"`, `/`, `[`, `]`, `?`, `=`]
}

fn is_token_char(c u8) bool {
	if (c >= `0` && c <= `9`) || (c >= `a` && c <= `z`) || (c >= `A` && c <= `Z`) {
		return true
	}
	return c in [`!`, `#`, `$`, `%`, `&`, `'`, `*`, `+`, `-`, `.`, `^`, `_`, `\``, `{`, `|`, `}`,
		`~`]
}

// is_space is Go's unicode.IsSpace.
fn is_space(r rune) bool {
	if r <= 0xFF {
		return r in [`\t`, `\n`, `\v`, `\f`, `\r`, ` `, 0x85, 0xA0]
	}
	return r == 0x1680 || (r >= 0x2000 && r <= 0x200a) || r == 0x2028 || r == 0x2029 || r == 0x202f
		|| r == 0x205f || r == 0x3000
}

// decode_rune decodes one UTF-8 character as Go does: an invalid byte is
// U+FFFD of width 1.
fn decode_rune(s string, i int) (rune, int) {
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

// trim_left_space is Go's strings.TrimLeftFunc(s, unicode.IsSpace).
fn trim_left_space(s string) string {
	mut i := 0
	for i < s.len {
		r, n := decode_rune(s, i)
		if !is_space(r) {
			break
		}
		i += n
	}
	return s[i..]
}

// trim_space is Go's strings.TrimSpace.
fn trim_space(s string) string {
	t := trim_left_space(s)
	mut end := t.len
	for end > 0 {
		// Step back over one character.
		mut start := end - 1
		for start > 0 && t[start] & 0xC0 == 0x80 && end - start < 4 {
			start--
		}
		r, n := decode_rune(t, start)
		if start + n != end {
			// Not a whole character: an invalid byte, which isn't space.
			break
		}
		if !is_space(r) {
			break
		}
		end = start
	}
	return t[..end]
}

// to_lower is Go's strings.ToLower.
fn to_lower(s string) string {
	mut ascii := true
	mut has_upper := false
	for c in s {
		if c >= 0x80 {
			ascii = false
			break
		}
		if c >= `A` && c <= `Z` {
			has_upper = true
		}
	}
	if ascii {
		return if has_upper { s.to_lower() } else { s }
	}
	mut b := strings.new_builder(s.len)
	mut i := 0
	for i < s.len {
		r, n := decode_rune(s, i)
		if r == 0xFFFD && n == 1 {
			// Go writes U+FFFD for an invalid byte.
			b.write_string('�')
		} else {
			b.write_string(unicode.to_lower(r).str())
		}
		i += n
	}
	return b.str()
}

fn check_media_type_disposition(s string) ! {
	typ, rest := consume_token(s)
	if typ == '' {
		return media_error('no media type')
	}
	if rest == '' {
		return
	}
	if !rest.starts_with('/') {
		return media_error('expected slash after first token')
	}
	subtype, rest2 := consume_token(rest[1..])
	if subtype == '' {
		return media_error('expected token after slash')
	}
	if rest2 != '' {
		return media_error('unexpected content after media subtype')
	}
}

// media_type is the media type Go's mime.ParseMediaType returns, whatever
// its error: empty when the type itself or a duplicate parameter is wrong,
// and the type when only a parameter fails to parse.
pub fn media_type(v string) string {
	mt, _ := parse_media_type(v) or {
		if err is MediaTypeError && err.reason == 'invalid media parameter' {
			return trim_space(to_lower(v.all_before(';')))
		}
		return ''
	}
	return mt
}

// parse_media_type is Go's mime.ParseMediaType: the media type in lower
// case and its parameters, with RFC 2231 continuations and encodings.
pub fn parse_media_type(v_in string) !(string, map[string]string) {
	base := v_in.all_before(';')
	mediatype := trim_space(to_lower(base))
	check_media_type_disposition(mediatype)!
	mut params := map[string]string{}
	mut continuation := map[string]map[string]string{}
	mut v := v_in[base.len..]
	for v.len > 0 {
		v = trim_left_space(v)
		if v.len == 0 {
			break
		}
		key, value, rest := consume_media_param(v)
		if key == '' {
			if trim_space(rest) == ';' {
				break
			}
			return media_error('invalid media parameter')
		}
		if key.contains('*') {
			stem := key.all_before('*')
			if stem !in continuation {
				continuation[stem] = map[string]string{}
			}
			if existing := continuation[stem][key] {
				if existing != value {
					return media_error('duplicate parameter name')
				}
			}
			continuation[stem][key] = value
		} else {
			if existing := params[key] {
				if existing != value {
					return media_error('duplicate parameter name')
				}
			}
			params[key] = value
		}
		v = rest
	}
	for key, piece_map in continuation {
		single_part_key := key + '*'
		if sv := piece_map[single_part_key] {
			if decv, _ := decode_2231_enc(sv) {
				params[key] = decv
			}
			continue
		}
		mut buf := strings.new_builder(32)
		mut valid := false
		for n := 0; true; n++ {
			simple_part := '${key}*${n}'
			if sv := piece_map[simple_part] {
				valid = true
				buf.write_string(sv)
				continue
			}
			encoded_part := simple_part + '*'
			ev := piece_map[encoded_part] or { break }
			valid = true
			if n == 0 {
				if decv, _ := decode_2231_enc(ev) {
					buf.write_string(decv)
				}
			} else {
				decv, _ := percent_hex_unescape(ev)
				buf.write_string(decv)
			}
		}
		if valid {
			params[key] = buf.str()
		}
	}
	return mediatype, params
}

fn decode_2231_enc(v string) ?(string, bool) {
	i := v.index_u8(`'`)
	if i < 0 {
		return none
	}
	charset := to_lower(v[..i])
	rest := v[i + 1..]
	j := rest.index_u8(`'`)
	if j < 0 {
		return none
	}
	if charset != 'us-ascii' && charset != 'utf-8' {
		return none
	}
	decoded, ok := percent_hex_unescape(rest[j + 1..])
	if !ok {
		return none
	}
	return decoded, true
}

fn consume_token(v string) (string, string) {
	for i in 0 .. v.len {
		if !is_token_char(v[i]) {
			return v[..i], v[i..]
		}
	}
	return v, ''
}

fn consume_value(v string) (string, string) {
	if v == '' {
		return '', ''
	}
	if v[0] != `"` {
		return consume_token(v)
	}
	mut buf := strings.new_builder(v.len)
	mut i := 1
	for i < v.len {
		r := v[i]
		if r == `"` {
			return buf.str(), v[i + 1..]
		}
		if r == `\\` && i + 1 < v.len && is_tspecial(v[i + 1]) {
			buf.write_u8(v[i + 1])
			i += 2
			continue
		}
		if r == `\r` || r == `\n` {
			return '', v
		}
		buf.write_u8(v[i])
		i++
	}
	return '', v
}

fn consume_media_param(v string) (string, string, string) {
	mut rest := trim_left_space(v)
	if !rest.starts_with(';') {
		return '', '', v
	}
	rest = trim_left_space(rest[1..])
	mut param, rest2 := consume_token(rest)
	param = to_lower(param)
	if param == '' {
		return '', '', v
	}
	rest = trim_left_space(rest2)
	if !rest.starts_with('=') {
		return '', '', v
	}
	rest = trim_left_space(rest[1..])
	value, rest3 := consume_value(rest)
	if value == '' && rest3 == rest {
		return '', '', v
	}
	return param, value, rest3
}

fn ishex(c u8) bool {
	return (c >= `0` && c <= `9`) || (c >= `a` && c <= `f`) || (c >= `A` && c <= `F`)
}

fn unhex(c u8) u8 {
	return if c >= `0` && c <= `9` {
		c - `0`
	} else if c >= `a` && c <= `f` {
		c - `a` + 10
	} else if c >= `A` && c <= `F` {
		c - `A` + 10
	} else {
		0
	}
}

fn percent_hex_unescape(s string) (string, bool) {
	mut percents := 0
	mut i := 0
	for i < s.len {
		if s[i] != `%` {
			i++
			continue
		}
		percents++
		if i + 2 >= s.len || !ishex(s[i + 1]) || !ishex(s[i + 2]) {
			return '', false
		}
		i += 3
	}
	if percents == 0 {
		return s, true
	}
	mut t := []u8{cap: s.len - 2 * percents}
	i = 0
	for i < s.len {
		if s[i] == `%` {
			t << (unhex(s[i + 1]) << 4) | unhex(s[i + 2])
			i += 3
		} else {
			t << s[i]
			i++
		}
	}
	return t.bytestr(), true
}
