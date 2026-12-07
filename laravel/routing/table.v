module routing

import net.urllib
import os
import strings
import laravel.head
import laravel.web

struct Entry {
	method   string // '' answers every method
	segments []Segment
	route    &Route = unsafe { nil }
}

// Table holds an application's routes. compile checks them and prepares
// them for matching; dispatch answers a request.
@[heap]
pub struct Table {
pub mut:
	routes    []&Route
	fallbacks []&Route
mut:
	// any_host has the routes without a domain, and hosts those with one:
	// a domain with fewer parameters first, then in the order of first use.
	any_host Host
	hosts    []Host
	names    map[string]string // route name to URI pattern
	domains  map[string]string // route name to host pattern
	public           string            // the public directory, or '' for none
	// vendor serves packages' files that the public directory doesn't
	// have.
	vendor fn (r &web.Request) ?web.Response = unsafe { nil }
}

// Host is the routes and fallbacks of one domain.
struct Host {
	pattern string
	domain  Domain
mut:
	entries          []Entry
	fallback_entries []Entry
	prefixes         map[string]bool
}

// Domain is a host pattern: lowercase labels and {parameters}.
struct Domain {
	labels []DomainLabel
	params []string
}

struct DomainLabel {
	text  string
	param bool
}

// is_host_label reports whether s can be one label of a host name.
pub fn is_host_label(s string) bool {
	return s != '' && s.bytes().all(it.is_letter() || it.is_digit() || it in [`-`, `_`])
}

fn parse_domain(pattern string) !Domain {
	mut labels := []DomainLabel{}
	mut params := []string{}
	for text in pattern.split('.') {
		if text.starts_with('{') && text.ends_with('}') {
			name := text[1..text.len - 1]
			if !is_name(name) {
				return error('"${text}" isn\'t a domain parameter: write {name}')
			}
			labels << DomainLabel{name, true}
			params << name
			continue
		}
		if !is_host_label(text) {
			return error('the domain "${pattern}" must be host labels or {parameters}, without a scheme or a port')
		}
		labels << DomainLabel{text.to_lower(), false}
	}
	return Domain{labels, params}
}

// match reports whether a host fits the domain, with its parameters.
fn (d &Domain) match(host string) ?map[string]string {
	labels := host.to_lower().split('.')
	if labels.len != d.labels.len {
		return none
	}
	mut params := map[string]string{}
	for i, label in d.labels {
		if label.param && is_host_label(labels[i]) {
			params[label.text] = labels[i]
		} else if label.param || label.text != labels[i] {
			return none
		}
	}
	return params
}

// host returns the index of the host of a domain pattern in t.hosts, or -1
// for the routes without one, adding a host the first time.
fn (mut t Table) host_index(pattern string) !int {
	if pattern == '' {
		return -1
	}
	for i, known in t.hosts {
		if known.pattern == pattern {
			return i
		}
	}
	t.hosts << Host{
		pattern: pattern
		domain:  parse_domain(pattern)!
	}
	return t.hosts.len - 1
}

fn (mut t Table) host_at(i int) &Host {
	return if i < 0 { &t.any_host } else { &t.hosts[i] }
}

// table returns the table this router registers into.
pub fn (rt &Router) table() &Table {
	return rt.table
}

// serve_public serves files from dir when no route matches a GET request.
pub fn (mut t Table) serve_public(dir string) {
	t.public = dir
}

// serve_vendor answers a GET request that matches no route and no file of
// the public directory with serve, which serves packages' files, before
// the fallback route.
pub fn (mut t Table) serve_vendor(serve fn (r &web.Request) ?web.Response) {
	t.vendor = serve
}

// lookup returns the URI pattern of a named route.
pub fn (t &Table) lookup(name string) ?string {
	return t.names[name] or { return none }
}

// lookup_domain returns the host pattern of a named route, or '' for a
// route without a domain.
pub fn (t &Table) lookup_domain(name string) string {
	return t.domains[name] or { '' }
}

