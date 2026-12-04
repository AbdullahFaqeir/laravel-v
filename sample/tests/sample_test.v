module main

import billing
import bootstrap
import laravel
import laravel.laraveltest

fn options(env map[string]string) laravel.Options {
	return laravel.Options{
		...bootstrap.options()
		env: env
	}
}

struct FakeGeocoder {}

fn (f FakeGeocoder) locate(address string) string {
	return 'fake: ${address}'
}

fn test_the_package_and_the_application_share_the_container() {
	client := laraveltest.new(options({
		'STRIPE_KEY': 'sk_test'
	}))
	client.get('/inspire').assert_ok().assert_see('Simplicity is the ultimate sophistication.')
	client.command('inspire:quote').assert_successful().assert_output_contains('Simplicity')
	client.get('/locate/Cairo').assert_ok().assert_see('mapbox: Cairo')
	assert client.app.container().services() == ['billing.Checkout', 'billing.Geocoder', 'billing.Stripe',
		'date.Clock', 'inspire.Quotes']
}

fn test_a_test_swaps_services_for_fakes() {
	client := laraveltest.new(options({
		'STRIPE_KEY': 'sk_test'
	}))
	stripe := client.swap(billing.fake_stripe())
	client.swap_as[billing.Geocoder](FakeGeocoder{})
	client.request('POST', '/checkout').assert_redirect('/orders')
	assert stripe.charged == [2_000]
	client.get('/locate/Cairo').assert_see('fake: Cairo')
}

fn test_a_missing_setting_stops_the_application() {
	laravel.new(options({
		'STRIPE_KEY': ''
	})) or {
		assert err.msg().contains('STRIPE_KEY')
		return
	}
	assert false
}
