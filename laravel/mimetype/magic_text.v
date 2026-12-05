module mimetype

// text.go and text_csv.go

fn html(raw []u8, _ u32) bool {
	return markup_any(raw, ['<!DOCTYPE HTML'.bytes(), '<HTML'.bytes(), '<HEAD'.bytes(), '<SCRIPT'.bytes(),
		'<IFRAME'.bytes(), '<H1'.bytes(), '<DIV'.bytes(), '<FONT'.bytes(), '<TABLE'.bytes(),
		'<A'.bytes(), '<STYLE'.bytes(), '<TITLE'.bytes(), '<B'.bytes(), '<BODY'.bytes(),
		'<BR'.bytes(), '<P'.bytes(), '<!--'.bytes()])
}

fn xml(raw []u8, _ u32) bool {
	return markup_any(raw, ['<?XML'.bytes()])
}

fn xs(local_name string, xmlns string) XmlSig {
	return XmlSig{local_name.bytes(), xmlns.bytes()}
}

fn owl2(raw []u8, _ u32) bool {
	return xml_any(raw, [xs('<Ontology', 'xmlns="http://www.w3.org/2002/07/owl#"')])
}

fn rss(raw []u8, _ u32) bool {
	return xml_any(raw, [xs('<rss', '')])
}

fn atom(raw []u8, _ u32) bool {
	return xml_any(raw, [xs('<feed', 'xmlns="http://www.w3.org/2005/Atom"')])
}

fn kml(raw []u8, _ u32) bool {
	return xml_any(raw, [xs('<kml', 'xmlns="http://www.opengis.net/kml/2.2"'),
		xs('<kml', 'xmlns="http://earth.google.com/kml/2.0"'),
		xs('<kml', 'xmlns="http://earth.google.com/kml/2.1"'),
		xs('<kml', 'xmlns="http://earth.google.com/kml/2.2"')])
}

fn xliff(raw []u8, _ u32) bool {
	return xml_any(raw, [xs('<xliff', 'xmlns="urn:oasis:names:tc:xliff:document:1.2"')])
}

fn collada(raw []u8, _ u32) bool {
	return xml_any(raw, [
		xs('<COLLADA', 'xmlns="http://www.collada.org/2005/11/COLLADASchema"'),
	])
}

fn gml(raw []u8, _ u32) bool {
	return xml_any(raw, [xs('', 'xmlns:gml="http://www.opengis.net/gml"'),
		xs('', 'xmlns:gml="http://www.opengis.net/gml/3.2"'),
		xs('', 'xmlns:gml="http://www.opengis.net/gml/3.3/exr"')])
}

fn gpx(raw []u8, _ u32) bool {
	return xml_any(raw, [xs('<gpx', 'xmlns="http://www.topografix.com/GPX/1/1"')])
}

fn tcx(raw []u8, _ u32) bool {
	return xml_any(raw, [
		xs('<TrainingCenterDatabase', 'xmlns="http://www.garmin.com/xmlschemas/TrainingCenterDatabase/v2"'),
	])
}

fn x3d(raw []u8, _ u32) bool {
	return xml_any(raw, [
		xs('<X3D', 'xmlns:xsd="http://www.w3.org/2001/XMLSchema-instance"'),
	])
}

fn amf(raw []u8, _ u32) bool {
	return xml_any(raw, [xs('<amf', '')])
}

fn threemf(raw []u8, _ u32) bool {
	return xml_any(raw, [
		xs('<model', 'xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02"'),
	])
}

fn xfdf(raw []u8, _ u32) bool {
	return xml_any(raw, [xs('<xfdf', 'xmlns="http://ns.adobe.com/xfdf/"')])
}

fn cdx_xml(raw []u8, _ u32) bool {
	return xml_any(raw, [xs('<bom', 'xmlns="http://cyclonedx.org/schema/bom/')])
}

