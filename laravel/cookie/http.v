module cookie

import time

// The parts of Go's net/http cookie.go the framework sends and reads
// cookies with.

// SameSite is a cookie's SameSite attribute, as Go's http.SameSite: zero
// writes none.
pub enum SameSite {
	unset = 0
	default_mode
	lax
	strict
	none_mode
}

// Cookie is an HTTP cookie, as Go's http.Cookie.
pub struct Cookie {
pub mut:
	name   string
	value  string
	quoted bool
	path   string
	domain string
	// expires is when the cookie ends; a time before year 1601 writes no
	// Expires.
	expires time.Time
	// max_age 0 writes none, a negative one writes Max-Age=0 (delete now),
	// and a positive one is the seconds the browser keeps the cookie.
	max_age     int
	secure      bool
	http_only   bool
	same_site   SameSite
	partitioned bool
}

// str writes the cookie as a Set-Cookie header's value, as Go's
// Cookie.String: '' for a cookie whose name isn't a token, and values with
// bytes a cookie can't hold left without them.
pub fn (c Cookie) str() string {
	if !is_cookie_name_valid(c.name) {
		return ''
	}
	mut b := []string{}
	b << c.name + '=' + sanitize_cookie_value(c.value, c.quoted)
	if c.path.len > 0 {
		b << '; Path=' + sanitize(c.path, valid_cookie_path_byte)
	}
	if c.domain.len > 0 && valid_cookie_domain(c.domain) {
		d := if c.domain[0] == `.` { c.domain[1..] } else { c.domain }
		b << '; Domain=' + d
	}
	if valid_cookie_expires(c.expires) {
		b << '; Expires=' + http_date(c.expires)
	}
	if c.max_age > 0 {
		b << '; Max-Age=${c.max_age}'
	} else if c.max_age < 0 {
		b << '; Max-Age=0'
	}
	if c.http_only {
		b << '; HttpOnly'
	}
	if c.secure {
		b << '; Secure'
	}
	match c.same_site {
		.none_mode { b << '; SameSite=None' }
		.lax { b << '; SameSite=Lax' }
		.strict { b << '; SameSite=Strict' }
		else {}
	}
	if c.partitioned {
		b << '; Partitioned'
	}
	return b.join('')
}

const day_names = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat']
const month_names = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov',
	'Dec']

// http_date writes a time as Go's http.TimeFormat in UTC:
// Mon, 02 Jan 2006 15:04:05 GMT.
pub fn http_date(t time.Time) string {
	u := if t.is_local { time.unix(t.unix()) } else { t }
	wd := day_names[(u.day_of_week()) % 7]
	return '${wd}, ${u.day:02} ${month_names[u.month - 1]} ${u.year:04} ${u.hour:02}:${u.minute:02}:${u.second:02} GMT'
}

fn valid_cookie_expires(t time.Time) bool {
	return t.year >= 1601
}

fn valid_cookie_domain(v string) bool {
	if is_cookie_domain_name(v) {
		return true
	}
	return is_ipv4(v)
}

fn is_ipv4(v string) bool {
	parts := v.split('.')
	if parts.len != 4 {
		return false
	}
	for p in parts {
		if p.len == 0 || p.len > 3 || !p.bytes().all(it.is_digit()) || p.int() > 255
			|| (p.len > 1 && p[0] == `0`) {
			return false
		}
	}
	return true
}

fn is_cookie_domain_name(given string) bool {
	mut s := given
	if s.len == 0 || s.len > 255 {
		return false
	}
	if s[0] == `.` {
		s = s[1..]
	}
	mut last := u8(`.`)
	mut ok := false
	mut partlen := 0
	for c in s {
		if (c >= `a` && c <= `z`) || (c >= `A` && c <= `Z`) {
			ok = true
			partlen++
		} else if c >= `0` && c <= `9` {
			partlen++
		} else if c == `-` {
			if last == `.` {
				return false
			}
			partlen++
		} else if c == `.` {
			if last == `.` || last == `-` {
				return false
			}
			if partlen > 63 || partlen == 0 {
				return false
			}
			partlen = 0
		} else {
			return false
		}
		last = c
	}
	if last == `-` || partlen > 63 {
		return false
	}
	return ok
}

fn sanitize_cookie_value(given string, quoted bool) string {
	v := sanitize(given, valid_cookie_value_byte)
	if v.len == 0 {
		return v
	}
	if v.contains_any(' ,') || quoted {
		return '"' + v + '"'
	}
	return v
}

fn valid_cookie_value_byte(b u8) bool {
	return b >= 0x20 && b < 0x7f && b != `"` && b != `;` && b != `\\`
}

fn valid_cookie_path_byte(b u8) bool {
	return b >= 0x20 && b < 0x7f && b != `;`
}

fn sanitize(v string, valid fn (u8) bool) string {
	if v.bytes().all(valid(it)) {
		return v
	}
	return v.bytes().filter(valid(it)).bytestr()
}

