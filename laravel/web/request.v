// Module web holds the request and response types that handlers and
// middleware work with.
module web

import context
import net.http
import net.urllib
import time
import strconv
import laravel.cookie
import laravel.foundation
import laravel.session
import laravel.pagination
import laravel.urls
import laravel.validation

// Route describes the route that matched a request.
pub struct Route {
pub:
	name string
	// domain is the route's host pattern, such as {account}.example.com,
	// or '' when it answers every host.
	domain     string
	uri        string
	methods    []string
	middleware []string // the route's middleware, outermost first
	json       bool     // the route always answers errors as JSON
	// fields are the columns that route parameters name after a colon, as
	// /posts/{post:slug} maps post to slug, for finding models.
	fields map[string]string
	// handler describes the handler, as route:list shows it: view,
	// redirect to /there, inertia Pricing, or Closure for a function.
	handler string
}

// no_limit removes a limit, for a route that reads a large body itself.
pub const no_limit = -1

// Limits bound what one request may send. Going over one is a 413.
pub struct Limits {
pub mut:
	body    int // bytes of a JSON, form or other body; 2 MiB by default
	uploads int // bytes of a multipart body, with its files; 16 MiB by default
	fields  int // fields in a JSON body, form or query string; 1000 by default
	files   int // files in a multipart body; 20 by default
}

pub const default_limits = Limits{
	body:    2 << 20
	uploads: 16 << 20
	fields:  1000
	files:   20
}

// merged returns l with each limit that changes set from changes; a field
// left at zero keeps the limit it had.
pub fn (l Limits) merged(changes Limits) Limits {
	return Limits{
		body:    if changes.body != 0 { changes.body } else { l.body }
		uploads: if changes.uploads != 0 { changes.uploads } else { l.uploads }
		fields:  if changes.fields != 0 { changes.fields } else { l.fields }
		files:   if changes.files != 0 { changes.files } else { l.files }
	}
}

// Request is one HTTP request. It is also a context.Context, so you may
// pass it wherever a function takes a context: `services.from(r)`.
@[heap]
pub struct Request {
pub mut:
	ctx      context.Context = context.background()
	id       string
	method   string
	path     string // the decoded path, such as /café
	raw_path string // the path as the client sent it, such as /caf%C3%A9
	raw_query string // the query string as the client sent it, without the ?
	scheme   string = 'http'
	// context_changes change the request's context once the kernel has
	// made it, as a test client's acting_as does.
	context_changes []fn (context.Context) context.Context
	query    urllib.Values
	header   http.Header
	body     string
	ip       string
	// captured records the errors the request reports, for a test client.
	captured &Captured = unsafe { nil }
mut:
	params     map[string]string
	route_info Route
	max        Limits = default_limits
	parsed     bool
	input      Input
	cleanups   []fn ()
	finished   bool
	bag        string
	// The incoming cookies, once read, and the ones a test client sent
	// unencrypted.
	cookie_list   []cookie.Cookie
	cookies_read  bool
	plain_cookies []string
	sess          &session.Session = unsafe { nil }
	rendered      ?RenderedView
}

// new_request builds a request for a method and a target such as `/a?b=1`.
pub fn new_request(method string, target string) Request {
	raw := target.all_before('?').all_before('#')
	query := if target.contains('?') {
		urllib.parse_query(target.all_after('?').all_before('#')) or { urllib.new_values() }
	} else {
		urllib.new_values()
	}
	return Request{
		method:    method.to_upper()
		raw_path:  raw
		raw_query: if target.contains('?') { target.all_after('?').all_before('#') } else { '' }
		path:      urllib.path_unescape(raw) or { raw }
		query:     query
	}
}

// The four methods below make a request a context.Context.

pub fn (r &Request) deadline() ?time.Time {
	return r.ctx.deadline()
}

pub fn (r &Request) value(key context.Key) ?context.Any {
	return r.ctx.value(key)
}

pub fn (mut r Request) done() chan int {
	return r.ctx.done()
}

pub fn (mut r Request) err() IError {
	return r.ctx.err()
}

// with_value attaches a value to the request, for the handler and the
// middleware after this one to read with value.
pub fn (mut r Request) with_value(key string, value context.Any) {
	r.ctx = context.with_value(r.ctx, key, value)
}