fn vcard(raw []u8, _ u32) bool {
	return ci_prefix(raw, ['BEGIN:VCARD\n'.bytes(), 'BEGIN:VCARD\r\n'.bytes()])
}

fn icalendar(raw []u8, _ u32) bool {
	return ci_prefix(raw, ['BEGIN:VCALENDAR\n'.bytes(), 'BEGIN:VCALENDAR\r\n'.bytes()])
}

const scws = compact_ws
const sfw = full_word
const scwsfw = compact_ws | full_word

fn sb(sig string, flag int) ShebangSig {
	return ShebangSig{sig.bytes(), flag}
}

fn php_page(raw []u8, _ u32) bool {
	return ci_prefix(raw, ['<?PHP'.bytes(), '<?\n'.bytes(), '<?\r'.bytes(), '<? '.bytes()])
}

fn php_script(raw []u8, _ u32) bool {
	return shebang(raw, [sb('/usr/local/bin/php', 0), sb('/usr/bin/php', 0), sb('/usr/bin/env php',
		scws), sb('/usr/bin/env -S php', scws)])
}

fn js(raw []u8, _ u32) bool {
	return shebang(raw, [sb('/bin/node', 0), sb('/usr/bin/node', 0), sb('/bin/nodejs', 0),
		sb('/usr/bin/nodejs', 0), sb('/usr/bin/env node', scws), sb('/usr/bin/env -S node',
		scws), sb('/usr/bin/env nodejs', scws), sb('/usr/bin/env -S nodejs', scws)])
}

fn lua(raw []u8, _ u32) bool {
	return shebang(raw, [sb('/usr/bin/lua', sfw), sb('/usr/local/bin/lua', sfw), sb('/usr/bin/env lua',
		scwsfw), sb('/usr/bin/env -S lua', scwsfw)])
}

fn perl(raw []u8, _ u32) bool {
	return shebang(raw, [sb('/usr/bin/perl', sfw), sb('/usr/bin/env perl', scwsfw), sb('/usr/bin/env -S perl',
		scwsfw)])
}

fn python(raw []u8, _ u32) bool {
	return shebang(raw, [sb('/usr/bin/python', 0), sb('/usr/local/bin/python', 0), sb('/usr/bin/env python',
		scws), sb('/usr/bin/env -S python', scws), sb('/usr/bin/python2', 0), sb('/usr/local/bin/python2',
		0), sb('/usr/bin/env python2', scws), sb('/usr/bin/env -S python2', scws), sb('/usr/bin/python3',
		0), sb('/usr/local/bin/python3', 0), sb('/usr/bin/env python3', scws), sb('/usr/bin/env -S python3',
		scws)])
}

fn ruby(raw []u8, _ u32) bool {
	return shebang(raw, [sb('/usr/bin/ruby', 0), sb('/usr/local/bin/ruby', 0), sb('/usr/bin/env ruby',
		scws), sb('/usr/bin/env -S ruby', scws)])
}

fn tcl(raw []u8, _ u32) bool {
	return shebang(raw, [sb('/usr/bin/tcl', 0), sb('/usr/local/bin/tcl', 0), sb('/usr/bin/env tcl',
		scws), sb('/usr/bin/env -S tcl', scws), sb('/usr/bin/tclsh', 0), sb('/usr/local/bin/tclsh',
		0), sb('/usr/bin/env tclsh', scws), sb('/usr/bin/env -S tclsh', scws), sb('/usr/bin/wish',
		0), sb('/usr/local/bin/wish', 0), sb('/usr/bin/env wish', scws), sb('/usr/bin/env -S wish',
		scws)])
}

fn rtf(raw []u8, _ u32) bool {
	return has_prefix(raw, '{\\rtf'.bytes())
}

