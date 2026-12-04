// Spike: can V carry a service container like Laravel's (PHP) and the Rust
// port's? It checks the mechanics the plan depends on, nothing more:
// services keyed by type, factories, singletons built once, contracts
// (interfaces), cycles, failures that retry, and filling a struct's
// fields from the container at compile time.
module main

import sync

// --- a minimal container, only as far as the checks need

type Factory = fn (mut r Resolver) !voidptr

@[heap]
struct Entry {
mut:
	make   Factory = unsafe { nil }
	shared bool
	once   &sync.Mutex = sync.new_mutex()
	value  voidptr
	built  int
}

@[heap]
struct Container {
mut:
	mu      &sync.RwMutex = sync.new_rwmutex()
	entries map[int]&Entry
	names   map[int]string
	// pointers maps the type &T to the service T, which is how a struct's
	// field of type &T finds its service.
	pointers map[int]int
}

// Resolver is what a factory receives: the container, and the chain of
// services being built, which is how a service that depends on itself is
// found without anything global.
struct Resolver {
mut:
	container &Container = unsafe { nil }
	chain     []int
}

fn key[T]() int {
	return typeof[T]().idx
}

fn (mut c Container) register[T](shared bool, factory fn (mut r Resolver) !&T) {
	c.mu.lock()
	c.entries[key[T]()] = &Entry{
		shared: shared
		make:   fn [factory] [T](mut r Resolver) !voidptr {
			return voidptr(factory(mut r)!)
		}
	}
	c.names[key[T]()] = typeof[T]().name
	c.pointers[typeof[&T]().idx] = key[T]()
	c.mu.unlock()
}

fn (mut c Container) singleton[T](factory fn (mut r Resolver) !&T) {
	c.register[T](true, factory)
}

fn (mut c Container) bind[T](factory fn (mut r Resolver) !&T) {
	c.register[T](false, factory)
}

fn (mut c Container) instance[T](value &T) {
	c.mu.lock()
	c.entries[key[T]()] = &Entry{
		shared: true
		value:  voidptr(value)
		built:  1
	}
	c.names[key[T]()] = typeof[T]().name
	c.pointers[typeof[&T]().idx] = key[T]()
	c.mu.unlock()
}

fn (mut c Container) resolver() Resolver {
	return Resolver{
		container: c
	}
}

fn (mut r Resolver) pointer(id int, name string) !voidptr {
	r.container.mu.rlock()
	mut entry := r.container.entries[id] or {
		r.container.mu.runlock()
		return error('no service is registered for ${name}')
	}
	r.container.mu.runlock()
	if id in r.chain {
		mut path := r.chain.map(r.container.names[it])
		path << name
		return error('a service depends on itself: ${path.join(' -> ')}')
	}
	if entry.make == unsafe { nil } {
		return entry.value
	}
	mut inner := Resolver{
		container: r.container
		chain:     r.chain.clone()
	}
	inner.chain << id
	if !entry.shared {
		return entry.make(mut inner)
	}
	// One builder at a time, so a singleton is built once however many
	// threads ask for it first.
	entry.once.lock()
	defer {
		entry.once.unlock()
	}
	if entry.value != unsafe { nil } {
		return entry.value
	}
	built := entry.make(mut inner)!
	entry.value = built
	entry.built++
	return built
}

fn (mut r Resolver) make[T]() !&T {
	return unsafe { &T(r.pointer(key[T](), typeof[T]().name)!) }
}

fn (mut c Container) make[T]() !&T {
	mut r := c.resolver()
	return r.make[T]()
}

// A contract is an interface. An interface value is two words that live
// wherever it was made, so the container keeps it in a box on the heap.
@[heap]
struct Box[I] {
	value I
}

fn (mut c Container) singleton_as[I](factory fn (mut r Resolver) !I) {
	c.mu.lock()
	c.entries[key[I]()] = &Entry{
		shared: true
		make:   fn [factory] [I](mut r Resolver) !voidptr {
			return voidptr(&Box[I]{
				value: factory(mut r)!
			})
		}
	}
	c.names[key[I]()] = typeof[I]().name
	c.mu.unlock()
}

fn (mut c Container) instance_as[I](value I) {
	c.mu.lock()
	c.entries[key[I]()] = &Entry{
		shared: true
		value:  voidptr(&Box[I]{
			value: value
		})
		built:  1
	}
	c.names[key[I]()] = typeof[I]().name
	c.mu.unlock()
}

fn (mut c Container) contract[I]() !I {
	mut r := c.resolver()
	box := unsafe { &Box[I](r.pointer(key[I](), typeof[I]().name)!) }
	return box.value
}

// --- services to register

