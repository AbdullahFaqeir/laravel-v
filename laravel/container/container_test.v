module main

import context
import sync
import time
import laravel.config
import laravel.container

fn new_container() &container.Container {
	mut env := config.new_env({
		'STRIPE_KEY': 'sk_test'
	})
	cfg := config.from_env(mut env)
	return container.new(&cfg, env)
}

struct Pricing {
	rate f64
}

@[heap]
struct Stripe {
	key string
mut:
	charges int
}

@[heap]
struct Checkout {
mut:
	stripe &Stripe = unsafe { nil }
}

interface Geocoder {
	locate(address string) string
}

@[heap]
struct Mapbox {
	token string
}

fn (m &Mapbox) locate(address string) string {
	return 'mapbox:${m.token}:${address}'
}

struct FakeGeocoder {}

fn (f FakeGeocoder) locate(address string) string {
	return 'fake:${address}'
}

@[heap]
struct Counter {
mut:
	builds int
}

fn test_instances_singletons_and_bound_services() {
	mut c := new_container()
	mut app := c.registrar()
	assert !app.is_bound[Stripe]()
	app.instance(&Pricing{
		rate: 0.07
	})
	mut counter := &Counter{}
	app.singleton[Stripe](fn [mut counter] (mut app container.Resolver) !&Stripe {
		counter.builds++
		return &Stripe{
			key: app.env().string('STRIPE_KEY', '')
		}
	})
	app.singleton[Checkout](fn (mut app container.Resolver) !&Checkout {
		return &Checkout{
			stripe: app.resolve[Stripe]()!
		}
	})
	assert app.is_bound[Stripe]() && c.is_registered[Checkout]()
	assert c.services() == ['Checkout', 'Pricing', 'Stripe']
	// nothing is built until something asks
	assert counter.builds == 0
	if _ := c.built[Stripe]() {
		assert false
	}
	mut r := c.resolver(context.background())
	assert r.resolve[Pricing]()!.rate == 0.07
	mut stripe := r.resolve[Stripe]()!
	assert stripe.key == 'sk_test'
	stripe.charges++
	// the checkout shares the Stripe that everything else gets
	assert r.resolve[Checkout]()!.stripe.charges == 1
	assert voidptr(r.resolve[Stripe]()!) == voidptr(stripe) && counter.builds == 1
	assert voidptr(c.built[Stripe]() or { panic('not built') }) == voidptr(stripe)

	// a bound service is built every time
	mut made := &Counter{}
	app.bind[Counter](fn [mut made] (mut app container.Resolver) !&Counter {
		made.builds++
		return &Counter{
			builds: made.builds
		}
	})
	assert r.resolve[Counter]()!.builds == 1 && r.resolve[Counter]()!.builds == 2
	if _ := c.built[Counter]() {
		assert false, 'a bound service is never kept'
	}

	// registering a type again replaces the earlier registration
	app.instance(&Stripe{
		key: 'sk_replaced'
	})
	assert r.resolve[Stripe]()!.key == 'sk_replaced'
	// what was built with the original keeps the original
	assert r.resolve[Checkout]()!.stripe.key == 'sk_test'
}

fn test_contracts_are_interfaces_registered_under_their_own_type() {
	mut c := new_container()
	mut app := c.registrar()
	mut counter := &Counter{}
	app.singleton[Mapbox](fn [mut counter] (mut app container.Resolver) !&Mapbox {
		counter.builds++
		return &Mapbox{
			token: 't'
		}
	})
	// the contract and the type share one instance
	app.singleton_as[Geocoder](fn (mut app container.Resolver) !Geocoder {
		return app.resolve[Mapbox]()!
	})
	mut r := c.resolver(context.background())
	assert r.resolve_as[Geocoder]()!.locate('Cairo') == 'mapbox:t:Cairo'
	assert r.resolve_as[Geocoder]()!.locate('Giza') == 'mapbox:t:Giza'
	assert r.resolve[Mapbox]()!.token == 't' && counter.builds == 1
	assert c.services() == ['Geocoder', 'Mapbox']

	// a finished value, and one built every time
	app.instance_as[Geocoder](FakeGeocoder{})
	assert r.resolve_as[Geocoder]()!.locate('Cairo') == 'fake:Cairo'
	mut made := &Counter{}
	app.bind_as[Geocoder](fn [mut made] (mut app container.Resolver) !Geocoder {
		made.builds++
		return Mapbox{
			token: 'n${made.builds}'
		}
	})
	assert r.resolve_as[Geocoder]()!.locate('x') == 'mapbox:n1:x'
	assert r.resolve_as[Geocoder]()!.locate('x') == 'mapbox:n2:x'

	// a test swaps the contract for a fake
	c.insert_as[Geocoder](FakeGeocoder{})
	assert r.resolve_as[Geocoder]()!.locate('Cairo') == 'fake:Cairo'
	c.insert(&Mapbox{
		token: 'swapped'
	})
	assert r.resolve[Mapbox]()!.token == 'swapped'
}

@[heap]
struct A {
	b &B = unsafe { nil }
}

@[heap]
struct B {
	a &A = unsafe { nil }
}