// compile checks every route and returns the problems it finds, all at
// once: a path that doesn't parse, a name used twice, a constraint or a
// redirect that names a parameter the route lacks, and routes that could
// answer the same request with neither more specific.
pub fn (mut t Table) compile() []string {
	mut problems := []string{}
	t.any_host = Host{}
	t.hosts = []Host{}
	t.names = map[string]string{}
	t.domains = map[string]string{}
	mut named := map[string]string{}
	for mut route in t.routes {
		label := route.label()
		if route.handler == unsafe { nil } {
			problems << 'routing: ${label}: the handler is nil'
			continue
		}
		paths, path_params := expand(route.uri) or {
			problems << 'routing: ${label}: ${err.msg()}'
			continue
		}
		at := t.host_index(route.scope.domain) or {
			problems << 'routing: ${label}: ${err.msg()}'
			continue
		}
		mut host := t.host_at(at)
		mut params := path_params.clone()
		mut clash := false
		for name in host.domain.params {
			if name in path_params {
				problems << 'routing: ${label}: the parameter "${name}" is in both the domain and the path'
				clash = true
			}
			params << name
		}
		if clash {
			continue
		}
		for name in placeholder_names(route.redirect_to) {
			if name !in params {
				problems << 'routing: ${label}: it redirects to "${route.redirect_to}", but the route has no "${name}" parameter'
			}
		}
		for name in route.own {
			if name !in params {
				problems << 'routing: ${label}: it restricts the parameter "${name}", but the route has no such parameter'
			}
		}
		if route.route_name != '' {
			if other := named[route.route_name] {
				problems << 'routing: the name "${route.route_name}" is used by both ${other} and ${label}'
			} else {
				named[route.route_name] = label
				t.names[route.route_name] = route.uri
				t.domains[route.route_name] = route.scope.domain
			}
		}
		methods := if route.methods.len == 0 { [''] } else { route.methods }
		for path in paths {
			for method in methods {
				host.entries << Entry{
					method:   method
					segments: path
					route:    route
				}
			}
		}
		route.pipeline = route.build()
	}
	mut reported := map[string]bool{}
	for i in -1 .. t.hosts.len {
		host := t.host_at(i)
		problems << conflicts(host.entries, mut reported)
	}
	for mut route in t.fallbacks {
		if route.handler == unsafe { nil } {
			problems << 'routing: fallback under ${route.scope.prefix}: the handler is nil'
			continue
		}
		paths, _ := expand(join(route.scope.prefix, '/')) or {
			problems << 'routing: fallback under ${route.scope.prefix}: ${err.msg()}'
			continue
		}
		at := t.host_index(route.scope.domain) or {
			problems << 'routing: fallback under ${route.scope.prefix}: ${err.msg()}'
			continue
		}
		mut host := t.host_at(at)
		key := uri_of(paths[0])
		if key in host.prefixes {
			continue // the first fallback registered for a prefix answers it
		}
		host.prefixes[key] = true
		host.fallback_entries << Entry{
			segments: paths[0]
			route:    route
		}
		route.pipeline = route.build()
	}
	// Fewer domain parameters first; a stable sort keeps the first use's
	// order among equals.
	for i in 1 .. t.hosts.len {
		mut j := i
		for j > 0 && t.hosts[j - 1].domain.params.len > t.hosts[j].domain.params.len {
			t.hosts[j - 1], t.hosts[j] = t.hosts[j], t.hosts[j - 1]
			j--
		}
	}
	return problems
}

// conflicts reports routes of one host that could answer the same request
// with neither more specific.
fn conflicts(entries []Entry, mut reported map[string]bool) []string {
	mut problems := []string{}
	for i in 0 .. entries.len {
		for j in i + 1 .. entries.len {
			a := entries[i]
			b := entries[j]
			if voidptr(a.route) == voidptr(b.route) {
				continue
			}
			rel := combine(compare_methods(a.method, b.method), compare_paths(a.segments,
				b.segments))
			if rel != .equivalent && rel != .overlaps {
				continue
			}
			pair := '${a.route.label()} + ${b.route.label()}'
			if pair in reported {
				continue
			}
			reported[pair] = true
			problems << if rel == .equivalent {
				'routing: ${a.route.label()} and ${b.route.label()} answer the same requests'
			} else {
				'routing: ${a.route.label()} and ${b.route.label()} both match some requests, and neither is more specific'
			}
		}
	}
	return problems
}

// build returns the handler that runs the route: its constraints, then its
// middleware, then its handler behind the body parser.
fn (route &Route) build() web.Handler {
	handler := route.handler
	raw := route.raw
	inner := fn [handler, raw] (mut r web.Request) web.Response {
		if !raw {
			r.parse_input() or { return web.fail(err) }
		}
		return handler(mut r)
	}
	guarded := route.constrained(route.within(web.through(inner, route.stack())))
	info := route.info()
	limits := route.scope.limits
	heads := route.scope.heads.clone()
	return fn [guarded, info, limits, heads] (mut r web.Request) web.Response {
		r.set_route(info)
		r.set_limits(r.limits().merged(limits))
		for h in heads {
			head.merge(r, h)
		}
		return guarded(mut r)
	}
}

