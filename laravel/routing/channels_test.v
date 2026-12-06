module routing

import laravel.broadcast
import laravel.web

fn test_a_registered_channel_pattern_must_be_valid() {
	for pattern in ['orders.{order', 'orders.{}', 'orders.{a}.{a}', 'orders 42', 'orders.{order}}'] {
		if _ := check_pattern(pattern) {
			assert false, 'the pattern ${pattern} is valid'
		}
	}
	for pattern in ['orders.{order}', 'teams.{team}.rooms.{room}', 'billing.invoices.{invoice}'] {
		check_pattern(pattern) or { assert false, err.msg() }
	}
}

fn test_a_channel_matches_the_first_pattern_of_its_kind_with_as_many_segments() {
	mut c := new_channels()
	c.private_request('orders.{order}', fn (mut _ web.Request) !bool {
		return true
	})
	c.presence_request('orders.{order}', fn (mut _ web.Request) !broadcast.Member {
		return broadcast.Member{}
	})
	route, captures := c.matching(broadcast.private('orders.42')) or { panic('no match') }
	assert route.kind == .private
	assert captures == {
		'order': '42'
	}
	if _, _ := c.matching(broadcast.private('orders.42.items')) {
		assert false, 'a channel with more segments matched'
	}
	if _, _ := c.matching(broadcast.private('orders.')) {
		assert false, 'an empty parameter matched'
	}
	if _, _ := c.matching(broadcast.private('invoices.42')) {
		assert false, 'a channel matched no pattern'
	}
}