// path_value returns a route parameter, or '' when the route has none by
// that name or the request left an optional one out.
pub fn (r &Request) path_value(name string) string {
	return r.params[name] or { '' }
}

// path_int reads a route parameter as a whole number. Anything else fails
// with a 404, as a path like /users/taylor names no user.
pub fn (r &Request) path_int(name string) !i64 {
	s := r.params[name] or { '' }
	digits := if s.starts_with('-') { s[1..] } else { s }
	if digits == '' || digits.len > 18 || !digits.bytes().all(it.is_digit()) {
		return HttpError{
			status: 404
		}
	}
	return s.i64()
}

pub fn (mut r Request) set_path_value(name string, value string) {
	r.params[name] = value
}

pub fn (mut r Request) set_path_values(values map[string]string) {
	r.params = values.clone()
}

// route returns the route that matched the request.
pub fn (r &Request) route() Route {
	return r.route_info
}

// route_field returns the column a route parameter names after a colon,
// slug for {post:slug}, or '' when it names none.
pub fn (r &Request) route_field(param string) string {
	return r.route_info.fields[param] or { '' }
}

pub fn (mut r Request) set_route(route Route) {
	r.route_info = route
}

// limits returns the request's limits: the defaults, or its route's.
pub fn (r &Request) limits() Limits {
	return r.max
}

pub fn (mut r Request) set_limits(limits Limits) {
	r.max = limits
}

// host returns the Host header, such as example.com or localhost:8000.
pub fn (r &Request) host() string {
	return r.header_value('Host')
}

// root returns the scheme and host the request was sent to, such as
// https://example.com. Without a Host header, it is APP_URL.
pub fn (r &Request) root() string {
	host := r.host()
	if host == '' {
		if app := foundation.app_from(r.ctx) {
			return app.config.app.url.trim_right('/')
		}
		return 'http://localhost'
	}
	return '${r.scheme}://${host}'
}

// url returns the request's URL without its query string, such as
// http://example.com/posts.
pub fn (r &Request) url() string {
	return r.with_query('')
}

// full_url returns the request's URL with its query string, such as
// http://example.com/?q=shoes, as the Go port's FullURL does.
pub fn (r &Request) full_url() string {
	return r.with_query(r.raw_query)
}

// full_url_with_query returns the request's URL with values merged into
// its query string. Setting a key such as tags also replaces its bracketed
// keys, such as tags[] and tags[0]:
//
//	r.full_url_with_query({'page': ['2']})
pub fn (r &Request) full_url_with_query(values map[string][]string) string {
	mut query := without_params(r.query.to_map(), values.keys())
	for key, list in values {
		query[key] = list.clone()
	}
	return r.with_query(encode_query(query))
}

// full_url_without_query returns the request's URL with each parameter in
// keys left out, with its bracketed keys, such as tags[] for tags.
pub fn (r &Request) full_url_without_query(keys ...string) string {
	return r.with_query(encode_query(without_params(r.query.to_map(), keys)))
}

// without_params leaves the parameters named names out of query, with
// their bracketed keys.
fn without_params(query map[string][]string, names []string) map[string][]string {
	mut out := map[string][]string{}
	for key, values in query {
		if names.any(key == it || key.starts_with(it + '[')) {
			continue
		}
		out[key] = values
	}
	return out
}

// encode_query writes a query string as Go's url.Values.Encode does: the
// keys sorted, and each value escaped.
fn encode_query(query map[string][]string) string {
	mut keys := query.keys()
	keys.sort()
	mut parts := []string{}
	for key in keys {
		for value in query[key] {
			parts << '${urllib.query_escape(key)}=${urllib.query_escape(value)}'
		}
	}
	return parts.join('&')
}

fn (r &Request) with_query(query string) string {
	link := r.root() + r.raw_path
	return if query != '' { link + '?' + query } else { link }
}

// hostname returns the request's host without its port, such as
// example.com for example.com:8000.
pub fn (r &Request) hostname() string {
	return hostname(r.host())
}

// hostname returns a host without its port. A host that doesn't parse is
// returned as it is.
fn hostname(host string) string {
	// A name or IPv4 address with an optional port needs no parsing, which
	// covers nearly every request.
	name := host.all_before(':')
	port := if host.contains(':') { host.all_after(':') } else { '' }
	if name.bytes().all(it.is_letter() || it.is_digit() || it == `.` || it == `-`)
		&& port.trim('0123456789') == '' {
		return name
	}
	if u := urllib.parse('//' + host) {
		return u.hostname()
	}
	return host
}

