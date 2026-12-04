// Module web holds the request and response types that handlers and
// middleware work with.
module web

import context
import net.http
import net.urllib
import json2

@[heap]
pub struct Request {
pub mut:
	ctx    context.Context = context.background()
	id     string
	method string
	path   string
	query  urllib.Values
	header http.Header
	body   string
	ip     string
	params map[string]string
	route  string // the matched route's name, if any
mut:
	form_cache ?map[string]string
}

// new_request builds a request for a method and a target such as `/a?b=1`.
pub fn new_request(method string, target string) Request {
	path := target.all_before('?')
	query := if target.contains('?') {
		urllib.parse_query(target.all_after('?')) or { urllib.new_values() }
	} else {
		urllib.new_values()
	}
	return Request{
		method: method.to_upper()
		path:   path
		query:  query
	}
}

pub fn (r &Request) param(name string) string {
	return r.params[name] or { '' }
}

// param_int reads a numeric route parameter; anything else is a 404, as a
// route like /posts/hello names no post.
pub fn (r &Request) param_int(name string) !i64 {
	s := r.params[name] or { return error('route has no parameter "${name}"') }
	if s == '' || s.len > 18 || !s.bytes().all(it.is_digit()) {
		return HttpError{
			status: 404
		}
	}
	return s.i64()
}

pub fn (r &Request) header_value(name string) string {
	return r.header.get_custom(name) or { '' }
}

pub fn (r &Request) query_value(name string) string {
	return r.query.get(name) or { '' }
}

pub fn (r &Request) is_json() bool {
	ct := r.header_value('Content-Type').to_lower()
	return ct.contains('/json') || ct.contains('+json')
}

// expects_json is true for AJAX requests and clients that ask for JSON.
pub fn (r &Request) expects_json() bool {
	if r.header_value('X-Requested-With') == 'XMLHttpRequest' {
		return true
	}
	return r.wants_json()
}

pub fn (r &Request) wants_json() bool {
	accept := r.header_value('Accept').to_lower()
	first := accept.split(',')[0].trim_space()
	return first.contains('/json') || first.contains('+json')
}

pub fn (r &Request) bearer_token() string {
	auth := r.header_value('Authorization')
	if auth.len > 7 && auth[..7].to_lower() == 'bearer ' {
		return auth[7..].trim_space()
	}
	return ''
}

// input reads a value from the query string or the body (form or JSON).
pub fn (mut r Request) input(name string) string {
	form := r.form()
	if v := form[name] {
		return v
	}
	return r.query_value(name)
}

// form parses the body once: urlencoded forms, or a flat JSON object.
pub fn (mut r Request) form() map[string]string {
	if cached := r.form_cache {
		return cached
	}
	mut out := map[string]string{}
	if r.body != '' {
		if r.is_json() {
			if obj := json2.decode[map[string]json2.Any](r.body) {
				for k, v in obj {
					out[k] = v.str()
				}
			}
		} else {
			values := urllib.parse_query(r.body) or { urllib.new_values() }
			for k, vs in values.to_map() {
				if vs.len > 0 {
					out[k] = vs[0]
				}
			}
		}
	}
	r.form_cache = out
	return out
}

// with_value attaches a request-scoped value, readable through r.ctx.
pub fn (mut r Request) with_value(key string, value context.Any) {
	r.ctx = context.with_value(r.ctx, key, value)
}

pub fn (r &Request) value(key string) ?context.Any {
	return r.ctx.value(key)
}
