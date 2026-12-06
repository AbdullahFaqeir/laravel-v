module middleware

import time
import laravel.httpclient
import laravel.regexp
import laravel.web

// HandleCORS answers browsers' CORS preflight requests, and gives answers
// the Access-Control headers that let pages of other origins call the
// application. Its zero value opens the paths under /api/ to every origin,
// method and header.
//
// It runs as global middleware, before routing, so preflight OPTIONS
// requests need no routes of their own. Its rules are those of the
// rs/cors library the Go port uses, which this ports.
pub struct HandleCORS {
pub:
	// paths are the URL path patterns that get CORS headers, where * stands
	// for any text. Empty, it's ['api/*'].
	paths []string
	// allowed_origins are the origins that may call those paths, such as
	// https://app.example.com. One may hold a single *, such as
	// https://*.example.com. With neither allowed_origins nor
	// allowed_origin_patterns, every origin may.
	allowed_origins []string
	// allowed_origin_patterns are regular expressions of more allowed
	// origins, such as preview deployments. Anchor each with ^ and $, since
	// they match anywhere in the origin:
	//
	//	regexp.must_compile(r'^https://pr-\d+\.preview\.example\.com$')
	allowed_origin_patterns []regexp.Regexp
	// allowed_methods are the methods other origins may use. Empty, every
	// standard method is allowed.
	allowed_methods []string
	// allowed_headers are the request headers other origins may send.
	// Empty, every header is allowed.
	allowed_headers []string
	// exposed_headers are the response headers that browser scripts may
	// read.
	exposed_headers []string
	// max_age is how long browsers may keep a preflight's answer.
	max_age time.Duration
	// allow_credentials lets cross-origin requests carry cookies and HTTP
	// credentials.
	allow_credentials bool
}

// default_cors_paths are the paths a HandleCORS without paths opens.
const default_cors_paths = ['api/*']

pub fn (m HandleCORS) handle(mut r web.Request, next web.Next) web.Response {
	paths := if m.paths.len == 0 { default_cors_paths } else { m.paths }
	if !r.path_is(...paths) {
		return next(mut r)
	}
	c := m.cors()
	mut header := map[string][]string{}
	// HandlerFunc answers a preflight with a status of its own.
	if r.method == 'OPTIONS' && r.header_value('Access-Control-Request-Method') != '' {
		c.handle_preflight(r, mut header)
		mut res := web.Response{
			status: c.options_success_status
		}
		set_headers(mut res, header, true)
		return res
	}
	c.handle_actual_request(r, mut header)
	mut res := next(mut r)
	set_headers(mut res, header, false)
	return res
}

// set_headers adds the CORS headers to res. On a handler's answer, its
// Vary is kept after CORS's, and a header it set is kept.
fn set_headers(mut res web.Response, header map[string][]string, preflight bool) {
	mut keys := header.keys()
	keys.sort()
	for key in keys {
		values := header[key] or { continue }
		if key == 'Vary' && !preflight {
			mut all := values.clone()
			all << res.header.custom_values(key)
			res.header.delete_custom(key)
			for value in all {
				res.header.add_custom(key, value) or {}
			}
			continue
		}
		if !preflight && res.header.custom_values(key).len > 0 {
			continue
		}
		res.header.delete_custom(key)
		for value in values {
			res.header.add_custom(key, value) or {}
		}
	}
}

// Cors is rs/cors's Cors, as HandleCORS's settings make it.
struct Cors {
	allowed_origins        []string
	allowed_w_origins      []Wildcard
	allow_origin_func      ?fn (r &web.Request, origin string) (bool, []string)
	allowed_headers        SortedSet
	allowed_methods        []string
	exposed_headers        []string
	max_age                []string
	allowed_origins_all    bool
	allowed_headers_all    bool
	options_success_status int
	allow_credentials      bool
	preflight_vary         []string
}

// CorsOptions are rs/cors's Options that HandleCORS sets.
struct CorsOptions {
	allowed_origins   []string
	allow_origin_func ?fn (r &web.Request, origin string) (bool, []string)
	allowed_methods   []string
	allowed_headers   []string
	exposed_headers   []string
	max_age           int
	allow_credentials bool
}

