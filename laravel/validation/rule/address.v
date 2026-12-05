module rule

import laravel.idna
import laravel.unicode
import laravel.validation

// email needs one email address, such as taylor@example.com. Unicode and
// quoted local parts ("first last"@example.com) and international domains
// pass. Display names, comments, IP literals such as [127.0.0.1], local
// parts over 64 bytes and addresses over 254 bytes fail.
pub const email = Check{
	name:   'email'
	passes: fn (f validation.Field) bool {
		value := string_value(f.value) or { return false }
		return valid_email(value)
	}
}

// url needs an http or https URL with a valid host. Spaces, control
// characters and ports past 65535 fail.
pub const url = url_schemes('http', 'https')

// url_schemes needs a URL with a valid host and one of schemes, such as
// url_schemes('https', 'wss').
pub fn url_schemes(schemes ...string) Check {
	return Check{
		name:   'url'
		passes: fn [schemes] (f validation.Field) bool {
			value := string_value(f.value) or { return false }
			return valid_url(value, schemes)
		}
	}
}

fn valid_email(text string) bool {
	for r in validation.runes_of(text) {
		if unicode.is_control(r) {
			return false
		}
	}
	at := text.last_index_u8(`@`)
	if at < 0 {
		return false
	}
	local, domain := text[..at], text[at + 1..]
	quoted := local.len >= 2 && local[0] == `"` && local[local.len - 1] == `"`
	if local == '' || local.len > 64 {
		return false
	}
	if !quoted {
		for r in validation.runes_of(local) {
			if validation.is_space(r) || r == `(` || r == `)` {
				return false
			}
		}
	}
	ascii_host := idna.lookup.to_ascii(domain) or { return false }
	if ascii_host == "" || ascii_host.ends_with(".") || local.len + 1 + ascii_host.len > 254 {
		return false
	}
	if quoted {
		return valid_quoted(local[1..local.len - 1])
	}
	return valid_atoms(local)
}

// valid_atoms reports whether a local part is words of letters, digits and
// the symbols an address allows, joined by single dots.
fn valid_atoms(local string) bool {
	for word in local.split('.') {
		if word == '' {
			return false
		}
		for c in word {
			if c < 0x80 && !((c >= `a` && c <= `z`) || (c >= `A` && c <= `Z`)
				|| (c >= `0` && c <= `9`) || "!#$%&'*+-/=?^_`{|}~".contains_u8(c)) {
				return false
			}
		}
	}
	return true
}

// valid_quoted reports whether the text between a local part's quotes
// escapes every quote and backslash.
fn valid_quoted(text string) bool {
	mut i := 0
	for i < text.len {
		match text[i] {
			`\\` {
				i++
				if i == text.len {
					return false
				}
			}
			`"` {
				return false
			}
			else {}
		}
		i++
	}
	return true
}

fn valid_url(text string, schemes []string) bool {
	for r in validation.runes_of(text) {
		if (r < 0x80 && !((r >= `a` && r <= `z`) || (r >= `A` && r <= `Z`)
			|| (r >= `0` && r <= `9`) || "!$&'()*+,-./:;=?@_~%#[]".contains_u8(u8(r))))
			|| unicode.is_control(r) || validation.is_space(r) {
			return false
		}
	}
	scheme, rest := validation.cut(text, '://')
	if !text.contains('://') {
		return false
	}
	mut authority := rest.all_before('/')
	authority = authority.all_before('?')
	authority = authority.all_before('#')
	if authority == '' {
		return false
	}
	mut allowed := false
	for s in schemes {
		if eq_fold(s, scheme) {
			allowed = true
			break
		}
	}
	if !allowed {
		return false
	}
	link := parse_url(text) or { return false }
	if link.host == '' {
		return false
	}
	host, port := split_host_port(link.host)
	if port != '' {
		number := validation.atoi(port) or { return false }
		if number > 65535 {
			return false
		}
	}
	return valid_host(host, link.host.starts_with('['))
}

// valid_host reports whether a URL's host is an IP address or a domain. A
// host whose last label is a number must be an IPv4 address.
fn valid_host(host string, bracketed bool) bool {
	if host == '' {
		return false
	}
	if bracketed {
		address := parse_ip(host) or { return false }
		return !address.is4
	}
	labels := host.split('.')
	last := labels[labels.len - 1]
	if last != '' && validation.all_digits(last) {
		address := parse_ip(host) or { return false }
		return address.is4
	}
	ascii_host := idna.lookup.to_ascii(host) or { return false }
	return ascii_host != "" && ascii_host != "."
}

// ParsedUrl is what valid_url needs of a URL: its host, with its port.
struct ParsedUrl {
	scheme string
	host   string
}

// parse_url reads a URL as Go's url.Parse does, as far as its host, and
// fails where it fails.
fn parse_url(raw string) ?ParsedUrl {
	u, frag := validation.cut(raw, '#')
	if raw.contains('#') && frag != '' {
		unescape(frag, .fragment)?
	}
	scheme, mut rest := get_scheme(u)?
	lower := scheme.to_lower()
	if rest.ends_with('?') && rest.count('?') == 1 {
		rest = rest[..rest.len - 1]
	} else {
		rest = rest.all_before('?')
	}
	if !rest.starts_with('/') {
		if lower != '' {
			// An opaque URL has no host.
			return ParsedUrl{
				scheme: lower
			}
		}
		segment := rest.all_before('/')
		if segment.contains(':') {
			return none
		}
	}
	mut host := ''
	if (lower != '' || !rest.starts_with('///')) && rest.starts_with('//') {
		mut authority := rest[2..]
		rest = ''
		if i := authority.index('/') {
			rest = authority[i..]
			authority = authority[..i]
		}
		host = parse_authority(lower, authority)?
	}
	unescape(rest, .path)?
	return ParsedUrl{
		scheme: lower
		host:   host
	}
}

