module mail

import encoding.base64
import encoding.utf8
import strings
import laravel.idna

// Address is an email address with an optional display name.
pub struct Address {
pub:
	// name is the display name, such as Taylor Otwell; it may be empty.
	name string
	// email is the address itself, such as taylor@laravel.com.
	email string
}

// addr returns an address with an optional display name:
//
//	mail.to(mail.addr('ops@example.com')).cc(mail.addr('taylor@laravel.com', 'Taylor Otwell'))
pub fn addr(email string, name ...string) Address {
	return Address{
		name:  if name.len > 0 { name[0] } else { '' }
		email: email
	}
}

// mail_address returns the address itself, so an Address is a Recipient.
pub fn (a Address) mail_address() Address {
	return a
}

// Recipient is anything an email can go to, such as a user with an
// email address. Address is one.
pub interface Recipient {
	mail_address() Address
}

// str formats the address for an email's headers, as Go's net/mail does:
// the address alone without a name, and with one, the name quoted, or
// encoded as RFC 2047 says when it has characters other than ASCII.
pub fn (a Address) str() string {
	if a.name == '' {
		return a.email
	}
	at := a.email.last_index('@') or { -1 }
	mut local, domain := a.email, ''
	if at >= 0 {
		local, domain = a.email[..at], a.email[at + 1..]
	}
	mut quote_local := false
	runes := local.runes()
	for i, r in runes {
		if is_atext(r, false) {
			continue
		}
		if r == `.` && i > 0 && runes[i - 1] != `.` && i < runes.len - 1 {
			continue
		}
		quote_local = true
		break
	}
	if quote_local {
		local = quote_string(local)
	}
	address := '<${local}@${domain}>'
	mut printable := true
	for r in a.name.runes() {
		if (!is_vchar(r) && !is_wsp(r)) || r >= 0x80 {
			printable = false
			break
		}
	}
	if printable {
		return quote_string(a.name) + ' ' + address
	}
	if a.name.contains_any('"#$%&\'(),.:;<>@[]^`{|}~') {
		return b_encode(a.name) + ' ' + address
	}
	return q_encode(a.name) + ' ' + address
}

// ascii returns the address with its domain in ASCII, as international
// domains are sent.
fn (a Address) ascii() Address {
	at := a.email.index('@') or { return a }
	ascii := idna.lookup.to_ascii(a.email[at + 1..]) or { return a }
	return Address{
		name:  a.name
		email: a.email[..at] + '@' + ascii
	}
}

// check fails for an address that isn't a valid email address, or a name
// with line breaks.
fn (a Address) check(role string) ! {
	if !is_email(a.email) {
		return error('mail: the ${role} address ${go_quote(a.email)} isn\'t a valid email address')
	}
	check_line(a.name, 'the ${role} name')!
}

// is_email reports whether s is an email address as Go's
// net/mail.ParseAddress reads one and nothing more: a dot-atom local part,
// an @, and a dot-atom domain or a bracketed IP address.
fn is_email(s string) bool {
	if !utf8.validate_str(s) {
		return false
	}
	local, rest := dot_atom(s) or { return false }
	_ = local
	if !rest.starts_with('@') {
		return false
	}
	domain := rest[1..]
	if domain.starts_with('[') {
		if !domain.ends_with(']') {
			return false
		}
		literal := domain[1..domain.len - 1]
		for r in literal.runes() {
			if r in [`[`, `]`, `\\`] || !is_vchar(r) {
				return false
			}
		}
		return is_ip(literal)
	}
	_, after := dot_atom(domain) or { return false }
	return after == ''
}

// dot_atom reads a dot-atom from the start of s, and returns it and what
// follows it.
fn dot_atom(s string) ?(string, string) {
	mut end := 0
	for end < s.len {
		length := utf8_len_at(s, end)
		r := s[end..end + length].runes()[0]
		if !is_atext(r, true) {
			break
		}
		end += length
	}
	atom := s[..end]
	if atom == '' || atom.starts_with('.') || atom.ends_with('.') || atom.contains('..') {
		return none
	}
	return atom, s[end..]
}

fn is_atext(r rune, dot bool) bool {
	return match r {
		`.` { dot }
		`(`, `)`, `<`, `>`, `[`, `]`, `:`, `;`, `@`, `\\`, `,`, `"` { false }
		else { is_vchar(r) }
	}
}

fn is_vchar(r rune) bool {
	return (r >= `!` && r <= `~`) || r >= 0x80
}

fn is_wsp(r rune) bool {
	return r == ` ` || r == `\t`
}

// quote_string writes s as an RFC 5322 quoted string.
fn quote_string(s string) string {
	mut b := strings.new_builder(s.len + 2)
	b.write_u8(`"`)
	for r in s.runes() {
		if (is_vchar(r) && r != `\\` && r != `"`) || is_wsp(r) {
			b.write_rune(r)
		} else if is_vchar(r) {
			b.write_u8(`\\`)
			b.write_rune(r)
		}
	}
	b.write_u8(`"`)
	return b.str()
}

