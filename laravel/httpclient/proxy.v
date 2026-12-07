module httpclient

import os
import laravel.idna
import laravel.netip

// ProxyConfig is which proxies a transport sends through, a port of
// golang.org/x/net/http/httpproxy, which Go's http.ProxyFromEnvironment
// uses: http_proxy for http:// requests, https_proxy for https://, and
// no_proxy for the hosts that go direct.
pub struct ProxyConfig {
pub:
	// http_proxy is the proxy of http:// requests, such as
	// http://proxy.internal:3128; a host without a scheme is http://.
	http_proxy string
	// https_proxy is the proxy of https:// requests.
	https_proxy string
	// no_proxy lists, with commas, the hosts that go direct: a domain and
	// its subdomains (example.com), only the subdomains (.example.com or
	// *.example.com), an IP, a network (10.0.0.0/8), each with an
	// optional :port, or * for every host.
	no_proxy string
	// cgi refuses http_proxy, which a CGI program's HTTP_PROXY header can
	// set: see golang.org/s/cgihttpproxy.
	cgi bool
}

// proxy_config_from_environment reads http_proxy or HTTP_PROXY,
// https_proxy or HTTPS_PROXY, and no_proxy or NO_PROXY, the lower case
// first, and is CGI when REQUEST_METHOD is set.
pub fn proxy_config_from_environment() ProxyConfig {
	return ProxyConfig{
		http_proxy:  env_any('http_proxy', 'HTTP_PROXY')
		https_proxy: env_any('https_proxy', 'HTTPS_PROXY')
		no_proxy:    env_any('no_proxy', 'NO_PROXY')
		cgi:         os.getenv('REQUEST_METHOD') != ''
	}
}

fn env_any(names ...string) string {
	for name in names {
		value := os.getenv(name)
		if value != '' {
			return value
		}
	}
	return ''
}

// ProxyMatcher is one entry of no_proxy.
struct ProxyMatcher {
	all        bool
	prefix     ?netip.Prefix
	ip         ?netip.Addr
	host       string // a domain, with a leading dot
	port       string
	match_host bool // the domain itself matches too, not only its subdomains
}

// Proxies decides the proxy of each request, from a ProxyConfig.
pub struct Proxies {
	config      ProxyConfig
	http_proxy  string
	https_proxy string
	ip_matchers []ProxyMatcher
	domains     []ProxyMatcher
}

// proxies reads the configuration once, for proxy_for.
pub fn (cfg ProxyConfig) proxies() Proxies {
	mut ip_matchers := []ProxyMatcher{}
	mut domains := []ProxyMatcher{}
	for entry in cfg.no_proxy.split(',') {
		p := entry.trim_space().to_lower()
		if p == '' {
			continue
		}
		if p == '*' {
			ip_matchers = [ProxyMatcher{
				all: true
			}]
			domains = [ProxyMatcher{
				all: true
			}]
			break
		}
		if p.contains('/') {
			if prefix := parse_cidr(p) {
				ip_matchers << ProxyMatcher{
					prefix: prefix
				}
				continue
			}
		}
		mut phost := p
		mut pport := ''
		if host, port := split_host_port(p) {
			if host == '' {
				continue
			}
			phost = host
			pport = port
		}
		if !phost.contains('%') {
			if ip := netip.parse_addr(phost) {
				ip_matchers << ProxyMatcher{
					ip:   ip.unmap()
					port: pport
				}
				continue
			}
		}
		if phost == '' {
			continue
		}
		if phost.starts_with('*.') {
			phost = phost[1..]
		}
		mut match_host := false
		if phost[0] != `.` {
			match_host = true
			phost = '.' + phost
		}
		if ascii := idna_ascii(phost) {
			phost = ascii
		}
		domains << ProxyMatcher{
			host:       phost
			port:       pport
			match_host: match_host
		}
	}
	return Proxies{
		config:      cfg
		http_proxy:  parse_proxy(cfg.http_proxy)
		https_proxy: parse_proxy(cfg.https_proxy)
		ip_matchers: ip_matchers
		domains:     domains
	}
}

