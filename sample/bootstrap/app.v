module bootstrap

import billing
import inspire
import laravel
import laravel.config
import laravel.container
import laravel.routing
import laravel.web

fn register(mut app laravel.Registrar) {
	// Read and check settings now, so a missing one stops the application.
	mut env := app.env()
	key := env.require('STRIPE_KEY')
	// Built the first time something asks, then shared.
	app.singleton[billing.Stripe](fn [key] (mut app container.Resolver) !&billing.Stripe {
		return billing.new_stripe(key)
	})
	// A contract: handlers ask for Geocoder, and tests swap in a fake.
	app.singleton_as[billing.Geocoder](fn (mut app container.Resolver) !billing.Geocoder {
		return billing.Mapbox{}
	})
	// A service that needs another resolves it in its factory.
	app.singleton[billing.Checkout](fn (mut app container.Resolver) !&billing.Checkout {
		return &billing.Checkout{
			stripe: app.resolve[billing.Stripe]()!
		}
	})
}

fn routes(mut route routing.Router, _ &config.Config) {
	route.post('/checkout', fn (mut r web.Request) web.Response {
		mut checkout := container.inject[billing.Checkout](r) // a failure answers 500
		checkout.pay(2_000) or { return web.fail(err) }
		return web.redirect('/orders')
	})
	route.get('/locate/{address}', fn (mut r web.Request) web.Response {
		geocoder := container.inject_as[billing.Geocoder](r)
		return web.text(geocoder.locate(r.path_value('address')))
	})
}

pub fn options() laravel.Options {
	return laravel.Options{
		providers: [inspire.provider]
		register:  register
		routes:    laravel.Routes{
			web: routes
		}
	}
}
