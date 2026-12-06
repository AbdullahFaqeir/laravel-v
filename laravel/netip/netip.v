// Module netip reads IP addresses and networks as Go's net/netip does,
// for the proxies an application trusts: netip.parse_addr('10.0.0.5'),
// netip.parse_prefix('10.0.0.0/8').
module netip

// Addr is an IPv4 or IPv6 address. An IPv4 address keeps its four bytes
// at the end of bytes.
pub struct Addr {
pub:
	bytes []u8 // 16 bytes
	is4   bool
	zone  string
}

// Prefix is a network: an address and the number of its leading bits
// that every address of the network shares.
pub struct Prefix {
pub:
	addr Addr
	bits int
}

// parse_addr reads an address as Go's netip.ParseAddr does: four decimal
// fields without leading zeros, or IPv6, with an optional zone.
pub fn parse_addr(s string) ?Addr {
	for c in s {
		match c {
			`.` {
				fields := parse_ipv4(s)?
				mut b := []u8{len: 16}
				b[10] = 0xff
				b[11] = 0xff
				for i in 0 .. 4 {
					b[12 + i] = fields[i]
				}
				return Addr{
					bytes: b
					is4:   true
				}
			}
			`:` {
				return parse_ipv6(s)
			}
			`%` {
				return none
			}
			else {}
		}
	}
	return none
}

// parse_addr_port reads an address with a port, such as 10.0.0.5:4000 or
// [::1]:8000.
pub fn parse_addr_port(s string) ?Addr {
	i := s.last_index(':') or { return none }
	host := s[..i]
	port := s[i + 1..]
	if port == '' || port.len > 5 || !port.bytes().all(it >= `0` && it <= `9`) || port.int() > 65535 {
		return none
	}
	if host.starts_with('[') && host.ends_with(']') {
		a := parse_addr(host[1..host.len - 1])?
		return if a.is4 { none } else { a }
	}
	a := parse_addr(host)?
	return if a.is4 { a } else { none }
}

// parse_prefix reads a network such as 10.0.0.0/8 or 2001:db8::/32.
pub fn parse_prefix(s string) ?Prefix {
	i := s.last_index('/') or { return none }
	addr := parse_addr(s[..i])?
	if addr.zone != '' {
		return none
	}
	text := s[i + 1..]
	if text == '' || text.len > 3 || !text.bytes().all(it >= `0` && it <= `9`)
		|| (text.len > 1 && text[0] == `0`) {
		return none
	}
	bits := text.int()
	if bits > addr.bit_len() {
		return none
	}
	return Prefix{
		addr: addr
		bits: bits
	}
}

// bit_len is 32 for an IPv4 address and 128 for IPv6.
pub fn (a Addr) bit_len() int {
	return if a.is4 { 32 } else { 128 }
}

// unmap returns an IPv4-mapped IPv6 address (::ffff:10.0.0.5) as IPv4.
pub fn (a Addr) unmap() Addr {
	if a.is4 || a.zone != '' {
		return a
	}
	for i in 0 .. 10 {
		if a.bytes[i] != 0 {
			return a
		}
	}
	if a.bytes[10] != 0xff || a.bytes[11] != 0xff {
		return a
	}
	return Addr{
		bytes: a.bytes.clone()
		is4:   true
	}
}

// == compares two addresses.
pub fn (a Addr) == (b Addr) bool {
	return a.is4 == b.is4 && a.zone == b.zone && a.bytes == b.bytes
}

// contains reports whether a network holds an address, of the same
// family and without a zone.
pub fn (p Prefix) contains(a Addr) bool {
	if a.is4 != p.addr.is4 || a.zone != '' {
		return false
	}
	start := if a.is4 { 96 } else { 0 }
	for bit in 0 .. p.bits {
		at := start + bit
		mask := u8(0x80) >> u8(at % 8)
		if (a.bytes[at / 8] & mask) != (p.addr.bytes[at / 8] & mask) {
			return false
		}
	}
	return true
}

