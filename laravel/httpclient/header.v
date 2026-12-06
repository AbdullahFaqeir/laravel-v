module httpclient

import net.urllib

// Header holds HTTP headers by name, as Go's http.Header does: each name
// in its canonical form, such as Content-Type, with its values in order.
pub type Header = map[string][]string

// get returns the first value of the header called name, or an empty
// string.
pub fn (h Header) get(name string) string {
	list := h[canonical_key(name)] or { return '' }
	return if list.len > 0 { list[0] } else { '' }
}

// values returns every value of the header called name.
pub fn (h Header) values(name string) []string {
	return h[canonical_key(name)] or { []string{} }
}

// has tells whether the header called name is there.
pub fn (h Header) has(name string) bool {
	return canonical_key(name) in h
}

// set replaces the header called name with value.
pub fn (mut h Header) set(name string, value string) {
	h[canonical_key(name)] = [value]
}

// add appends value to the header called name.
pub fn (mut h Header) add(name string, value string) {
	key := canonical_key(name)
	mut list := h[key] or { []string{} }
	list << value
	h[key] = list
}

// del removes the header called name.
pub fn (mut h Header) del(name string) {
	h.delete(canonical_key(name))
}

// clone returns a copy whose lists the original doesn't share.
pub fn (h Header) clone() Header {
	mut out := Header(map[string][]string{})
	for key, list in h {
		out[key] = list.clone()
	}
	return out
}

// canonical_key returns a header name as Go's
// textproto.CanonicalMIMEHeaderKey does: the first letter and each letter
// after a hyphen upper case, the rest lower case. A name with a byte that
// can't be in a header name stays as it is.
pub fn canonical_key(name string) string {
	for c in name.bytes() {
		if !is_token_byte(c) {
			return name
		}
	}
	mut out := []u8{len: name.len}
	mut upper := true
	for i, c in name.bytes() {
		mut b := c
		if upper && b >= `a` && b <= `z` {
			b -= 32
		} else if !upper && b >= `A` && b <= `Z` {
			b += 32
		}
		out[i] = b
		upper = b == `-`
	}
	return out.bytestr()
}

const separators = '"(),/:;<=>?@[\\]{}'

fn is_token_byte(c u8) bool {
	return c > ` ` && c < 0x7f && !separators.contains_u8(c)
}

// valid_header_name tells whether name is an HTTP token.
fn valid_header_name(name string) bool {
	if name == '' {
		return false
	}
	for c in name.bytes() {
		if !is_token_byte(c) {
			return false
		}
	}
	return true
}

// Values are query parameters or form fields by name, as Go's url.Values
// are; encode writes them sorted by name.
pub type Values = map[string][]string

// values makes Values from a map literal of one value each:
//
//	httpclient.values({'page': '2'})
pub fn values(fields map[string]string) Values {
	mut out := Values(map[string][]string{})
	for key, value in fields {
		out[key] = [value]
	}
	return out
}

// get returns the first value of the field called key, or an empty
// string.
pub fn (v Values) get(key string) string {
	list := v[key] or { return '' }
	return if list.len > 0 { list[0] } else { '' }
}

// encode writes the values as Go's url.Values.Encode does: bar=baz&foo=quux,
// sorted by name, each name and value escaped for a query string.
pub fn (v Values) encode() string {
	mut keys := map[string][]string(v).keys()
	keys.sort()
	mut parts := []string{}
	for key in keys {
		for value in v[key] or { []string{} } {
			parts << urllib.query_escape(key) + '=' + urllib.query_escape(value)
		}
	}
	return parts.join('&')
}

// parse_query reads a query string or a form body into Values, as Go's
// url.ParseQuery does, skipping parts that don't decode.
pub fn parse_query(query string) Values {
	mut out := Values(map[string][]string{})
	for part in query.split_any('&') {
		if part == '' {
			continue
		}
		raw_key, raw_value := if i := part.index('=') {
			part[..i], part[i + 1..]
		} else {
			part, ''
		}
		key := urllib.query_unescape(raw_key) or { continue }
		value := urllib.query_unescape(raw_value) or { continue }
		mut list := out[key] or { []string{} }
		list << value
		out[key] = list
	}
	return out
}