fn shell(raw []u8, _ u32) bool {
	mut sigs := []ShebangSig{}
	for name in ['sh', 'bash'] {
		sigs << sb('/bin/${name}', sfw)
		if name == 'bash' {
			sigs << sb('/usr/local/bin/bash', sfw)
			sigs << sb('/usr/bin/env bash', scwsfw)
			sigs << sb('/usr/bin/env -S bash', scwsfw)
		}
	}
	for name in ['csh', 'dash', 'ksh', 'tcsh', 'zsh'] {
		sigs << sb('/bin/${name}', sfw)
		sigs << sb('/usr/local/bin/${name}', sfw)
		sigs << sb('/usr/bin/env ${name}', scwsfw)
		sigs << sb('/usr/bin/env -S ${name}', scwsfw)
	}
	return shebang(raw, sigs)
}

fn text(raw []u8, _ u32) bool {
	if from_bom(raw) != '' {
		return true
	}
	n := if raw.len < 4096 { raw.len } else { 4096 }
	for i in 0 .. n {
		c := raw[i]
		if c <= 0x08 || c == 0x0b || (c >= 0x0e && c <= 0x1a) || (c >= 0x1c && c <= 0x1f) {
			return false
		}
	}
	return true
}

fn xhtml(given []u8, _ u32) bool {
	raw := given[..if given.len < 1024 { given.len } else { 1024 }]
	mut i, _ := search(raw, '<!DOCTYPE HTML'.bytes(), compact_ws | ignore_case)
	if i != -1 {
		return true
	}
	i, _ = search(raw, '<HTML XMLNS='.bytes(), compact_ws | ignore_case)
	return i != -1
}

fn php(raw []u8, limit u32) bool {
	if php_page(raw, limit) {
		return true
	}
	return php_script(raw, limit)
}

fn json(raw []u8, limit u32) bool {
	return json_helper(raw, limit, query_none, tok_object | tok_array)
}

fn geo_json(raw []u8, limit u32) bool {
	return json_helper(raw, limit, query_geo, tok_object)
}

fn har(raw []u8, limit u32) bool {
	return json_helper(raw, limit, query_har, tok_object)
}

fn gltf(raw []u8, limit u32) bool {
	return json_helper(raw, limit, query_gltf, tok_object)
}

fn cdx_json(raw []u8, limit u32) bool {
	return json_helper(raw, limit, query_cdx, tok_object)
}

fn json_helper(raw []u8, limit u32, q string, want_tok int) bool {
	first := first_non_ws(raw)
	has_target_tok := (want_tok & tok_array > 0 && first == `[`)
		|| (want_tok & tok_object > 0 && first == `{`)
	if !has_target_tok {
		return false
	}
	lraw := raw.len
	r := json_parse(q, raw)
	if !r.query_satisfied {
		return false
	}
	if limit == 0 || i64(lraw) < i64(limit) {
		return r.parsed == lraw
	}
	return r.inspected == lraw && lraw > 0
}

fn nd_json(raw []u8, _ u32) bool {
	mut l_count, mut obj_or_arr := 0, 0
	mut s := unsafe { raw }
	for s.len != 0 {
		l := line(mut s)
		r := json_parse(query_none, l)
		if s.len == 0 {
			if r.inspected != l.len {
				return false
			}
		} else if r.parsed != l.len {
			return false
		}
		if r.first_token == tok_array || r.first_token == tok_object {
			obj_or_arr++
		}
		l_count++
	}
	return l_count > 1 && obj_or_arr > 0
}

fn svg(raw []u8, _ u32) bool {
	return svg_without_xml_declaration(raw) || svg_with_xml_declaration(raw)
}

fn svg_without_xml_declaration(raw []u8) bool {
	mut s := unsafe { raw }
	for byte_is_ws(peek(s)) {
		advance(mut s, 1)
	}
	for skip_a_comment(mut s) {
	}
	if !has_prefix(s, '<svg'.bytes()) {
		return false
	}
	target_name, target_val := 'xmlns'.bytes(), 'http://www.w3.org/2000/svg'.bytes()
	mut has_more := true
	for has_more {
		a := get_an_attribute(mut s)
		has_more = a.has_more
		if eq_bytes(a.name, target_name) && eq_bytes(a.val, target_val) {
			return true
		}
		if !has_more {
			return false
		}
	}
	return false
}