// constrained puts the route's constraints before handler. A value that
// doesn't fit is a 404, as an unknown path is.
fn (route &Route) constrained(handler web.Handler) web.Handler {
	if route.scope.wheres.len == 0 {
		return handler
	}
	wheres := route.scope.wheres.clone()
	return fn [wheres, handler] (mut r web.Request) web.Response {
		for name, fits in wheres {
			value := r.path_value(name)
			if value != '' && !fits(value) {
				return web.abort(404)
			}
		}
		return handler(mut r)
	}
}

// largest_body returns the most bytes any route accepts in a request body,
// or 0 when a route has no limit. The server refuses bigger requests
// before they are read into memory.
pub fn (t &Table) largest_body() int {
	mut largest := if web.default_limits.body > web.default_limits.uploads {
		web.default_limits.body
	} else {
		web.default_limits.uploads
	}
	mut all := t.routes.clone()
	all << t.fallbacks
	for route in all {
		l := web.default_limits.merged(route.scope.limits)
		if l.body < 0 || l.uploads < 0 {
			return 0
		}
		if l.body > largest {
			largest = l.body
		}
		if l.uploads > largest {
			largest = l.uploads
		}
	}
	return largest
}

pub enum Outcome {
	found
	method_not_allowed
	not_found
	bad_request
}

pub struct Found {
pub:
	outcome Outcome
	route   &Route = unsafe { nil }
	params  map[string]string
	allowed []string // for a 405: the methods the path does answer, sorted
	json    bool     // for a 405: a route on this path answers errors as JSON
}

// split_path splits a request's escaped path into decoded segments.
fn split_path(raw string) ![]string {
	trimmed := raw.trim_string_left('/')
	if trimmed == '' {
		return []string{}
	}
	mut parts := []string{}
	for part in trimmed.split('/') {
		parts << urllib.path_unescape(part)!
	}
	return parts
}

// find picks the most specific route without a domain for a method and
// an escaped path. A GET route also answers HEAD.
pub fn (t &Table) find(method string, raw_path string) Found {
	parts := split_path(raw_path) or {
		return Found{
			outcome: .bad_request
		}
	}
	found := find_in(t.any_host.entries, method, parts)
	if found.outcome != .method_not_allowed {
		return found
	}
	mut allowed := found.allowed.clone()
	if 'GET' in allowed && 'HEAD' !in allowed {
		allowed << 'HEAD'
	}
	allowed.sort()
	return Found{
		outcome: .method_not_allowed
		allowed: allowed
		json:    found.json
	}
}

fn find_in(entries []Entry, method string, parts []string) Found {
	mut best := -1
	mut best_params := map[string]string{}
	mut allowed := []string{}
	mut json := false
	for i, e in entries {
		params := match_segments(e.segments, parts) or { continue }
		if e.method == '' || e.method == method || (method == 'HEAD' && e.method == 'GET') {
			if best < 0 || combine(compare_methods(e.method, entries[best].method), compare_paths(e.segments,
				entries[best].segments)) == .more_specific {
				best = i
				best_params = params.clone()
			}
		} else {
			if e.method !in allowed {
				allowed << e.method
			}
			json = json || e.route.scope.json
		}
	}
	if best >= 0 {
		return Found{
			outcome: .found
			route:   entries[best].route
			params:  best_params
		}
	}
	if allowed.len > 0 {
		return Found{
			outcome: .method_not_allowed
			allowed: allowed
			json:    json
		}
	}
	return Found{
		outcome: .not_found
	}
}

// find_fallback returns the fallback of a host whose prefix holds the
// path, the longest prefix first, and the rest of the path after the
// prefix.
fn find_fallback(entries []Entry, parts []string) ?(&Route, string) {
	mut best := -1
	for i, e in entries {
		if e.segments.len > parts.len {
			continue
		}
		_ := match_segments(e.segments, parts[..e.segments.len]) or { continue }
		if best < 0 || e.segments.len > entries[best].segments.len {
			best = i
		}
	}
	if best < 0 {
		return none
	}
	e := entries[best]
	return e.route, parts[e.segments.len..].join('/')
}

// HostMatch is a host whose domain fits a request's, with the domain's
// parameters.
struct HostMatch {
	host   &Host = unsafe { nil }
	params map[string]string
}

