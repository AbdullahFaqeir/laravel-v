module middleware

import net.urllib
import laravel.config
import laravel.foundation
import laravel.web

// TrustHosts answers a request whose Host header isn't a trusted host with
// 400 Bad Request. Without it, a forged Host header can poison the URLs
// the application makes, such as password-reset links.
//
// Hosts aren't checked in the local and testing environments.
pub struct TrustHosts {
pub:
	// hosts are the trusted host patterns: example.com is that host,
	// *.example.com any of its subdomains, and * every host. Empty, the
	// host of APP_URL and its subdomains are trusted.
	hosts []string
}

pub fn (m TrustHosts) handle(mut r web.Request, next web.Next) web.Response {
	app := foundation.app_from(r.ctx) or { return next(mut r) }
	if app.config.app.env in [config.local, config.testing] {
		return next(mut r)
	}
	host := hostname(r.host()).to_lower()
	if !m.trusts(host, app.config.app.url) {
		return web.abort_with(400, "The host `${host}` isn't trusted.")
	}
	return next(mut r)
}

fn (m TrustHosts) trusts(host string, app_url string) bool {
	if m.hosts.len == 0 {
		app := app_host(app_url).to_lower()
		return app == '*' || host == app || is_subdomain(host, app)
	}
	for p in m.hosts {
		pattern := p.to_lower()
		if pattern.starts_with('*.') {
			if is_subdomain(host, pattern[2..]) {
				return true
			}
			continue
		}
		if pattern == '*' || pattern == host {
			return true
		}
	}
	return false
}

// app_host returns the host of APP_URL, without its port.
fn app_host(app_url string) string {
	parsed := urllib.parse(app_url) or { return '' }
	return parsed.hostname()
}

// hostname returns a Host header without its port, as Go's
// Request.Hostname.
fn hostname(host string) string {
	if host.starts_with('[') {
		return host.all_after('[').all_before(']')
	}
	if host.count(':') == 1 {
		return host.all_before(':')
	}
	return host
}

fn is_subdomain(host string, parent string) bool {
	return parent != '' && host.ends_with('.' + parent) && host.len > parent.len + 1
}