// str writes an address as Go's netip.Addr.String does.
pub fn (a Addr) str() string {
	if a.is4 {
		return '${a.bytes[12]}.${a.bytes[13]}.${a.bytes[14]}.${a.bytes[15]}'
	}
	mut groups := []int{len: 8}
	for i in 0 .. 8 {
		groups[i] = int(u16(a.bytes[2 * i]) << 8 | u16(a.bytes[2 * i + 1]))
	}
	// The longest run of two or more zero groups becomes ::.
	mut best_start, mut best_len := -1, 0
	mut i := 0
	for i < 8 {
		if groups[i] != 0 {
			i++
			continue
		}
		mut j := i
		for j < 8 && groups[j] == 0 {
			j++
		}
		if j - i > best_len && j - i >= 2 {
			best_start, best_len = i, j - i
		}
		i = j
	}
	mut out := ''
	if best_start >= 0 && best_start == 0 && best_len == 8 {
		out = '::'
	} else {
		for k := 0; k < 8; k++ {
			if k == best_start {
				out += '::'
				k += best_len - 1
				continue
			}
			if k > 0 && !out.ends_with(':') {
				out += ':'
			}
			out += '${groups[k]:x}'
		}
	}
	// An IPv4-mapped address keeps its dotted form.
	if best_start == 0 && best_len == 5 && groups[5] == 0xffff {
		out = '::ffff:${a.bytes[12]}.${a.bytes[13]}.${a.bytes[14]}.${a.bytes[15]}'
	}
	return if a.zone != '' { out + '%' + a.zone } else { out }
}

fn parse_ipv4(s string) ?[]u8 {
	mut fields := []u8{len: 4}
	mut val := 0
	mut pos := 0
	mut dig_len := 0
	for i in 0 .. s.len {
		c := s[i]
		if c >= `0` && c <= `9` {
			if dig_len == 1 && val == 0 {
				return none
			}
			val = val * 10 + int(c - `0`)
			dig_len++
			if val > 255 {
				return none
			}
		} else if c == `.` {
			if i == 0 || i == s.len - 1 || s[i - 1] == `.` {
				return none
			}
			if pos == 3 {
				return none
			}
			fields[pos] = u8(val)
			pos++
			val = 0
			dig_len = 0
		} else {
			return none
		}
	}
	if pos < 3 {
		return none
	}
	fields[3] = u8(val)
	return fields
}

fn is_hex(c u8) bool {
	return (c >= `0` && c <= `9`) || (c >= `a` && c <= `f`) || (c >= `A` && c <= `F`)
}

fn hex_value(c u8) u8 {
	return if c >= `0` && c <= `9` {
		c - `0`
	} else if c >= `a` && c <= `f` {
		c - `a` + 10
	} else {
		c - `A` + 10
	}
}

// parse_ipv6 follows Go's netip.parseIPv6.
fn parse_ipv6(input string) ?Addr {
	mut s := input
	mut zone := ''
	if i := s.index('%') {
		zone = s[i + 1..]
		s = s[..i]
		if zone == '' {
			return none
		}
	}
	mut ip := []u8{len: 16}
	mut ellipsis := -1
	if s.len >= 2 && s[0] == `:` && s[1] == `:` {
		ellipsis = 0
		s = s[2..]
		if s.len == 0 {
			return Addr{
				bytes: ip
				zone:  zone
			}
		}
	}
	mut i := 0
	for i < 16 {
		mut off := 0
		mut acc := u32(0)
		for off < s.len {
			c := s[off]
			if !is_hex(c) {
				break
			}
			acc = (acc << 4) + u32(hex_value(c))
			if off > 3 || acc > 0xFFFF {
				return none
			}
			off++
		}
		if off == 0 {
			return none
		}
		if off < s.len && s[off] == `.` {
			if ellipsis < 0 && i != 12 {
				return none
			}
			if i + 4 > 16 {
				return none
			}
			fields := parse_ipv4(s)?
			for k in 0 .. 4 {
				ip[i + k] = fields[k]
			}
			s = ''
			i += 4
			break
		}
		ip[i] = u8(acc >> 8)
		ip[i + 1] = u8(acc)
		i += 2
		s = s[off..]
		if s.len == 0 {
			break
		}
		if s[0] != `:` || s.len == 1 {
			return none
		}
		s = s[1..]
		if s[0] == `:` {
			if ellipsis >= 0 {
				return none
			}
			ellipsis = i
			s = s[1..]
			if s.len == 0 {
				break
			}
		}
	}
	if s.len != 0 {
		return none
	}
	if i < 16 {
		if ellipsis < 0 {
			return none
		}
		n := 16 - i
		for j := i - 1; j >= ellipsis; j-- {
			ip[j + n] = ip[j]
		}
		for j := ellipsis + n - 1; j >= ellipsis; j-- {
			ip[j] = 0
		}
	} else if ellipsis >= 0 {
		return none
	}
	return Addr{
		bytes: ip
		zone:  zone
	}
}