// is_token_byte reports whether b may be in an HTTP token.
fn is_token_byte(b u8) bool {
	return b > 0x20 && b < 0x7f && b !in [`(`, `)`, `<`, `>`, `@`, `,`, `;`, `:`, `\\`, `"`,
		`/`, `[`, `]`, `?`, `=`, `{`, `}`]
}

fn is_cookie_name_valid(raw string) bool {
	return raw != '' && raw.bytes().all(is_token_byte(it))
}

// parse_cookie_value strips a pair of double quotes and fails on a byte a
// cookie value can't hold, as Go's parseCookieValue.
fn parse_cookie_value(given string, allow_double_quote bool) (string, bool, bool) {
	mut raw := given
	mut quoted := false
	if allow_double_quote && raw.len > 1 && raw[0] == `"` && raw[raw.len - 1] == `"` {
		raw = raw[1..raw.len - 1]
		quoted = true
	}
	for b in raw {
		if !valid_cookie_value_byte(b) {
			return '', quoted, false
		}
	}
	return raw, quoted, true
}

// trim_string is Go's textproto.TrimString: it cuts ASCII spaces and tabs
// and line breaks from both ends.
fn trim_string(s string) string {
	return s.trim(' \t\n\r')
}

// read_cookies reads the cookies of Cookie header lines, as Go's
// readCookies: a pair whose name isn't a token or whose value isn't valid
// is left out.
pub fn read_cookies(lines []string) []Cookie {
	mut cookies := []Cookie{}
	for given in lines {
		mut line := trim_string(given)
		for line.len > 0 {
			mut part := line
			if i := line.index(';') {
				part = line[..i]
				line = line[i + 1..]
			} else {
				line = ''
			}
			part = trim_string(part)
			if part == '' {
				continue
			}
			mut name := part
			mut val := ''
			if i := part.index('=') {
				name = part[..i]
				val = part[i + 1..]
			}
			name = trim_string(name)
			if !is_cookie_name_valid(name) {
				continue
			}
			value, quoted, ok := parse_cookie_value(val, true)
			if !ok {
				continue
			}
			cookies << Cookie{
				name:   name
				value:  value
				quoted: quoted
			}
		}
	}
	return cookies
}

// parse_set_cookie reads a Set-Cookie header's value, as Go's
// ParseSetCookie: attributes it doesn't know are left out.
pub fn parse_set_cookie(line string) ?Cookie {
	parts := trim_string(line).split(';')
	if parts.len == 1 && parts[0] == '' {
		return none
	}
	first := trim_string(parts[0])
	eq := first.index('=') or { return none }
	name := trim_string(first[..eq])
	if !is_cookie_name_valid(name) {
		return none
	}
	value, quoted, ok := parse_cookie_value(first[eq + 1..], true)
	if !ok {
		return none
	}
	mut c := Cookie{
		name:   name
		value:  value
		quoted: quoted
	}
	for given in parts[1..] {
		part := trim_string(given)
		if part.len == 0 {
			continue
		}
		attr := if i := part.index('=') { part[..i] } else { part }
		raw_val := if i := part.index('=') { part[i + 1..] } else { '' }
		if !attr.bytes().all(it < 0x80) {
			continue
		}
		val, _, valid := parse_cookie_value(raw_val, false)
		if !valid {
			continue
		}
		match attr.to_lower() {
			'samesite' {
				c.same_site = match val.to_lower() {
					'lax' { SameSite.lax }
					'strict' { SameSite.strict }
					'none' { SameSite.none_mode }
					else { SameSite.default_mode }
				}
			}
			'secure' {
				c.secure = true
			}
			'httponly' {
				c.http_only = true
			}
			'domain' {
				c.domain = val
			}
			'max-age' {
				if val.len > 0 && (val.bytes().all(it.is_digit())
					|| (val[0] == `-` && val.len > 1 && val[1..].bytes().all(it.is_digit()))) {
					secs := val.int()
					if !(secs != 0 && val[0] == `0`) {
						c.max_age = if secs <= 0 { -1 } else { secs }
					}
				}
			}
			'expires' {
				c.expires = parse_http_date(val) or { time.Time{} }
			}
			'path' {
				c.path = val
			}
			'partitioned' {
				c.partitioned = true
			}
			else {}
		}
	}
	return c
}

// parse_http_date reads Mon, 02 Jan 2006 15:04:05 GMT.
fn parse_http_date(s string) ?time.Time {
	f := s.split(' ')
	if f.len != 6 || f[5] != 'GMT' {
		return none
	}
	month := month_names.index(f[2]) + 1
	hms := f[4].split(':')
	if month == 0 || hms.len != 3 {
		return none
	}
	return time.new(
		year:   f[3].int()
		month:  month
		day:    f[1].int()
		hour:   hms[0].int()
		minute: hms[1].int()
		second: hms[2].int()
	)
}