fn (m HandleCORS) options() CorsOptions {
	mut methods := m.allowed_methods.clone()
	if methods.len == 0 {
		methods = ['GET', 'HEAD', 'POST', 'PUT', 'PATCH', 'DELETE', 'OPTIONS']
	}
	mut headers := m.allowed_headers.clone()
	if headers.len == 0 {
		headers = ['*']
	}
	// Browsers refuse a credentialed answer whose allowed origin is *, so
	// every origin is allowed by name instead.
	every_origin := m.allowed_origins.len + m.allowed_origin_patterns.len == 0
		|| '*' in m.allowed_origins
	mut func := ?fn (r &web.Request, origin string) (bool, []string)(none)
	if every_origin && m.allow_credentials {
		func = fn (_ &web.Request, _ string) (bool, []string) {
			return true, []string{}
		}
	} else if !every_origin && m.allowed_origin_patterns.len > 0 {
		named := new_cors(CorsOptions{
			allowed_origins: m.allowed_origins
		})
		origins := m.allowed_origins.clone()
		patterns := m.allowed_origin_patterns.clone()
		func = fn [named, origins, patterns] (r &web.Request, origin string) (bool, []string) {
			if origins.len > 0 && named.origin_allowed(r) {
				return true, []string{}
			}
			for pattern in patterns {
				if pattern.match_string(origin) {
					return true, []string{}
				}
			}
			return false, []string{}
		}
	}
	return CorsOptions{
		allowed_origins:   m.allowed_origins
		allow_origin_func: func
		allowed_methods:   methods
		allowed_headers:   headers
		exposed_headers:   m.exposed_headers
		max_age:           int(m.max_age / time.second)
		allow_credentials: m.allow_credentials
	}
}

// cors returns rs/cors's handler for m's settings.
fn (m HandleCORS) cors() Cors {
	return new_cors(m.options())
}

fn new_cors(options CorsOptions) Cors {
	mut allowed_origins := []string{}
	mut allowed_w_origins := []Wildcard{}
	mut origins_all := false
	mut func := options.allow_origin_func
	if func == none {
		if options.allowed_origins.len == 0 {
			origins_all = true
		} else {
			for o in options.allowed_origins {
				origin := o.to_lower()
				if origin == '*' {
					origins_all = true
					allowed_origins = []
					allowed_w_origins = []
					break
				} else if i := origin.index('*') {
					allowed_w_origins << Wildcard{origin[..i], origin[i + 1..]}
				} else {
					allowed_origins << origin
				}
			}
		}
	}

	mut headers := SortedSet{}
	mut headers_all := false
	if options.allowed_headers.len == 0 {
		headers = new_sorted_set(['accept', 'content-type', 'x-requested-with'])
	} else {
		headers = new_sorted_set(options.allowed_headers.map(it.to_lower()))
		if '*' in options.allowed_headers {
			headers_all = true
			headers = SortedSet{}
		}
	}
	methods := if options.allowed_methods.len == 0 {
		['GET', 'POST', 'HEAD']
	} else {
		options.allowed_methods.clone()
	}
	mut exposed := []string{}
	if options.exposed_headers.len > 0 {
		exposed = [options.exposed_headers.map(httpclient.canonical_key(it)).join(', ')]
	}
	mut max_age := []string{}
	if options.max_age > 0 {
		max_age = [options.max_age.str()]
	} else if options.max_age < 0 {
		max_age = ['0']
	}
	return Cors{
		allowed_origins:        allowed_origins
		allowed_w_origins:      allowed_w_origins
		allow_origin_func:      func
		allowed_headers:        headers
		allowed_methods:        methods
		exposed_headers:        exposed
		max_age:                max_age
		allowed_origins_all:    origins_all
		allowed_headers_all:    headers_all
		options_success_status: 204
		allow_credentials:      options.allow_credentials
		preflight_vary:         ['Origin, Access-Control-Request-Method, Access-Control-Request-Headers']
	}
}

fn (c &Cors) handle_preflight(r &web.Request, mut headers map[string][]string) {
	origin := r.header_value('Origin')
	if r.method != 'OPTIONS' {
		return
	}
	mut vary := headers['Vary'] or { []string{} }
	vary << c.preflight_vary[0]
	headers['Vary'] = vary
	allowed, additional := c.is_origin_allowed(r, origin)
	if additional.len > 0 {
		mut v := headers['Vary'] or { []string{} }
		v << additional.map(httpclient.canonical_key(it)).join(', ')
		headers['Vary'] = v
	}
	if origin == '' || !allowed {
		return
	}
	request_method := r.header_value('Access-Control-Request-Method')
	if !c.is_method_allowed(request_method) {
		return
	}
	request_headers := r.header.custom_values('Access-Control-Request-Headers')
	found := request_headers.len > 0
	if found && !c.allowed_headers_all && !c.allowed_headers.accepts(request_headers) {
		return
	}
	if c.allowed_origins_all {
		headers['Access-Control-Allow-Origin'] = ['*']
	} else {
		headers['Access-Control-Allow-Origin'] = r.header.custom_values('Origin')
	}
	headers['Access-Control-Allow-Methods'] = r.header.custom_values('Access-Control-Request-Method')
	if found && request_headers[0].len > 0 {
		headers['Access-Control-Allow-Headers'] = request_headers
	}
	if c.allow_credentials {
		headers['Access-Control-Allow-Credentials'] = ['true']
	}
	if c.max_age.len > 0 {
		headers['Access-Control-Max-Age'] = c.max_age
	}
}