@[heap]
struct Selfish {
	n int
}

@[heap]
struct Flaky {
	n int
}

fn message(err IError) string {
	return err.msg()
}

fn test_a_service_nobody_registered() {
	mut c := new_container()
	mut app := c.registrar()
	mut r := c.resolver(context.background())
	r.resolve[Stripe]() or {
		assert err.msg() == "there's no `Stripe` service: register it with `app.singleton(..)` or `app.instance(..)` (use `app.singleton_as(..)` or `app.instance_as(..)` for an interface)"
	}
	r.resolve_as[Geocoder]() or { assert err.msg().starts_with("there's no `Geocoder` service: ") }
	// a missing dependency names what needs it, and who registered that
	app.provider = 'billing.Provider'
	app.singleton[Checkout](fn (mut app container.Resolver) !&Checkout {
		return &Checkout{
			stripe: app.resolve[Stripe]()!
		}
	})
	r.resolve[Checkout]() or {
		assert err.msg().starts_with("building `Checkout`, registered by `billing.Provider`, failed: there's no `Stripe` service, which `Checkout` needs: register it")
		assert err is container.BuildError
		return
	}
	assert false
}

fn test_a_service_that_depends_on_itself() {
	mut c := new_container()
	mut app := c.registrar()
	app.singleton[A](fn (mut app container.Resolver) !&A {
		return &A{
			b: app.resolve[B]()!
		}
	})
	app.singleton[B](fn (mut app container.Resolver) !&B {
		return &B{
			a: app.resolve[A]()!
		}
	})
	mut r := c.resolver(context.background())
	r.resolve[A]() or {
		assert err.msg() == 'building `A`, registered by the application, failed: building `B`, registered by the application, failed: `A` depends on itself: A → B → A'
	}
	// nothing stays half built or waiting: asking again fails the same way
	r.resolve[B]() or { assert err.msg().ends_with('`B` depends on itself: B → A → B') }
	app.singleton[Selfish](fn (mut app container.Resolver) !&Selfish {
		return app.resolve[Selfish]()
	})
	r.resolve[Selfish]() or { assert err.msg().ends_with('`Selfish` depends on itself: Selfish → Selfish') }
	// bound services that need each other
	app.bind[A](fn (mut app container.Resolver) !&A {
		return &A{
			b: app.resolve[B]()!
		}
	})
	app.bind[B](fn (mut app container.Resolver) !&B {
		return &B{
			a: app.resolve[A]()!
		}
	})
	r.resolve[A]() or {
		assert err.msg().ends_with('`A` depends on itself: A → B → A')
		return
	}
	assert false
}

fn test_a_factory_that_fails_runs_again_and_a_panic_is_an_error() {
	mut c := new_container()
	mut app := c.registrar()
	mut counter := &Counter{}
	app.singleton[Flaky](fn [mut counter] (mut app container.Resolver) !&Flaky {
		counter.builds++
		if counter.builds == 1 {
			return error('the server is down')
		}
		if counter.builds == 2 {
			panic('out of range')
		}
		return &Flaky{
			n: counter.builds
		}
	})
	mut r := c.resolver(context.background())
	r.resolve[Flaky]() or {
		assert err.msg() == 'building `Flaky`, registered by the application, failed: the server is down'
	}
	r.resolve[Flaky]() or {
		assert err.msg() == 'building `Flaky`, registered by the application, failed: its factory panicked: out of range'
	}
	assert r.resolve[Flaky]()!.n == 3 && r.resolve[Flaky]()!.n == 3
	app.singleton[Selfish](fn (mut app container.Resolver) !&Selfish {
		return unsafe { nil }
	})
	r.resolve[Selfish]() or {
		assert err.msg().ends_with('its factory returned nothing')
		return
	}
	assert false
}

fn ask(mut c container.Container, mut wg sync.WaitGroup, mut seen []voidptr, at int) {
	mut r := c.resolver(context.background())
	stripe := r.resolve[Stripe]() or { panic(err) }
	seen[at] = voidptr(stripe)
	wg.done()
}

fn test_a_singleton_is_built_once_when_many_threads_ask_first() {
	mut c := new_container()
	mut app := c.registrar()
	mut counter := &Counter{}
	app.singleton[Stripe](fn [mut counter] (mut app container.Resolver) !&Stripe {
		counter.builds++
		time.sleep(20 * time.millisecond)
		return &Stripe{
			key: 'shared'
		}
	})
	mut wg := sync.new_waitgroup()
	mut seen := []voidptr{len: 24, init: unsafe { nil }}
	for i in 0 .. 24 {
		wg.add(1)
		spawn ask(mut c, mut wg, mut seen, i)
	}
	wg.wait()
	assert counter.builds == 1
	assert seen.all(it == seen[0]) && seen[0] != unsafe { nil }
}

@[heap]
struct Outcomes {
mut:
	mu       &sync.Mutex = sync.new_mutex()
	messages []string
}

fn ask_a(mut c container.Container, mut wg sync.WaitGroup, mut out Outcomes) {
	mut r := c.resolver(context.background())
	r.resolve[A]() or {
		out.mu.lock()
		out.messages << err.msg()
		out.mu.unlock()
	}
	wg.done()
}