// proxy_for returns the proxy of a request's URL, or '' to go direct.
pub fn (p Proxies) proxy_for(url string) !string {
	target := parse_target(url) or { return '' }
	mut proxy := ''
	if target.scheme == 'https' {
		proxy = p.https_proxy
	} else if target.scheme == 'http' {
		proxy = p.http_proxy
		if proxy != '' && p.config.cgi {
			return error('refusing to use HTTP_PROXY value in CGI environment; see golang.org/s/cgihttpproxy')
		}
	}
	if proxy == '' {
		return ''
	}
	mut host := urllib_unescape(target.hostname)
	if ascii := idna_ascii(host) {
		host = ascii
	}
	if !p.use_proxy(join_host_port(host, target.port.str())) {
		return ''
	}
	return proxy
}

// use_proxy reports whether a host:port goes through the proxy.
fn (p Proxies) use_proxy(addr string) bool {
	if addr == '' {
		return true
	}
	host, port := split_host_port(addr) or { return false }
	if host == 'localhost' {
		return false
	}
	mut ip := ?netip.Addr(none)
	if parsed := netip.parse_addr(host) {
		if is_loopback(parsed) {
			return false
		}
		ip = parsed
	}
	lowered := host.trim_space().to_lower()
	if found := ip {
		for m in p.ip_matchers {
			if m.matches(lowered, port, found) {
				return false
			}
		}
	}
	for m in p.domains {
		if m.matches(lowered, port, ip) {
			return false
		}
	}
	return true
}

fn (m ProxyMatcher) matches(host string, port string, ip ?netip.Addr) bool {
	if m.all {
		return true
	}
	if prefix := m.prefix {
		found := ip or { return false }
		return prefix.contains(without_zone(found).unmap())
	}
	if want := m.ip {
		found := ip or { return false }
		if without_zone(found).unmap() == want {
			return m.port == '' || m.port == port
		}
		return false
	}
	if _ := ip {
		return false
	}
	if host.ends_with(m.host) || (m.match_host && host == m.host[1..]) {
		return m.port == '' || m.port == port
	}
	return false
}

// without_zone is an address as Go's net.IP holds it, without its zone.
fn without_zone(a netip.Addr) netip.Addr {
	return netip.Addr{
		bytes: a.bytes
		is4:   a.is4
	}
}

fn is_loopback(a netip.Addr) bool {
	u := without_zone(a).unmap()
	if u.is4 {
		return u.bytes[12] == 127
	}
	for i in 0 .. 15 {
		if u.bytes[i] != 0 {
			return false
		}
	}
	return u.bytes[15] == 1
}

// parse_cidr reads a network as Go's net.ParseCIDR does, without a zone.
fn parse_cidr(s string) ?netip.Prefix {
	if s.contains('%') {
		return none
	}
	return netip.parse_prefix(s)
}

// parse_proxy reads a proxy's address: a URL with a scheme and a host, or
// else a host that is http://. One that doesn't read is no proxy.
fn parse_proxy(proxy string) string {
	if proxy == '' {
		return ''
	}
	if i := proxy.index('://') {
		scheme := proxy[..i]
		rest := proxy[i + 3..]
		if scheme != '' && is_scheme(scheme) && rest != '' && rest[0] !in [`/`, `?`, `#`] {
			return scheme.to_lower() + '://' + rest
		}
	}
	return 'http://' + proxy
}

fn is_scheme(s string) bool {
	if s == '' || !s[0].is_letter() {
		return false
	}
	return s.bytes().all(it.is_letter() || it.is_digit() || it in [`+`, `-`, `.`])
}

fn idna_ascii(s string) ?string {
	if s.bytes().all(it < 0x80) {
		return s
	}
	return idna.x_lookup.to_ascii(s) or { return none }
}

// split_host_port splits host:port as Go's net.SplitHostPort does.
fn split_host_port(s string) ?(string, string) {
	if s.starts_with('[') {
		close := s.index(']') or { return none }
		if close + 1 >= s.len || s[close + 1] != `:` {
			return none
		}
		return s[1..close], s[close + 2..]
	}
	colon := s.last_index(':') or { return none }
	if s[..colon].contains(':') {
		return none
	}
	return s[..colon], s[colon + 1..]
}

// join_host_port is Go's net.JoinHostPort.
fn join_host_port(host string, port string) string {
	if host.contains(':') {
		return '[${host}]:${port}'
	}
	return '${host}:${port}'
}

fn netip_parse(s string) ?netip.Addr {
	return netip.parse_addr(s)
}