fn (c &Cors) handle_actual_request(r &web.Request, mut headers map[string][]string) {
	origin := r.header_value('Origin')
	allowed, additional := c.is_origin_allowed(r, origin)
	mut vary := headers['Vary'] or { []string{} }
	vary << 'Origin'
	headers['Vary'] = vary
	if additional.len > 0 {
		mut v := headers['Vary'] or { []string{} }
		v << additional.map(httpclient.canonical_key(it)).join(', ')
		headers['Vary'] = v
	}
	if origin == '' || !allowed || !c.is_method_allowed(r.method) {
		return
	}
	if c.allowed_origins_all {
		headers['Access-Control-Allow-Origin'] = ['*']
	} else {
		headers['Access-Control-Allow-Origin'] = r.header.custom_values('Origin')
	}
	if c.exposed_headers.len > 0 {
		headers['Access-Control-Expose-Headers'] = c.exposed_headers
	}
	if c.allow_credentials {
		headers['Access-Control-Allow-Credentials'] = ['true']
	}
}

fn (c &Cors) origin_allowed(r &web.Request) bool {
	allowed, _ := c.is_origin_allowed(r, r.header_value('Origin'))
	return allowed
}

fn (c &Cors) is_origin_allowed(r &web.Request, origin_in string) (bool, []string) {
	if func := c.allow_origin_func {
		return func(r, origin_in)
	}
	if c.allowed_origins_all {
		return true, []string{}
	}
	origin := origin_in.to_lower()
	if origin in c.allowed_origins {
		return true, []string{}
	}
	for w in c.allowed_w_origins {
		if w.matches(origin) {
			return true, []string{}
		}
	}
	return false, []string{}
}

fn (c &Cors) is_method_allowed(method string) bool {
	if c.allowed_methods.len == 0 {
		return false
	}
	if method == 'OPTIONS' {
		return true
	}
	return method in c.allowed_methods
}

// Wildcard is an allowed origin with one *.
struct Wildcard {
	prefix string
	suffix string
}

fn (w Wildcard) matches(s string) bool {
	return s.len >= w.prefix.len + w.suffix.len && s.starts_with(w.prefix) && s.ends_with(w.suffix)
}

// SortedSet is rs/cors's set of allowed headers, which accepts a list of
// header names in its order only.
struct SortedSet {
	m       map[string]int
	max_len int
}

fn new_sorted_set(elems_in []string) SortedSet {
	mut elems := elems_in.clone()
	elems.sort()
	mut m := map[string]int{}
	mut max_len := 0
	mut i := 0
	for s in elems {
		if s in m {
			continue
		}
		m[s] = i
		i++
		if s.len > max_len {
			max_len = s.len
		}
	}
	return SortedSet{
		m:       m
		max_len: max_len
	}
}

// max_ows_bytes is how many leading or trailing spaces a name may have.
const max_ows_bytes = 1
// max_empty_elements is how many empty names a list may hold.
const max_empty_elements = 16

fn (set SortedSet) accepts(values []string) bool {
	max_len := max_ows_bytes + set.max_len + max_ows_bytes + 1
	mut last_seen := -1
	mut empty := 0
	for value in values {
		mut s := value
		for {
			mut name, rest, comma := cut_at_comma(s, max_len)
			s = rest
			trimmed, ok := trim_ows(name, max_ows_bytes)
			if !ok {
				return false
			}
			name = trimmed
			if name == '' {
				empty++
				if empty > max_empty_elements {
					return false
				}
				if !comma {
					break
				}
				continue
			}
			pos := set.m[name] or { return false }
			if pos <= last_seen {
				return false
			}
			last_seen = pos
			if !comma {
				break
			}
		}
	}
	return true
}

fn cut_at_comma(s string, n int) (string, string, bool) {
	end := if s.len < n { s.len } else { n }
	if i := s[..end].index(',') {
		return s[..i], s[i + 1..], true
	}
	return s, '', false
}

fn trim_ows(s string, n int) (string, bool) {
	if s == '' {
		return s, true
	}
	right, ok := trim_right_ows(s, n)
	if !ok {
		return s, false
	}
	left, ok2 := trim_left_ows(right, n)
	if !ok2 {
		return s, false
	}
	return left, true
}

fn trim_left_ows(s_in string, n int) (string, bool) {
	mut s := s_in
	mut i := 0
	for s.len > 0 {
		if i > n {
			return s_in, false
		}
		if !(s[0] == ` ` || s[0] == `\t`) {
			break
		}
		s = s[1..]
		i++
	}
	return s, true
}

fn trim_right_ows(s_in string, n int) (string, bool) {
	mut s := s_in
	mut i := 0
	for s.len > 0 {
		if i > n {
			return s_in, false
		}
		last := s.len - 1
		if !(s[last] == ` ` || s[last] == `\t`) {
			break
		}
		s = s[..last]
		i++
	}
	return s, true
}
