// Module container is Laravel's service container, which builds the
// application's services and shares them with the code that needs them.
//
// Your application holds long-lived values, such as API clients, that
// handlers shouldn't build on every request. Register each one once, and
// the container builds it the first time something asks for it:
//
//	app.singleton[Stripe](fn (mut app container.Resolver) !&Stripe {
//		return stripe.new(app.env().require('STRIPE_KEY')!)
//	})
//
//	pub fn store(mut r web.Request) web.Response {
//		stripe := container.inject[Stripe](r)
//		// ...
//	}
//
// The container builds a singleton once and shares it, and builds a bound
// service on every resolution. A resolution fails when the service isn't
// registered, when it depends on itself, or when its factory fails or
// panics. After a failure, the next resolution builds the service again.
//
// It follows the container of Laravel's Rust port. V has no runtime
// reflection, so nothing is built from a constructor's parameter types as
// in PHP, and services are registered by providers or by the application,
// not discovered.
module container

import context
import sync
import laravel.config

// Inject marks a field of a service's struct for the container to fill
// when it builds the struct: `stripe &Stripe = unsafe { nil } @[laravel.container.Inject]`.
@[attribute]
pub struct Inject {}

enum Lifetime {
	instance
	singleton
	transient
}

// Product is what a build makes: a service, by its type.
struct Product {
	id   int
	name string
}

// Scope is one service being built, and the build that asked for it. The
// chain of scopes is how the container finds a service that depends on
// itself, without anything global.
@[heap]
struct Scope {
	product  Product
	lifetime Lifetime
	parent   &Scope = unsafe { nil }
mut:
	done bool
}

fn (s &Scope) active() bool {
	return !s.done
}

// shared_owner returns the singleton that this build belongs to: itself,
// or the nearest one above it.
fn (s &Scope) shared_owner() ?Product {
	if !s.active() {
		return none
	}
	if s.lifetime == .singleton {
		return s.product
	}
	if s.parent == unsafe { nil } {
		return none
	}
	return s.parent.shared_owner()
}

// transient_cycle returns the chain of bound services being built that
// leads back to a product, when there is one.
fn (s &Scope) transient_cycle(product Product) ?[]Product {
	mut chain := []Product{}
	mut current := unsafe { s }
	for current != unsafe { nil } {
		if !current.active() || current.lifetime == .singleton {
			break
		}
		chain << current.product
		if current.product.id == product.id {
			return chain.reverse()
		}
		current = current.parent
	}
	return none
}

// Factory builds a service, and returns it without its type.
type Factory = fn (mut app Resolver) !voidptr

@[heap]
struct Slot {
	product  Product
	provider string
	lifetime Lifetime
	make     Factory = unsafe { nil }
mut:
	// once lets one thread build a singleton while the others wait for it.
	once  &sync.Mutex   = sync.new_mutex()
	guard &sync.RwMutex = sync.new_rwmutex()
	value voidptr
}

// built returns an instance, or a singleton that has been built.
fn (mut s Slot) built() voidptr {
	if s.lifetime == .transient {
		return unsafe { nil }
	}
	s.guard.rlock()
	value := s.value
	s.guard.runlock()
	return value
}

fn (s &Slot) registered_by() string {
	return if s.provider != '' { '`${s.provider}`' } else { 'the application' }
}

// Edge is a singleton's build waiting for another service.
struct Edge {
	dependent  Product
	dependency Product
}

// Container holds an application's services.
@[heap]
pub struct Container {
mut:
	mu    &sync.RwMutex = sync.new_rwmutex()
	slots map[int]&Slot
	// pointers maps the type &T to the service T, which is how a struct's
	// field of type &T finds its service.
	pointers map[int]int
	// named maps a service's type name to its key. V can give a struct's
	// field of an interface type another type number than the interface
	// has where it is registered, so an injected interface is found by
	// its name.
	named   map[string]int
	wait_mu &sync.Mutex = sync.new_mutex()
	waiting  []Edge
	cfg      &config.Config = unsafe { nil }
	environ  &config.Env    = unsafe { nil }
	// base is the application's own context, which a singleton's factory
	// runs in: a singleton outlives the request that first asks for it.
	base context.Context = context.background()
}

// new makes an empty container for an application.
pub fn new(cfg &config.Config, env &config.Env) &Container {
	return &Container{
		cfg:     unsafe { cfg }
		environ: unsafe { env }
	}
}

// use_context sets the application's own context, once it exists.
pub fn (mut c Container) use_context(ctx context.Context) {
	c.base = ctx
}