fn ask_b(mut c container.Container, mut wg sync.WaitGroup, mut out Outcomes) {
	mut r := c.resolver(context.background())
	r.resolve[B]() or {
		out.mu.lock()
		out.messages << err.msg()
		out.mu.unlock()
	}
	wg.done()
}

fn test_two_threads_building_services_that_need_each_other_fail_instead_of_waiting_forever() {
	mut c := new_container()
	mut app := c.registrar()
	app.singleton[A](fn (mut app container.Resolver) !&A {
		// long enough that the other thread is building B by now
		time.sleep(50 * time.millisecond)
		return &A{
			b: app.resolve[B]()!
		}
	})
	app.singleton[B](fn (mut app container.Resolver) !&B {
		time.sleep(50 * time.millisecond)
		return &B{
			a: app.resolve[A]()!
		}
	})
	mut wg := sync.new_waitgroup()
	mut out := &Outcomes{}
	started := time.now()
	wg.add(2)
	spawn ask_a(mut c, mut wg, mut out)
	spawn ask_b(mut c, mut wg, mut out)
	wg.wait()
	assert time.since(started) < 5 * time.second
	assert out.messages.len == 2
	assert out.messages.all(it.contains('depends on itself'))
}

@[heap]
struct Report {
mut:
	stripe   &Stripe  = unsafe { nil } @[container.Inject]
	geocoder Geocoder @[container.Inject]
	title    string   = 'untouched'
	rows     []string
}

@[heap]
struct Wrong {
mut:
	stripe ?&Stripe @[container.Inject]
}

@[heap]
struct NotAService {
mut:
	count int @[container.Inject]
}

fn test_a_struct_is_built_from_its_inject_fields() {
	mut c := new_container()
	mut app := c.registrar()
	mut r := c.resolver(context.background())
	// a field whose service is missing is an error that names the field
	r.build[Report]() or {
		assert err.msg().starts_with("filling `Report.stripe` failed: there's no `Stripe` service: register it")
	}
	app.singleton[Stripe](fn (mut app container.Resolver) !&Stripe {
		return &Stripe{
			key: 'sk_live'
		}
	})
	r.build[Report]() or {
		assert err.msg().starts_with("filling `Report.geocoder` failed: there's no `Geocoder` service: register it")
	}
	app.instance_as[Geocoder](FakeGeocoder{})
	mut report := r.build[Report]()!
	assert report.stripe.key == 'sk_live' && report.geocoder.locate('Cairo') == 'fake:Cairo'
	// every other field starts from its default
	assert report.title == 'untouched' && report.rows == []
	assert voidptr(report.stripe) == voidptr(r.resolve[Stripe]()!)

	// registered by its fields: once as a singleton, or anew every time
	app.singleton_struct[Report]()
	mut shared := r.resolve[Report]()!
	shared.rows << 'kept'
	assert r.resolve[Report]()!.rows == ['kept']
	app.bind_struct[Report]()
	mut fresh := r.resolve[Report]()!
	fresh.rows << 'gone'
	assert r.resolve[Report]()!.rows == []

	// a field that can't hold a service says so
	r.build[Wrong]() or { assert err.msg().contains("the field `Wrong.stripe` can't be injected") }
	r.build[NotAService]() or {
		assert err.msg().contains("the field `NotAService.count` can't be injected")
		return
	}
	assert false
}

@[heap]
struct TenantReports {
	tenant string
}

fn tenant_of(ctx context.Context) string {
	v := ctx.value('tenant') or { return 'none' }
	if v is string {
		return v
	}
	return 'none'
}

fn test_resolving_from_a_context() {
	mut c := new_container()
	mut app := c.registrar()
	mut bg := context.background()
	base := container.with(context.with_value(bg, 'tenant', context.Any('the application')),
		c)
	c.use_context(base)
	// a bound service is built in the context that asks, a singleton in
	// the application's own
	app.bind[TenantReports](fn (mut app container.Resolver) !&TenantReports {
		return &TenantReports{
			tenant: tenant_of(app.context())
		}
	})
	app.singleton[Stripe](fn (mut app container.Resolver) !&Stripe {
		return &Stripe{
			key: tenant_of(app.context())
		}
	})
	request := context.with_value(base, 'tenant', context.Any('acme'))
	assert container.resolve[TenantReports](request)!.tenant == 'acme'
	assert container.resolve[TenantReports](base)!.tenant == 'the application'
	assert container.resolve[Stripe](request)!.key == 'the application'
	assert container.inject[Stripe](request).key == 'the application'
	app.instance_as[Geocoder](FakeGeocoder{})
	assert container.resolve_as[Geocoder](request)!.locate('a') == 'fake:a'
	assert container.inject_as[Geocoder](request).locate('b') == 'fake:b'
	// a context that isn't the application's has no container
	container.resolve[Stripe](context.background()) or {
		assert err.msg() == 'container.resolve needs a context from the application: pass the request, or the context your code was given'
		return
	}
	assert false
}