// is_ip reports whether s is an IPv4 or IPv6 address, as Go's
// net.ParseIP reads them.
fn is_ip(s string) bool {
	if s.contains(':') {
		return is_ipv6(s)
	}
	return is_ipv4(s)
}

fn is_ipv4(s string) bool {
	parts := s.split('.')
	if parts.len != 4 {
		return false
	}
	for part in parts {
		if part.len == 0 || part.len > 3 || (part.len > 1 && part[0] == `0`) {
			return false
		}
		for c in part {
			if !c.is_digit() {
				return false
			}
		}
		if part.int() > 255 {
			return false
		}
	}
	return true
}

fn is_ipv6(s string) bool {
	mut groups := 0
	mut rest := s
	mut ellipsis := false
	if rest.starts_with('::') {
		ellipsis = true
		rest = rest[2..]
		if rest == '' {
			return true
		}
	}
	for rest.len > 0 {
		// An IPv4 address may end the address.
		if rest.contains('.') && !rest.contains(':') {
			if !is_ipv4(rest) {
				return false
			}
			groups += 2
			break
		}
		end := rest.index(':') or { rest.len }
		group := rest[..end]
		if group.len == 0 || group.len > 4 {
			return false
		}
		for c in group {
			if !c.is_hex_digit() {
				return false
			}
		}
		groups++
		rest = rest[end..]
		if rest.starts_with('::') {
			if ellipsis {
				return false
			}
			ellipsis = true
			rest = rest[2..]
		} else if rest.starts_with(':') {
			rest = rest[1..]
			if rest == '' {
				return false
			}
		}
	}
	return if ellipsis { groups < 8 } else { groups == 8 }
}

// Encoded words, after Go's mime.WordEncoder: text with characters other
// than printable ASCII goes into =?utf-8?b?...?= or =?utf-8?q?...?= words of
// at most 75 characters.
const max_content_len = 75 - '=?UTF-8?q?'.len - '?='.len

const max_base64_len = max_content_len / 4 * 3

fn needs_encoding(s string) bool {
	for r in s.runes() {
		if (r < ` ` || r > `~`) && r != `\t` {
			return true
		}
	}
	return false
}

// q_encode encodes s as Go's mime.QEncoding.Encode('utf-8', s) does.
fn q_encode(s string) string {
	if !needs_encoding(s) {
		return s
	}
	mut b := strings.new_builder(48)
	b.write_string('=?utf-8?q?')
	mut current := 0
	mut i := 0
	for i < s.len {
		c := s[i]
		mut rune_len, mut enc_len := 1, 1
		if !(c >= ` ` && c <= `~` && c != `=` && c != `?` && c != `_`) {
			rune_len = utf8_len_at(s, i)
			enc_len = 3 * rune_len
		}
		if current + enc_len > max_content_len {
			b.write_string('?= =?utf-8?q?')
			current = 0
		}
		write_q(mut b, s[i..i + rune_len])
		current += enc_len
		i += rune_len
	}
	b.write_string('?=')
	return b.str()
}

fn write_q(mut b strings.Builder, s string) {
	for c in s {
		if c == ` ` {
			b.write_u8(`_`)
		} else if c >= `!` && c <= `~` && c != `=` && c != `?` && c != `_` {
			b.write_u8(c)
		} else {
			b.write_u8(`=`)
			b.write_u8('0123456789ABCDEF'[c >> 4])
			b.write_u8('0123456789ABCDEF'[c & 0x0f])
		}
	}
}

// b_encode encodes s as Go's mime.BEncoding.Encode('utf-8', s) does.
fn b_encode(s string) string {
	if !needs_encoding(s) {
		return s
	}
	mut b := strings.new_builder(48)
	b.write_string('=?utf-8?b?')
	if base64.encode_str(s).len <= max_content_len {
		b.write_string(base64.encode_str(s))
		b.write_string('?=')
		return b.str()
	}
	mut current, mut last := 0, 0
	mut i := 0
	for i < s.len {
		rune_len := utf8_len_at(s, i)
		if current + rune_len <= max_base64_len {
			current += rune_len
		} else {
			b.write_string(base64.encode_str(s[last..i]))
			b.write_string('?= =?utf-8?b?')
			last = i
			current = rune_len
		}
		i += rune_len
	}
	b.write_string(base64.encode_str(s[last..]))
	b.write_string('?=')
	return b.str()
}

// address_list formats addresses for a header, separated by commas.
fn address_list(addresses []Address) string {
	return addresses.map(it.str()).join(', ')
}

// go_quote quotes s as Go's %q does for the strings these messages show:
// in double quotes, with quotes, backslashes and control characters
// escaped.
fn go_quote(s string) string {
	mut b := strings.new_builder(s.len + 2)
	b.write_u8(`"`)
	for r in s.runes() {
		match r {
			`"` { b.write_string('\\"') }
			`\\` { b.write_string('\\\\') }
			`\n` { b.write_string('\\n') }
			`\r` { b.write_string('\\r') }
			`\t` { b.write_string('\\t') }
			else {
				if r < ` ` || r == 0x7f {
					b.write_string('\\x' + '${u8(r):02x}')
				} else {
					b.write_rune(r)
				}
			}
		}
	}
	b.write_u8(`"`)
	return b.str()
}