fn key[T]() int {
	return typeof[T]().idx
}

fn product[T]() Product {
	return Product{
		id:   typeof[T]().idx
		name: typeof[T]().name
	}
}

fn (mut c Container) slot(id int) ?&Slot {
	c.mu.rlock()
	found := c.slots[id] or {
		c.mu.runlock()
		return none
	}
	c.mu.runlock()
	return found
}

fn (mut c Container) put(slot &Slot, pointer int) {
	c.mu.lock()
	c.slots[slot.product.id] = slot
	c.named[slot.product.name] = slot.product.id
	if pointer != 0 {
		c.pointers[pointer] = slot.product.id
	}
	c.mu.unlock()
}

// is_registered reports whether a service is registered as T.
pub fn (mut c Container) is_registered[T]() bool {
	if _ := c.slot(key[T]()) {
		return true
	}
	return false
}

// services lists the names of the registered services, in order.
pub fn (mut c Container) services() []string {
	c.mu.rlock()
	mut names := c.slots.values().map(it.product.name)
	c.mu.runlock()
	names.sort()
	return names
}

// unregistered is the error for a service nobody registered.
fn unregistered(name string, needed_by string) IError {
	return error('there\'s no `${name}` service${needed_by}: register it with `app.singleton(..)` or `app.instance(..)` (use `app.singleton_as(..)` or `app.instance_as(..)` for an interface)')
}

// BuildError is a service whose factory failed.
pub struct BuildError {
	Error
pub:
	service       string
	registered_by string
	cause         IError
}

pub fn (e BuildError) msg() string {
	return 'building `${e.service}`, registered by ${e.registered_by}, failed: ${e.cause.msg()}'
}

fn depends_on_itself(cycle []Product) IError {
	mut names := cycle.map(it.name)
	names << cycle[0].name
	return error('`${cycle[0].name}` depends on itself: ${names.join(' → ')}')
}

// dependency_chain finds the chain of waiting builds from one product to
// another.
fn dependency_chain(waiting []Edge, from Product, to Product) ?[]Product {
	if from.id == to.id {
		return [from]
	}
	for edge in waiting {
		if edge.dependent.id != from.id {
			continue
		}
		if rest := dependency_chain(waiting, edge.dependency, to) {
			mut chain := [from]
			chain << rest
			return chain
		}
	}
	return none
}

// wait_for records that a singleton's build waits for another service. If
// that service's build already waits for this singleton, the two depend
// on each other, and waiting would never end.
fn (mut c Container) wait_for(dependent Product, dependency Product) ! {
	c.wait_mu.lock()
	if cycle := dependency_chain(c.waiting, dependency, dependent) {
		c.wait_mu.unlock()
		return depends_on_itself(cycle)
	}
	c.waiting << Edge{dependent, dependency}
	c.wait_mu.unlock()
}

fn (mut c Container) stop_waiting(dependent Product, dependency Product) {
	c.wait_mu.lock()
	for i, edge in c.waiting {
		if edge.dependent.id == dependent.id && edge.dependency.id == dependency.id {
			c.waiting.delete(i)
			break
		}
	}
	c.wait_mu.unlock()
}

// Built is what a factory made, or why it didn't.
struct Built {
mut:
	value  voidptr
	failed ?IError
}

// run_factory runs a factory. recover() only works directly in a defer
// block, and a function that recovers returns its zero value, so the
// outcome is written through the mut parameter.
fn run_factory(make Factory, mut app Resolver, mut out Built) {
	defer {
		if message := recover() {
			out.failed = error('its factory panicked: ${message}')
		}
	}
	out.value = make(mut app) or {
		out.failed = err
		unsafe { nil }
	}
}

// construct builds a slot's service in a scope.
fn (mut c Container) construct(slot &Slot, mut scope Scope, ctx context.Context) !voidptr {
	mut app := Resolver{
		container: c
		scope:     scope
		ctx:       ctx
	}
	mut out := Built{}
	run_factory(slot.make, mut app, mut out)
	scope.done = true
	if failed := out.failed {
		return BuildError{
			service:       slot.product.name
			registered_by: slot.registered_by()
			cause:         failed
		}
	}
	if out.value == unsafe { nil } {
		return BuildError{
			service:       slot.product.name
			registered_by: slot.registered_by()
			cause:         error('its factory returned nothing')
		}
	}
	return out.value
}