fn svg_with_xml_declaration(raw []u8) bool {
	mut s := unsafe { raw }
	for byte_is_ws(peek(s)) {
		advance(mut s, 1)
	}
	if !has_prefix(s, '<?xml'.bytes()) {
		return false
	}
	mut has_version := false
	mut has_more := true
	for has_more {
		a := get_an_attribute(mut s)
		has_more = a.has_more
		if eq_bytes(a.name, 'version'.bytes()) {
			has_version = true
			break
		}
		if !has_more {
			break
		}
	}
	if s.len > 4096 {
		s = s[..4096]
	}
	return has_version && contains(s, '<svg'.bytes())
}

fn srt(raw []u8, _ u32) bool {
	mut s := unsafe { raw }
	mut l := line(mut s)
	if l.len != 1 || l[0] != `1` {
		return false
	}
	l = line(mut s)
	if l.len != 29 {
		return false
	}
	if index_byte(l, `.`) != -1 {
		return false
	}
	sep := ' --> '.bytes()
	i := index(l, sep)
	if i == -1 {
		return false
	}
	t0 := srt_time(l[..i]) or { return false }
	t1 := srt_time(l[i + sep.len..]) or { return false }
	if t0 > t1 {
		return false
	}
	l = line(mut s)
	return l.len != 0
}

// srt_time parses a time of day as Go's time.Parse does with the layout
// 15:04:05,000, and returns it in nanoseconds.
fn srt_time(given []u8) ?i64 {
	mut v := unsafe { given }
	// 15: an hour of one or two digits, 0 to 23.
	if v.len == 0 || !is_digit(v[0]) {
		return none
	}
	mut hour := int(v[0] - `0`)
	if v.len > 1 && is_digit(v[1]) {
		hour = hour * 10 + int(v[1] - `0`)
		v = v[2..]
	} else {
		v = v[1..]
	}
	if hour > 23 {
		return none
	}
	minute := srt_two_digits(mut v, `:`)?
	second := srt_two_digits(mut v, `:`)?
	if minute > 59 || second > 59 {
		return none
	}
	// ,000: a comma or a period, then exactly three digits, which Go's
	// atoi reads with an optional sign.
	if v.len < 4 || (v[0] != `,` && v[0] != `.`) {
		return none
	}
	mut digits := unsafe { v[1..4] }
	v = v[4..]
	mut neg := false
	if digits[0] == `-` || digits[0] == `+` {
		neg = digits[0] == `-`
		digits = digits[1..]
	}
	mut frac := i64(0)
	for c in digits {
		if !is_digit(c) {
			return none
		}
		frac = frac * 10 + i64(c - `0`)
	}
	if neg && frac != 0 {
		return none
	}
	if v.len > 0 {
		return none
	}
	// Go scales by the layout's three digits, whatever a sign took.
	return ((i64(hour) * 60 + i64(minute)) * 60 + i64(second)) * 1_000_000_000 + frac * 1_000_000
}

fn srt_two_digits(mut v []u8, sep u8) ?int {
	if v.len < 3 || v[0] != sep || !is_digit(v[1]) || !is_digit(v[2]) {
		return none
	}
	n := int(v[1] - `0`) * 10 + int(v[2] - `0`)
	v = v[3..]
	return n
}

