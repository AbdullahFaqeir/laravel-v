// Module billing holds the application's own services.
module billing

// Stripe charges cards. A fake one records the charges instead.
@[heap]
pub struct Stripe {
	key  string
	fake bool
pub mut:
	charged []int
}

pub fn new_stripe(key string) &Stripe {
	return &Stripe{
		key: key
	}
}

pub fn fake_stripe() &Stripe {
	return &Stripe{
		fake: true
	}
}

pub fn (mut s Stripe) charge(cents int) ! {
	if !s.fake && s.key == '' {
		return error('Stripe has no key')
	}
	s.charged << cents
}

// Geocoder is a contract: code asks for it without naming who answers.
pub interface Geocoder {
	locate(address string) string
}

pub struct Mapbox {}

pub fn (m Mapbox) locate(address string) string {
	return 'mapbox: ${address}'
}

// Checkout needs Stripe, which the container gives it.
@[heap]
pub struct Checkout {
pub mut:
	stripe &Stripe = unsafe { nil }
}

pub fn (mut c Checkout) pay(cents int) ! {
	c.stripe.charge(cents)!
}