// resolve_for resolves a service for the build that asks, if one does.
fn (mut c Container) resolve_for(wanted Product, asking &Scope, ctx context.Context) !voidptr {
	mut scope := unsafe { asking }
	if scope != unsafe { nil } && !scope.active() {
		scope = unsafe { nil }
	}
	mut slot := c.slot(wanted.id) or {
		needed_by := if scope != unsafe { nil } { ', which `${scope.product.name}` needs' } else { '' }
		return unregistered(wanted.name, needed_by)
	}
	ready := slot.built()
	if ready != unsafe { nil } {
		return ready
	}
	if slot.lifetime == .transient {
		if scope != unsafe { nil } {
			if cycle := scope.transient_cycle(slot.product) {
				return depends_on_itself(cycle)
			}
		}
		mut building := &Scope{
			product:  slot.product
			lifetime: .transient
			parent:   scope
		}
		// A bound service belongs to the resolution that builds it, so
		// its factory runs in the context that asks.
		return c.construct(slot, mut building, ctx)
	}
	mut waits := false
	mut dependent := Product{}
	if scope != unsafe { nil } {
		if owner := scope.shared_owner() {
			c.wait_for(owner, slot.product)!
			dependent = owner
			waits = true
		}
	}
	slot.once.lock()
	again := slot.built()
	if again != unsafe { nil } {
		slot.once.unlock()
		if waits {
			c.stop_waiting(dependent, slot.product)
		}
		return again
	}
	mut building := &Scope{
		product:  slot.product
		lifetime: .singleton
	}
	value := c.construct(slot, mut building, c.base) or {
		slot.once.unlock()
		if waits {
			c.stop_waiting(dependent, slot.product)
		}
		return err
	}
	slot.guard.lock()
	slot.value = value
	slot.guard.unlock()
	slot.once.unlock()
	if waits {
		c.stop_waiting(dependent, slot.product)
	}
	return value
}

// Box keeps an interface value on the heap. A contract is an interface,
// and an interface value is two words that live wherever it was made.
@[heap]
struct Box[I] {
	value I
}

// Resolver is what a factory receives: the container, as seen from the
// service being built. The services it resolves are that service's
// dependencies.
pub struct Resolver {
mut:
	container &Container = unsafe { nil }
	scope     &Scope     = unsafe { nil }
	ctx       context.Context
}

// resolver returns the container as seen from a context, with no service
// being built.
pub fn (mut c Container) resolver(ctx context.Context) Resolver {
	return Resolver{
		container: c
		ctx:       ctx
	}
}

// config is the application's configuration.
pub fn (r &Resolver) config() &config.Config {
	return r.container.cfg
}

// env reads the application's environment, for a service's own settings.
pub fn (r &Resolver) env() &config.Env {
	return r.container.environ
}

// context is the context the factory runs in: for a bound service, the
// one that asked for it, such as a request; for a singleton, the
// application's own, since a singleton outlives the request that first
// asks for it.
pub fn (r &Resolver) context() context.Context {
	return r.ctx
}

// resolve returns the service registered as T, building it if it must.
pub fn (mut r Resolver) resolve[T]() !&T {
	return unsafe { &T(r.container.resolve_for(product[T](), r.scope, r.ctx)!) }
}

// resolve_as returns the service registered under the interface I.
pub fn (mut r Resolver) resolve_as[I]() !I {
	box := unsafe { &Box[I](r.container.resolve_for(product[I](), r.scope, r.ctx)!) }
	return box.value
}

// built returns the service registered as T if it is already built, and
// never runs a factory.
pub fn (mut c Container) built[T]() ?&T {
	mut slot := c.slot(key[T]())?
	value := slot.built()
	if value == unsafe { nil } {
		return none
	}
	return unsafe { &T(value) }
}

// insert registers a finished service in place of the application's T,
// as a test does to swap in a fake. Services already built with the
// original keep the original.
pub fn (mut c Container) insert[T](service &T) {
	c.put(&Slot{
		product:  product[T]()
		lifetime: .instance
		value:    voidptr(service)
	}, typeof[&T]().idx)
}

// insert_as registers a finished service in place of the application's
// service under the interface I.
pub fn (mut c Container) insert_as[I](service I) {
	c.put(&Slot{
		product:  product[I]()
		lifetime: .instance
		value:    voidptr(&Box[I]{
			value: service
		})
	}, 0)
}

// id_named returns the key of the service with a type's name.
fn (mut c Container) id_named(name string, fallback int) int {
	c.mu.rlock()
	id := c.named[name] or { fallback }
	c.mu.runlock()
	return id
}
