// Module urls generates URLs to paths and named routes.
module urls

import context
import net.urllib
import laravel.foundation

// Params are a route's parameters by name. Values that aren't route
// parameters become the query string.
pub type Params = map[string]string

fn app_of(ctx context.Context, function string) &foundation.App {
	return foundation.app_from(ctx) or {
		panic('${function}: the context does not carry an application; pass the request or a context from the application')
	}
}

// root_for is the root a context's URLs start at: the scheme and host a
// request arrived at, or else APP_URL, as the Go port's request scope.
fn root_for(ctx context.Context, app &foundation.App) string {
	return foundation.url_root(ctx) or { app.config.app.url }
}

// normalize_root lowercases a root's scheme and host and drops the
// scheme's default port, so a URL is signed and verified in one form.
fn normalize_root(root string) string {
	lower := root.trim_right('/').to_lower()
	if lower.starts_with('http://') {
		return 'http://' + lower['http://'.len..].trim_string_right(':80')
	}
	if lower.starts_with('https://') {
		return 'https://' + lower['https://'.len..].trim_string_right(':443')
	}
	return lower
}

// join puts a path on a root in the one form that a route's URL is signed
// and verified in, without a trailing slash, so the home page is the root
// alone.
fn join(root string, path string) string {
	return normalize_root(root) + path.trim_right('/')
}

// link_of is a route's URL: its path and query on the root.
fn link_of(root string, path_and_query string) string {
	path := path_and_query.all_before('?')
	if path_and_query.contains('?') {
		return join(root, path) + '?' + path_and_query.all_after('?')
	}
	return join(root, path)
}

// to returns an absolute URL for a path, using APP_URL as the root. A value
// that already has a scheme or a host, or is a fragment, is returned as is.
pub fn to(ctx context.Context, path string) string {
	if path.starts_with('#') || path.starts_with('//') || has_scheme(path) {
		return path
	}
	app := app_of(ctx, 'urls.to')
	return normalize_root(root_for(ctx, app)) + '/' + path.trim_left('/')
}

fn has_scheme(s string) bool {
	i := s.index(':') or { return false }
	if i == 0 || !s[0].is_letter() {
		return false
	}
	for ch in s[..i].bytes() {
		if !ch.is_letter() && !ch.is_digit() && ch !in [`+`, `-`, `.`] {
			return false
		}
	}
	return true
}

// has reports whether the application has a route with this name.
pub fn has(ctx context.Context, name string) bool {
	app := app_of(ctx, 'urls.has')
	if app.routes == unsafe { nil } {
		return false
	}
	lookup := app.routes
	if _ := lookup(name) {
		return true
	}
	return false
}

// route returns the URL of a named route, without a trailing slash, so
// the home page's is the root alone. In a request, URLs start at the
// scheme and host the request arrived at; elsewhere, at APP_URL. It fails when no route has the name, a
// required parameter is missing or empty, or an optional parameter is
// given after one that was left out.
pub fn route(ctx context.Context, name string, params Params) !string {
	app := app_of(ctx, 'urls.route')
	return route_link(ctx, app, name, params)
}

// route_link is a named route's URL on the context's root, or on the
// host its domain names.
fn route_link(ctx context.Context, app &foundation.App, name string, params Params) !string {
	path, host := route_parts(app, name, params)!
	mut root := root_for(ctx, app)
	if host != '' {
		root = with_host(root, host)
	}
	return link_of(root, path)
}

// route_path is route without the scheme and host.
pub fn route_path(app &foundation.App, name string, params Params) !string {
	path, _ := route_parts(app, name, params)!
	return path
}

// route_parts is a named route's path and query, and the host its domain
// names, or '' when it has none.
fn route_parts(app &foundation.App, name string, params Params) !(string, string) {
	if app.routes == unsafe { nil } {
		return error('urls: no route is named "${name}"')
	}
	lookup := app.routes
	named := lookup(name) or { return error('urls: no route is named "${name}"') }
	path, used := fill(named.uri, params) or { return error('urls: route "${name}": ${err.msg()}') }
	mut taken := used.clone()
	mut host := ''
	if named.domain != '' {
		filled, in_domain := fill_domain(named.domain, params) or {
			return error('urls: route "${name}": ${err.msg()}')
		}
		host = filled
		taken << in_domain
	}
	mut query := []string{}
	mut keys := params.keys()
	keys.sort()
	for key in keys {
		if key !in taken {
			query << urllib.query_escape(key) + '=' + urllib.query_escape(params[key])
		}
	}
	return if query.len > 0 { path + '?' + query.join('&') } else { path }, host
}

// fill_domain replaces each {parameter} label of a host pattern with its
// value, which must be one host label. It returns the names it used.
fn fill_domain(pattern string, params Params) !(string, []string) {
	mut labels := pattern.split('.')
	mut used := []string{}
	for i, label in labels {
		if !(label.starts_with('{') && label.ends_with('}')) {
			continue
		}
		name := label[1..label.len - 1]
		value := params[name] or { '' }
		if value == '' {
			return error('missing the "${name}" parameter')
		}
		if !value.bytes().all(it.is_letter() || it.is_digit() || it in [`-`, `_`]) {
			return error('the domain parameter "${name}" must be one host label, such as acme, not "${value}"')
		}
		labels[i] = value.to_lower()
		used << name
	}
	return labels.join('.'), used
}

// with_host puts host in place of a root's host, keeping its scheme and
// port.
fn with_host(root string, host string) string {
	scheme := if root.contains('://') { root.all_before('://') } else { 'http' }
	authority := root.all_after('://').all_before('/')
	mut port := ''
	if authority.starts_with('[') {
		if authority.contains(']:') {
			port = authority.all_after_last(']:')
		}
	} else if authority.contains(':') {
		port = authority.all_after_last(':')
	}
	return scheme + '://' + host + if port != '' { ':' + port } else { '' }
}

// fill replaces each parameter in a route's URI pattern with its value,
// escaped for a path. It returns the names it used.
pub fn fill(pattern string, params Params) !(string, []string) {
	mut filled := []string{}
	mut used := []string{}
	mut left_out := ''
	for segment in pattern.split('/') {
		if !(segment.starts_with('{') && segment.ends_with('}')) {
			filled << segment
			continue
		}
		mut name := segment[1..segment.len - 1]
		optional := name.ends_with('?')
		wildcard := name.ends_with('...')
		name = name.trim_right('?').trim_string_right('...').all_before(':')
		value := params[name] or { '' }
		given := value != ''
		if given {
			used << name
		}
		if !given && optional {
			if left_out == '' {
				left_out = name
			}
		} else if !given {
			return error('missing the "${name}" parameter')
		} else if left_out != '' {
			return error('"${name}" is given, but "${left_out}" before it isn\'t')
		} else if wildcard {
			filled << value.split('/').map(urllib.path_escape(it)).join('/')
		} else {
			filled << urllib.path_escape(value)
		}
	}
	path := filled.join('/')
	return if path == '' { '/' } else { path }, used
}
