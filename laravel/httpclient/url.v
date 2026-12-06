module httpclient

import net.urllib

// resolve returns the URL a request goes to: raw against the base URL,
// with its placeholders filled and the client's query parameters added.
fn (c Client) resolve(raw string) !string {
	mut joined := raw
	if c.base != '' && !raw.starts_with('http://') && !raw.starts_with('https://') {
		base, base_query := cut(c.base, '?')
		path, query := cut(raw, '?')
		joined = base.trim_right('/') + '/' + path.trim_left('/')
		q := (base_query + '&' + query).trim('&')
		if q != '' {
			joined += '?' + q
		}
	}
	expanded := expand(joined, c.params)!
	u := urllib.parse(expanded) or {
		return error("httpclient: the URL ${redact(expanded)} isn't valid: ${err.msg()}")
	}
	scheme := u.scheme.to_lower()
	if scheme == '' && c.base == '' {
		return error("httpclient: the URL ${redact(expanded)} isn't absolute, and the client has no base URL")
	}
	if scheme != 'http' && scheme != 'https' {
		return error('httpclient: the URL ${redact(expanded)} must start with http:// or https://')
	}
	if u.host == '' {
		return error('httpclient: the URL ${redact(expanded)} has no host')
	}
	if c.query_values.len == 0 {
		return expanded
	}
	before, fragment := cut(expanded, '#')
	path, query := cut(before, '?')
	q := (query + '&' + c.query_values.encode()).trim('&')
	mut out := path
	if q != '' {
		out += '?' + q
	}
	if expanded.contains('#') {
		out += '#' + fragment
	}
	return out
}

// cut splits s around the first sep, as Go's strings.Cut does.
fn cut(s string, sep string) (string, string) {
	i := s.index(sep) or { return s, '' }
	return s[..i], s[i + sep.len..]
}

// expand fills the URL's {name} placeholders. A value fills one path
// segment, so it can't change the path around it; {+name} inserts a
// value as it is, such as a whole base URL.
fn expand(raw string, params map[string]string) !string {
	if params.len == 0 {
		return raw
	}
	mut out := []u8{}
	mut rest := raw
	for {
		start := rest.index('{') or { break }
		length := rest[start..].index('}') or { break }
		out << rest[..start].bytes()
		placeholder := rest[start + 1..start + length]
		reserved := placeholder.starts_with('+')
		name := if reserved { placeholder[1..] } else { placeholder }
		value := params[name] or {
			return error('httpclient: the URL has a {${placeholder}} placeholder without a value: give it one with url_parameters')
		}
		if reserved {
			out << escape(value, is_reserved).bytes()
		} else {
			// Parsing resolves . and .. segments, even escaped, and an
			// empty one changes the path.
			if value == '' || value == '.' || value == '..' {
				return error("httpclient: the URL parameter ${name} can't be ${quote(value)}")
			}
			out << escape(value, is_unreserved).bytes()
		}
		rest = rest[start + length + 1..]
	}
	out << rest.bytes()
	return out.bytestr()
}

// escape percent-encodes each byte of s that keep doesn't keep.
fn escape(s string, keep fn (u8) bool) string {
	hex := '0123456789ABCDEF'
	mut out := []u8{cap: s.len}
	for b in s.bytes() {
		if keep(b) {
			out << b
		} else {
			out << `%`
			out << hex[b >> 4]
			out << hex[b & 15]
		}
	}
	return out.bytestr()
}

// is_unreserved tells whether b may stand in a path segment as it is.
fn is_unreserved(b u8) bool {
	return (b >= `a` && b <= `z`) || (b >= `A` && b <= `Z`) || (b >= `0` && b <= `9`)
		|| b in [`-`, `.`, `_`, `~`]
}

// is_reserved tells whether b may stand in a URL as it is.
fn is_reserved(b u8) bool {
	return b > ` ` && b < 0x7f && !'"<>\\^`{|}'.contains_u8(b)
}

// redact returns a URL for messages and logs without credentials, a
// query string or a fragment, which may hold secrets.
pub fn redact(raw string) string {
	mut url := raw
	for i, c in url {
		if c == `?` || c == `#` {
			url = url[..i]
			break
		}
	}
	scheme, rest := if i := url.index('://') {
		url[..i], url[i + 3..]
	} else {
		return url
	}
	authority, _ := cut(rest, '/')
	if at := authority.last_index('@') {
		return scheme + '://' + rest[at + 1..]
	}
	return url
}