fn get_scheme(raw string) ?(string, string) {
	for i in 0 .. raw.len {
		c := raw[i]
		if (c >= `a` && c <= `z`) || (c >= `A` && c <= `Z`) {
			continue
		}
		if (c >= `0` && c <= `9`) || c == `+` || c == `-` || c == `.` {
			if i == 0 {
				return '', raw
			}
			continue
		}
		if c == `:` {
			if i == 0 {
				return none
			}
			return raw[..i], raw[i + 1..]
		}
		return '', raw
	}
	return '', raw
}

fn parse_authority(scheme string, authority string) ?string {
	i := authority.last_index('@') or { -1 }
	host := if i < 0 {
		parse_host(scheme, authority)?
	} else {
		parse_host(scheme, authority[i + 1..])?
	}
	if i < 0 {
		return host
	}
	userinfo := authority[..i]
	if !valid_userinfo(userinfo) {
		return none
	}
	if !userinfo.contains(':') {
		unescape(userinfo, .user_password)?
	} else {
		username, password := validation.cut(userinfo, ':')
		unescape(username, .user_password)?
		unescape(password, .user_password)?
	}
	return host
}

fn parse_host(scheme string, host string) ?string {
	open := host.last_index('[') or { -1 }
	if open > 0 {
		return none
	}
	if open == 0 {
		close := host.last_index(']') or { return none }
		colon_port := host[close + 1..]
		if !valid_optional_port(colon_port) {
			return none
		}
		unescaped_port := unescape(colon_port, .host)?
		hostname := host[1..close]
		mut unescaped := ''
		if zone_idx := hostname.index('%25') {
			host_part := unescape(hostname[..zone_idx], .host)?
			zone_part := unescape(hostname[zone_idx..], .zone)?
			unescaped = host_part + zone_part
		} else {
			unescaped = unescape(hostname, .host)?
		}
		addr := parse_ip(unescaped)?
		if addr.is4 {
			return none
		}
		return '[' + unescaped + ']' + unescaped_port
	}
	if first := host.index(':') {
		mut i := first
		last := host.last_index(':') or { first }
		if last != first && scheme != 'http' && scheme != 'https' {
			// Go 1.27 allows more than one colon only outside http and
			// https.
			i = last
		}
		if !valid_optional_port(host[i..]) {
			return none
		}
	}
	return unescape(host, .host)
}

fn valid_optional_port(port string) bool {
	if port == '' {
		return true
	}
	if port[0] != `:` {
		return false
	}
	for c in port[1..] {
		if c < `0` || c > `9` {
			return false
		}
	}
	return true
}

fn split_host_port(host_port string) (string, string) {
	mut host := host_port
	mut port := ''
	if colon := host.last_index(':') {
		if valid_optional_port(host[colon..]) {
			port = host[colon + 1..]
			host = host[..colon]
		}
	}
	if host.starts_with('[') && host.ends_with(']') {
		host = host[1..host.len - 1]
	}
	return host, port
}

fn valid_userinfo(s string) bool {
	for r in validation.runes_of(s) {
		if (r >= `A` && r <= `Z`) || (r >= `a` && r <= `z`) || (r >= `0` && r <= `9`) {
			continue
		}
		if r in [`-`, `.`, `_`, `:`, `~`, `!`, `$`, `&`, `'`, `(`, `)`, `*`, `+`, `,`, `;`, `=`,
			`%`, `@`] {
			continue
		}
		return false
	}
	return true
}

enum Encoding {
	path
	host
	zone
	user_password
	fragment
}

// host_bytes are the ASCII bytes Go's url package lets a host hold as they
// are; a zone takes the same.
const host_bytes = '!"$&\'()*+,-.0123456789:;<=>ABCDEFGHIJKLMNOPQRSTUVWXYZ[]_abcdefghijklmnopqrstuvwxyz~'

fn should_escape_host(c u8) bool {
	return !host_bytes.contains_u8(c)
}

// unescape decodes %XX escapes as Go's url package does, failing where it
// fails: a broken escape, an escaped ASCII byte in a host, or a byte a host
// can't hold.
fn unescape(s string, mode Encoding) ?string {
	mut n := 0
	mut i := 0
	for i < s.len {
		c := s[i]
		if c == `%` {
			n++
			if i + 2 >= s.len || !is_hex(s[i + 1]) || !is_hex(s[i + 2]) {
				return none
			}
			if mode == .host && hex_value(s[i + 1]) < 8 && s[i..i + 3] != '%25' {
				return none
			}
			if mode == .zone {
				v := (hex_value(s[i + 1]) << 4) | hex_value(s[i + 2])
				if s[i..i + 3] != '%25' && v != ` ` && should_escape_host(v) {
					return none
				}
			}
			i += 3
			continue
		}
		if (mode == .host || mode == .zone) && c < 0x80 && should_escape_host(c) {
			return none
		}
		i++
	}
	if n == 0 {
		return s
	}
	mut out := []u8{cap: s.len}
	i = 0
	for i < s.len {
		if s[i] == `%` {
			out << (hex_value(s[i + 1]) << 4) | hex_value(s[i + 2])
			i += 3
			continue
		}
		out << s[i]
		i++
	}
	return out.bytestr()
}
