module web

import laravel.netip

// Proxies are the reverse proxies trusted to give the visitor's address,
// scheme and host in X-Forwarded-* headers, as the Go port's
// web.Proxies. None are by default: every request's forwarded headers are
// removed.
pub struct Proxies {
	all      bool
	networks []netip.Prefix
}

// parse_proxies reads IP addresses and networks (10.0.0.0/8). "*" trusts
// whichever proxy calls the application, for when its load balancer's
// address isn't known.
pub fn parse_proxies(proxies ...string) !Proxies {
	mut networks := []netip.Prefix{}
	for entry in proxies {
		proxy := entry.trim_space()
		if proxy == '*' {
			return Proxies{
				all: true
			}
		}
		if network := netip.parse_prefix(proxy) {
			networks << network
		} else if address := netip.parse_addr(proxy) {
			networks << netip.Prefix{
				addr: address
				bits: address.bit_len()
			}
		} else {
			return error('web: "${proxy}" isn\'t an IP address or network, such as 10.0.0.0/8')
		}
	}
	return Proxies{
		networks: networks
	}
}

fn (p Proxies) trusts(address netip.Addr) bool {
	if p.all {
		return true
	}
	for network in p.networks {
		if network.contains(address) {
			return true
		}
	}
	return false
}

const forwarded_headers = ['Forwarded', 'X-Forwarded-For', 'X-Forwarded-Host', 'X-Forwarded-Port',
	'X-Forwarded-Prefix', 'X-Forwarded-Proto']

// apply works out the visitor's address and scheme, and the request's
// host. Forwarded headers from a peer that isn't a trusted proxy are
// removed, so nothing later can believe them by mistake. A Host that
// could mislead the URLs built from it becomes localhost.
pub fn (p Proxies) apply(mut r Request) {
	peer := peer_address(r.ip)
	if a := peer {
		r.ip = a.str()
	}
	trusted := if a := peer { p.trusts(a) } else { false }
	if !trusted {
		for name in forwarded_headers {
			r.header.delete_custom(name)
		}
	} else {
		if client := p.client(r.header.custom_values('X-Forwarded-For'), peer or { netip.Addr{} }) {
			r.ip = client.str()
		}
		scheme := first_forwarded(r, 'X-Forwarded-Proto').to_lower()
		if scheme in ['http', 'https'] {
			r.scheme = scheme
		}
		host := first_forwarded(r, 'X-Forwarded-Host')
		if is_valid_host(host) {
			r.header.set_custom('Host', host) or {}
		}
	}
	// A host such as example.com:@evil.com would pass for example.com in a
	// host check while every URL built from it pointed at evil.com. A
	// request without a Host keeps none, so its URLs start at APP_URL.
	host := r.header_value('Host')
	if host != '' && !is_valid_host(host) {
		r.header.set_custom('Host', 'localhost') or {}
	}
}

// client returns the visitor's address from the X-Forwarded-For chain:
// the last address that isn't a trusted proxy, or the first when all are.
// With "*", only the calling proxy is trusted: the addresses before it
// may be whatever the visitor sent.
fn (p Proxies) client(values []string, peer netip.Addr) ?netip.Addr {
	mut chain := []netip.Addr{}
	for value in values {
		for entry in value.split(',') {
			if address := peer_address(entry.trim_space()) {
				chain << address
			}
		}
	}
	if chain.len == 0 {
		return none
	}
	for i := chain.len - 1; i >= 0; i-- {
		proxy := if p.all { chain[i] == peer } else { p.trusts(chain[i]) }
		if !proxy {
			return chain[i]
		}
	}
	return chain[0]
}

// peer_address reads an address that may carry a port or brackets.
fn peer_address(text string) ?netip.Addr {
	if address := netip.parse_addr(text) {
		return address.unmap()
	}
	if address := netip.parse_addr_port(text) {
		return address.unmap()
	}
	mut host := text
	if text.contains(':') && !text.ends_with(']') {
		host = text.all_before_last(':')
	}
	address := netip.parse_addr(host.trim_string_left('[').trim_string_right(']'))?
	return address.unmap()
}

// first_forwarded returns a forwarded header's first value. Behind a
// chain of proxies each hop adds one, and the first is what the visitor
// used.
fn first_forwarded(r &Request, name string) string {
	return r.header_value(name).all_before(',').trim_space()
}

// is_valid_host reports whether a Host is a name or an address, with an
// optional port, and nothing else.
pub fn is_valid_host(value string) bool {
	if value == '' {
		return false
	}
	mut host := value
	mut port := ''
	if value.starts_with('[') {
		rest := value[1..]
		close := rest.index(']') or { return false }
		netip.parse_addr(rest[..close]) or { return false }
		host = ''
		port = rest[close + 1..]
	} else if colon := value.last_index(':') {
		host = value[..colon]
		port = value[colon..]
		if host == '' {
			return false
		}
	}
	for c in host {
		if !(c.is_letter() || c.is_digit() || c in [`-`, `.`, `_`]) {
			return false
		}
	}
	if port == '' {
		return true
	}
	digits := port.trim_string_left(':')
	if !port.starts_with(':') || digits.len < 1 || digits.len > 5 {
		return false
	}
	return digits.bytes().all(it >= `0` && it <= `9`)
}