// peek_body returns up to the first n bytes of the body, which stays as it
// is for the handler to read.
pub fn (r &Request) peek_body(n int) []u8 {
	if n <= 0 || r.body == '' {
		return []u8{}
	}
	return r.body[..if n < r.body.len { n } else { r.body.len }].bytes()
}

// has_valid_signature reports whether the request's URL carries a valid
// signature, from urls.signed_route or temporary_signed_route, that hasn't
// expired.
pub fn (r &Request) has_valid_signature() bool {
	urls.verify(r, r.raw_path, r.raw_query) or { return false }
	return true
}

// page reads the page a request asks for: its number from the `page`
// query parameter, or its cursor from the `cursor` parameter, for a
// query's paginate or cursor_paginate:
// db.table('users').order_by('id').paginate[User](r, r.page(15)).
// A missing or invalid number is page 1, and a missing or invalid cursor
// reads the first page.
pub fn (r &Request) page(size int) pagination.Page {
	return r.page_from('page', 'cursor', '', size)
}

// page_named is page with a query parameter of your choosing, which
// carries the page number or the cursor, for two paginated lists on one
// page.
pub fn (r &Request) page_named(name string, size int) pagination.Page {
	return r.page_from(name, name, name, size)
}

fn (r &Request) page_from(number_param string, cursor_param string, name string, size int) pagination.Page {
	number := strconv.atoi(r.query_value(number_param)) or { 0 }
	return pagination.Page{
		number: if number < 1 { 1 } else { number }
		size:   size
		cursor: pagination.parse_cursor(r.query_value(cursor_param)) or { pagination.Cursor{} }
		name:   name
		url:    r.full_url()
	}
}

// route_is reports whether the matched route's name fits a pattern, where
// `*` stands for any text: r.route_is('admin.*').
pub fn (r &Request) route_is(patterns ...string) bool {
	return r.route_info.name != '' && matches_any(patterns, r.route_info.name)
}

// path_is reports whether the request's path fits a pattern, where `*`
// stands for any text, slashes included: r.path_is('admin/*').
pub fn (r &Request) path_is(patterns ...string) bool {
	return matches_any(patterns, r.path.trim('/'))
}

fn matches_any(patterns []string, text string) bool {
	for p in patterns {
		if wildcard_match(p.trim('/'), text) {
			return true
		}
	}
	return false
}

// wildcard_match reports whether text fits pattern, where each * stands for
// any text. Each piece between stars matches where it first appears.
fn wildcard_match(pattern string, text string) bool {
	if !pattern.contains('*') {
		return pattern == text
	}
	pieces := pattern.split('*')
	if !text.starts_with(pieces[0]) {
		return false
	}
	mut rest := text[pieces[0].len..]
	for i := 1; i < pieces.len - 1; i++ {
		at := rest.index(pieces[i]) or { return false }
		rest = rest[at + pieces[i].len..]
	}
	return rest.ends_with(pieces[pieces.len - 1])
}

pub fn (r &Request) header_value(name string) string {
	return r.header.get_custom(name) or { '' }
}

pub fn (r &Request) query_value(name string) string {
	return r.query.get(name) or { '' }
}

// has_query reports whether the query string names the key, even with no
// value: /posts?draft has draft.
pub fn (r &Request) has_query(name string) bool {
	r.query.get(name) or { return false }
	return true
}

fn media_type(value string) string {
	return value.all_before(';').trim_space().to_lower()
}

fn is_json_type(content_type string) bool {
	mt := media_type(content_type)
	return mt == 'application/json' || mt.ends_with('+json')
}

// content_type returns the body's media type in lower case, without its
// parameters: `application/json`.
pub fn (r &Request) content_type() string {
	return media_type(r.header_value('Content-Type'))
}

// is_json reports whether the request's body is JSON.
pub fn (r &Request) is_json() bool {
	return is_json_type(r.header_value('Content-Type'))
}

pub fn (r &Request) is_ajax() bool {
	return r.header_value('X-Requested-With') == 'XMLHttpRequest'
}

struct Preference {
	media   string
	quality int
}