struct Config {
	key string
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

struct Mapbox {
	token string
}

fn (m Mapbox) locate(address string) string {
	return 'mapbox:${m.token}:${address}'
}

struct FakeGeocoder {}

fn (f FakeGeocoder) locate(address string) string {
	return 'fake:${address}'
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
struct Counter {
mut:
	builds int
}

@[heap]
struct Flaky {
	n int
}

fn test_singletons_are_built_once_and_shared() {
	mut c := &Container{}
	c.instance(&Config{ key: 'sk_test' })
	c.singleton[Stripe](fn (mut r Resolver) !&Stripe {
		cfg := r.make[Config]()!
		return &Stripe{
			key: cfg.key
		}
	})
	c.singleton[Checkout](fn (mut r Resolver) !&Checkout {
		return &Checkout{
			stripe: r.make[Stripe]()!
		}
	})
	mut stripe := c.make[Stripe]()!
	stripe.charges++
	checkout := c.make[Checkout]()!
	// the checkout holds the same Stripe as everyone else
	assert checkout.stripe.charges == 1
	assert checkout.stripe.key == 'sk_test'
	assert voidptr(c.make[Stripe]()!) == voidptr(stripe)
}

fn test_bind_builds_a_fresh_service_each_time() {
	mut c := &Container{}
	mut counter := &Counter{}
	c.bind[Stripe](fn [mut counter] (mut r Resolver) !&Stripe {
		counter.builds++
		return &Stripe{
			key: 'n${counter.builds}'
		}
	})
	first := c.make[Stripe]()!
	second := c.make[Stripe]()!
	assert first.key == 'n1' && second.key == 'n2'
	assert voidptr(first) != voidptr(second)
}

fn test_a_contract_is_an_interface_registered_under_its_own_type() {
	mut c := &Container{}
	mut counter := &Counter{}
	c.singleton_as[Geocoder](fn [mut counter] (mut r Resolver) !Geocoder {
		counter.builds++
		return Mapbox{
			token: 't'
		}
	})
	found := c.contract[Geocoder]()!
	assert found.locate('Cairo') == 'mapbox:t:Cairo'
	assert c.contract[Geocoder]()!.locate('Giza') == 'mapbox:t:Giza'
	assert counter.builds == 1
	// a test swaps the contract for a fake: registering again replaces
	c.instance_as[Geocoder](FakeGeocoder{})
	assert c.contract[Geocoder]()!.locate('Cairo') == 'fake:Cairo'
	// the contract's type isn't the implementation's
	assert key[Geocoder]() != key[Mapbox]()
}

fn test_mistakes_are_errors_not_hangs() {
	mut c := &Container{}
	c.make[Stripe]() or { assert err.msg() == 'no service is registered for Stripe' }
	c.singleton[A](fn (mut r Resolver) !&A {
		return &A{
			b: r.make[B]()!
		}
	})
	c.singleton[B](fn (mut r Resolver) !&B {
		return &B{
			a: r.make[A]()!
		}
	})
	c.make[A]() or { assert err.msg() == 'a service depends on itself: A -> B -> A' }
	// a factory that fails is tried again by the next resolution
	mut counter := &Counter{}
	c.singleton[Flaky](fn [mut counter] (mut r Resolver) !&Flaky {
		counter.builds++
		if counter.builds == 1 {
			return error('the server is down')
		}
		return &Flaky{
			n: counter.builds
		}
	})
	c.make[Flaky]() or { assert err.msg() == 'the server is down' }
	assert c.make[Flaky]()!.n == 2
	assert c.make[Flaky]()!.n == 2
}

fn ask(mut c Container, mut wg sync.WaitGroup, mut seen []voidptr, at int) {
	stripe := c.make[Stripe]() or { panic(err) }
	seen[at] = voidptr(stripe)
	wg.done()
}

fn test_a_singleton_is_built_once_when_many_threads_ask_first() {
	mut c := &Container{}
	mut counter := &Counter{}
	c.singleton[Stripe](fn [mut counter] (mut r Resolver) !&Stripe {
		counter.builds++
		return &Stripe{
			key: 'shared'
		}
	})
	mut wg := sync.new_waitgroup()
	mut seen := []voidptr{len: 16, init: unsafe { nil }}
	for i in 0 .. 16 {
		wg.add(1)
		spawn ask(mut c, mut wg, mut seen, i)
	}
	wg.wait()
	assert counter.builds == 1
	assert seen.all(it == seen[0]) && seen[0] != unsafe { nil }
}

// --- filling a struct's fields from the container, at compile time

@[attribute]
struct Inject {}

@[heap]
struct Report {
mut:
	stripe   &Stripe   = unsafe { nil } @[Inject]
	checkout &Checkout = unsafe { nil } @[Inject]
	title    string    = 'untouched'
}

fn (mut r Resolver) fill[T](mut target T) ! {
	$for field in T.fields {
		mut wanted := false
		$for a in field.attributes {
			$if a is Inject {
				wanted = true
			}
		}
		if wanted {
			r.container.mu.rlock()
			id := r.container.pointers[field.typ] or { -1 }
			r.container.mu.runlock()
			if id < 0 {
				return error('no service is registered for the field ${T.name}.${field.name}')
			}
			ptr := r.pointer(id, field.name)!
			unsafe {
				*(&voidptr(&target.$(field.name))) = ptr
			}
		}
	}
}

fn test_a_struct_is_built_from_its_inject_fields() {
	mut c := &Container{}
	c.instance(&Config{ key: 'sk_live' })
	c.singleton[Stripe](fn (mut r Resolver) !&Stripe {
		return &Stripe{
			key: r.make[Config]()!.key
		}
	})
	c.singleton[Checkout](fn (mut r Resolver) !&Checkout {
		return &Checkout{
			stripe: r.make[Stripe]()!
		}
	})
	mut report := &Report{}
	mut r := c.resolver()
	r.fill(mut report)!
	assert report.stripe.key == 'sk_live'
	assert voidptr(report.checkout.stripe) == voidptr(report.stripe)
	assert report.title == 'untouched'
	// a field whose service is missing is an error that names the field
	mut empty := &Container{}
	mut lost := &Report{}
	mut e := empty.resolver()
	e.fill(mut lost) or { assert err.msg() == 'no service is registered for the field Report.stripe' }
}