// dispatch answers a request: the matching route, a 405 when the path has
// routes for other methods, a file from the public directory, the
// fallback route, or a 404.
pub fn (t &Table) dispatch(mut r web.Request) web.Response {
	parts := split_path(r.raw_path) or { return web.abort(400) }
	hostname := r.hostname()
	mut hosts := []HostMatch{}
	for i in 0 .. t.hosts.len {
		if params := t.hosts[i].domain.match(hostname) {
			hosts << HostMatch{&t.hosts[i], params}
		}
	}
	hosts << HostMatch{
		host: &t.any_host
	}
	mut allowed := []string{}
	mut json := false
	for h in hosts {
		found := find_in(h.host.entries, r.method, parts)
		match found.outcome {
			.found {
				for name, value in h.params {
					r.set_path_value(name, value)
				}
				for name, value in found.params {
					r.set_path_value(name, value)
				}
				run := found.route.pipeline
				return run(mut r)
			}
			.method_not_allowed {
				for method in found.allowed {
					if method !in allowed {
						allowed << method
					}
				}
				json = json || found.json
			}
			else {}
		}
	}
	if allowed.len > 0 {
		if 'GET' in allowed && 'HEAD' !in allowed {
			allowed << 'HEAD'
		}
		allowed.sort()
		allow := allowed.join(', ')
		if r.method == 'OPTIONS' {
			return web.no_content().with_status(200).with_header('Allow', allow)
		}
		r.set_route(web.Route{
			json: json
		})
		return web.fail(web.HttpError{
			status:  405
			headers: {
				'Allow': allow
			}
		})
	}
	if res := t.file(r) {
		return res
	}
	if t.vendor != unsafe { nil } {
		if res := t.vendor(r) {
			return res
		}
	}
	for h in hosts {
		if route, rest := find_fallback(h.host.fallback_entries, parts) {
			for name, value in h.params {
				r.set_path_value(name, value)
			}
			r.set_path_value('fallback', rest)
			run := route.pipeline
			return run(mut r)
		}
	}
	return web.abort(404)
}

// file answers a GET request with a file from the public directory. A
// path that isn't clean could climb out of the directory, so it never
// matches. A directory answers with its index.html.
fn (t &Table) file(r &web.Request) ?web.Response {
	if t.public == '' || r.method !in ['GET', 'HEAD'] {
		return none
	}
	requested := r.path
	if requested == '' || requested == '/' || requested.contains('\\') || requested.contains('\0') {
		return none
	}
	for part in requested.trim('/').split('/') {
		if part == '' || part == '.' || part == '..' {
			return none
		}
	}
	mut name := os.join_path(t.public, requested.trim('/').replace('/', os.path_separator))
	if os.is_dir(name) {
		index := os.join_path(name, 'index.html')
		if !os.is_file(index) {
			return none
		}
		if !requested.ends_with('/') {
			return web.redirect(r.raw_path + '/').with_status(301)
		}
		name = index
	} else if !os.is_file(name) || requested.ends_with('/') {
		return none
	}
	return web.file(name)
}

struct Placeholder {
	start  int
	end    int // just past the closing brace
	name   string
	suffix string // '', '?' or '...'
}

// placeholders finds each {name}, {name?} and {name...} in a redirect's
// destination.
fn placeholders(to string) []Placeholder {
	mut found := []Placeholder{}
	mut i := 0
	for i < to.len {
		if to[i] != `{` {
			i++
			continue
		}
		close := to.index_after_('}', i)
		if close < 0 {
			break
		}
		mut name := to[i + 1..close]
		mut suffix := ''
		if name.ends_with('...') {
			name = name[..name.len - 3]
			suffix = '...'
		} else if name.ends_with('?') {
			name = name[..name.len - 1]
			suffix = '?'
		}
		if is_name(name) {
			found << Placeholder{
				start:  i
				end:    close + 1
				name:   name
				suffix: suffix
			}
			i = close + 1
		} else {
			i++
		}
	}
	return found
}

fn placeholder_names(to string) []string {
	return placeholders(to).map(it.name)
}

// destination fills a redirect's destination with the request's path
// values, escaped for a path.
fn destination(to string, r &web.Request) string {
	mut filled := strings.new_builder(to.len + 16)
	mut end := 0
	for p in placeholders(to) {
		mut before := to[end..p.start]
		end = p.end
		value := r.path_value(p.name)
		ends_segment := end == to.len || to[end] in [`/`, `?`, `#`]
		if value == '' && p.suffix == '?' && ends_segment {
			before = before.trim_string_right('/')
		}
		filled.write_string(before)
		if p.suffix != '...' {
			filled.write_string(urllib.path_escape(value))
			continue
		}
		// A leading slash in a wildcard came from an encoded %2F. Keeping
		// it escaped stops "/{slug...}" from becoming a redirect to
		// another host ("//evil.example").
		rest := value.trim_left('/')
		filled.write_string('%2F'.repeat(value.len - rest.len))
		if rest != '' {
			filled.write_string(rest.split('/').map(urllib.path_escape(it)).join('/'))
		}
	}
	filled.write_string(to[end..])
	location := filled.str()
	if location != '' && location[0] != `?` && location[0] != `#` {
		return location
	}
	return '/' + location
}