// accepted returns the media types in the Accept header, most preferred first.
pub fn (r &Request) accepted() []string {
	mut prefs := []Preference{}
	for value in r.header.custom_values('Accept') {
		for entry in value.split(',') {
			media := media_type(entry)
			if media == '' {
				continue
			}
			mut quality := 1000
			for param in entry.split(';')[1..] {
				p := param.trim_space().to_lower()
				if p.starts_with('q=') {
					quality = int(p[2..].f64() * 1000)
				}
			}
			if quality > 0 {
				prefs << Preference{media, quality}
			}
		}
	}
	// a stable sort keeps the header's order among equal qualities
	for i := 1; i < prefs.len; i++ {
		for j := i; j > 0 && prefs[j].quality > prefs[j - 1].quality; j-- {
			prefs[j], prefs[j - 1] = prefs[j - 1], prefs[j]
		}
	}
	return prefs.map(it.media)
}

// accepts reports whether the Accept header allows any of content_types.
// A request without one accepts everything.
pub fn (r &Request) accepts(content_types ...string) bool {
	accepted := r.accepted()
	return accepted.len == 0
		|| accepted.any(fn [content_types] (accept string) bool {
		return content_types.any(accept_matches(accept, it))
	})
}

// prefers returns the type of content_types the Accept header prefers
// most, or '' when it allows none. Without an Accept header, it is the
// first.
pub fn (r &Request) prefers(content_types ...string) string {
	accepted := r.accepted()
	if accepted.len == 0 {
		return content_types[0] or { '' }
	}
	for accept in accepted {
		for content_type in content_types {
			if accept_matches(accept, content_type) || accept_matches(content_type, accept) {
				return content_type
			}
		}
	}
	return ''
}

fn accept_matches(accept string, content_type string) bool {
	if accept in ['*/*', '*'] || accept == content_type {
		return true
	}
	accept_type, accept_subtype := accept.all_before('/'), if accept.contains('/') {
		accept.all_after('/')
	} else {
		''
	}
	main, subtype := content_type.all_before('/'), if content_type.contains('/') {
		content_type.all_after('/')
	} else {
		''
	}
	if accept_type != main {
		return false
	}
	// application/json accepts application/problem+json.
	return accept_subtype == '*' || subtype.ends_with('+' + accept_subtype)
}

// wants_json reports whether JSON is the client's most preferred type.
pub fn (r &Request) wants_json() bool {
	accepted := r.accepted()
	return accepted.len > 0 && is_json_type(accepted[0])
}

fn (r &Request) accepts_anything() bool {
	accepted := r.accepted()
	return accepted.len == 0 || accepted[0] == '*/*' || accepted[0] == '*'
}

// expects_json reports whether errors should be JSON: the route forces
// JSON, the client prefers it, or an AJAX request accepts anything.
pub fn (r &Request) expects_json() bool {
	return r.route_info.json || r.wants_json() || (r.is_ajax() && r.accepts_anything())
}

pub fn (r &Request) bearer_token() string {
	auth := r.header_value('Authorization')
	if auth.len > 7 && auth[..7].to_lower() == 'bearer ' {
		return auth[7..].trim_space()
	}
	return ''
}

// form returns the body's top-level fields as text: text as sent, numbers
// as JSON wrote them, and true or false. A body that can't be parsed has
// none.
pub fn (mut r Request) form() map[string]string {
	data := r.data()
	mut out := map[string]string{}
	for key, value in data {
		if text := r.scalar_text(key, value) {
			out[key] = text
		}
	}
	return out
}

fn (r &Request) scalar_text(key string, value validation.Value) ?string {
	return match value {
		string { value }
		bool { if value { 'true' } else { 'false' } }
		i64 { value.str() }
		u64 { value.str() }
		f64 { r.input.number_text['/' + key.replace('~', '~0').replace('/', '~1')] or {
				validation.format_json_float(value, 64)
			} }
		else { none }
	}
}

// fields returns the body's top-level fields as they were sent: a form's
// as strings, and JSON's as their JSON types, so a handler can tell a
// field that's missing from one of another type. A body that can't be
// parsed has none.
pub fn (mut r Request) fields() map[string]validation.Value {
	return r.data()
}

// input reads a top-level field from the body, then from the query string.
pub fn (mut r Request) input(name string) string {
	form := r.form()
	if v := form[name] {
		return v
	}
	return r.query_value(name)
}
