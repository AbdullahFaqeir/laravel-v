module netip

fn test_addresses_parse_and_print_as_go_does() {
	for text, want in {
		'10.0.0.5':             '10.0.0.5'
		'::1':                  '::1'
		'2001:db8::1':          '2001:db8::1'
		'2001:0db8:0:0:0:0:0:1': '2001:db8::1'
		'::':                   '::'
		'::ffff:10.0.0.5':      '::ffff:10.0.0.5'
		'fe80::1%eth0':         'fe80::1%eth0'
		'1:0:0:1:0:0:0:1':      '1:0:0:1::1'
	} {
		a := parse_addr(text) or { panic('${text} does not parse') }
		assert a.str() == want
	}
	for bad in ['', '10.0.0', '10.0.0.256', '010.0.0.1', '1::2::3', 'load-balancer', '10.0.0.5:80'] {
		if _ := parse_addr(bad) {
			assert false, bad
		}
	}
	assert addr('::ffff:10.0.0.5').unmap().str() == '10.0.0.5'
}

fn test_addresses_with_ports() {
	assert addr_port('10.0.0.5:4000').str() == '10.0.0.5'
	assert addr_port('[::1]:8000').str() == '::1'
	if _ := parse_addr_port('10.0.0.5') {
		assert false
	}
	if _ := parse_addr_port('[10.0.0.5]:80') {
		assert false
	}
}

fn test_networks_hold_their_addresses() {
	private := prefix('10.0.0.0/8')
	assert private.contains(addr('10.200.3.4'))
	assert !private.contains(addr('11.0.0.1'))
	assert !private.contains(addr('::1'))
	v6 := prefix('2001:db8::/32')
	assert v6.contains(addr('2001:db8:ffff::1'))
	assert !v6.contains(addr('2001:db9::1'))
	if _ := parse_prefix('10.0.0.0/33') {
		assert false
	}
	if _ := parse_prefix('10.0.0.0/08') {
		assert false
	}
	if _ := parse_prefix('10.0.0.0') {
		assert false
	}
	everything := prefix('0.0.0.0/0')
	assert everything.contains(addr('203.0.113.9'))
}

fn addr(s string) Addr {
	return parse_addr(s) or { panic('${s} does not parse') }
}

fn addr_port(s string) Addr {
	return parse_addr_port(s) or { panic('${s} does not parse') }
}

fn prefix(s string) Prefix {
	return parse_prefix(s) or { panic('${s} does not parse') }
}