fn vtt(raw []u8, _ u32) bool {
	bom := [u8(0xef), 0xbb, 0xbf]
	webvtt := 'WEBVTT'.bytes()
	for end in [u8(0x0a), 0x0d, 0x20, 0x09] {
		mut with_bom := bom.clone()
		with_bom << webvtt
		with_bom << end
		if has_prefix(raw, with_bom) {
			return true
		}
	}
	for end in [u8(0x0a), 0x0d, 0x20, 0x09] {
		mut plain := webvtt.clone()
		plain << end
		if has_prefix(raw, plain) {
			return true
		}
	}
	mut bom_webvtt := bom.clone()
	bom_webvtt << webvtt
	return eq_bytes(raw, bom_webvtt) || eq_bytes(raw, webvtt)
}

struct Rfc822Hint {
	h           []u8
	match_flags int
}

const rfc822_hints = [
	Rfc822Hint{'Message-ID: '.bytes(), ignore_case},
	Rfc822Hint{'From: '.bytes(), 0},
	Rfc822Hint{'To: '.bytes(), 0},
	Rfc822Hint{'CC: '.bytes(), ignore_case},
	Rfc822Hint{'Date: '.bytes(), 0},
	Rfc822Hint{'Subject: '.bytes(), 0},
	Rfc822Hint{'Received: '.bytes(), 0},
	Rfc822Hint{'Relay-Version: '.bytes(), 0},
	Rfc822Hint{'#! rnews'.bytes(), 0},
	Rfc822Hint{'N#! rnews'.bytes(), 0},
	Rfc822Hint{'Forward to'.bytes(), 0},
	Rfc822Hint{'Pipe to'.bytes(), 0},
	Rfc822Hint{'DELIVERED-TO: '.bytes(), ignore_case},
	Rfc822Hint{'RETURN-PATH: '.bytes(), ignore_case},
	Rfc822Hint{'Content-Type: '.bytes(), 0},
	Rfc822Hint{'Content-Transfer-Encoding: '.bytes(), 0},
]

fn rfc822(raw []u8, _ u32) bool {
	mut b := unsafe { raw }
	if !line_has_rfc822_hint(line(mut b)) {
		return false
	}
	for _ in 0 .. 20 {
		if line_has_rfc822_hint(line(mut b)) {
			return true
		}
	}
	return false
}

fn line_has_rfc822_hint(b []u8) bool {
	for h in rfc822_hints {
		if match_bytes(b, h.h, h.match_flags) > -1 {
			return true
		}
	}
	return false
}

fn gedcom(given []u8, _ u32) bool {
	if given.len == 0 {
		return false
	}
	mut b := unsafe { given[..if given.len < 4096 { given.len } else { 4096 }] }
	for bom in [[u8(0xef), 0xbb, 0xbf], [u8(0xfe), 0xff], [u8(0xff), 0xfe]] {
		if has_prefix(b, bom) {
			advance(mut b, bom.len)
			break
		}
	}
	trim_lws(mut b)
	first_line := line(mut b)
	if !eq_bytes(first_line, '0 HEAD'.bytes()) {
		return false
	}
	for _ in 0 .. 10 {
		l := line(mut b)
		if eq_bytes(l, '1 GEDC'.bytes()) {
			return true
		}
	}
	return false
}

fn csv(raw []u8, limit u32) bool {
	return sv(raw, `,`, limit)
}

fn tsv(raw []u8, limit u32) bool {
	return sv(raw, `\t`, limit)
}

fn sv(input []u8, comma u8, limit u32) bool {
	mut r := CsvParser{
		comma:   comma
		comment: `#`
		s:       input
	}
	header_fields, has_more := r.count_fields()
	if header_fields < 2 || !has_more {
		return false
	}
	mut csv_lines := 1
	for {
		fields, more := r.count_fields()
		if !more && fields == 0 {
			break
		}
		if fields == header_fields {
			csv_lines++
		} else {
			maybe_truncated := limit > 0 && u64(input.len) >= u64(limit)
			if maybe_truncated && fields < header_fields {
				if r.s.len == 0 {
					break
				}
			}
			return false
		}
		if csv_lines >= 10 {
			return true
		}
	}
	return csv_lines >= 2
}
