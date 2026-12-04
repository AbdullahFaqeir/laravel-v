module container

import laravel.config

// Registrar registers services while the application starts. A service
// provider receives one in its register method, and so does the
// application's own register callback. Registering a type again replaces
// the earlier registration, and the application registers after every
// provider, so it can replace a package's service.
pub struct Registrar {
mut:
	container &Container = unsafe { nil }
pub mut:
	// provider names the service provider that is registering, for error
	// messages. Empty is the application.
	provider string
}

// registrar returns what registers services in the container.
pub fn (mut c Container) registrar() Registrar {
	return Registrar{
		container: c
	}
}

// config is the application's final configuration.
pub fn (r &Registrar) config() &config.Config {
	return r.container.cfg
}

// env reads the application's environment.
pub fn (r &Registrar) env() &config.Env {
	return r.container.environ
}

// is_bound reports whether a service is registered as T.
pub fn (mut r Registrar) is_bound[T]() bool {
	return r.container.is_registered[T]()
}

// instance registers a finished service, for one that needs nothing from
// your configuration or other services: `app.instance(&Pricing{rate: 0.07})`.
pub fn (mut r Registrar) instance[T](service &T) {
	r.container.put(&Slot{
		product:  product[T]()
		provider: r.provider
		lifetime: .instance
		value:    voidptr(service)
	}, typeof[&T]().idx)
}

// instance_as registers a finished service under the interface I.
pub fn (mut r Registrar) instance_as[I](service I) {
	r.container.put(&Slot{
		product:  product[I]()
		provider: r.provider
		lifetime: .instance
		value:    voidptr(&Box[I]{
			value: service
		})
	}, 0)
}

fn (mut r Registrar) factory[T](lifetime Lifetime, factory fn (mut app Resolver) !&T) {
	r.container.put(&Slot{
		product:  product[T]()
		provider: r.provider
		lifetime: lifetime
		make:     fn [factory] [T](mut app Resolver) !voidptr {
			return voidptr(factory(mut app)!)
		}
	}, typeof[&T]().idx)
}

fn (mut r Registrar) factory_as[I](lifetime Lifetime, factory fn (mut app Resolver) !I) {
	r.container.put(&Slot{
		product:  product[I]()
		provider: r.provider
		lifetime: lifetime
		make:     fn [factory] [I](mut app Resolver) !voidptr {
			return voidptr(&Box[I]{
				value: factory(mut app)!
			})
		}
	}, 0)
}

// singleton registers a factory that runs the first time something asks
// for the service. The container shares what it builds from then on. If
// the factory fails, the code that asked gets the error, and the next
// resolution runs the factory again.
pub fn (mut r Registrar) singleton[T](factory fn (mut app Resolver) !&T) {
	r.factory[T](.singleton, factory)
}

// singleton_as registers a singleton under the interface I, so code can
// ask for the contract without naming its implementation. To share one
// instance under the contract and its own type, register the type as a
// singleton and return `app.resolve[T]()!` from the contract's factory.
pub fn (mut r Registrar) singleton_as[I](factory fn (mut app Resolver) !I) {
	r.factory_as[I](.singleton, factory)
}

// bind registers a factory that runs every time something asks for the
// service, inside the request that asks, so it may read that request
// through `app.context()`.
pub fn (mut r Registrar) bind[T](factory fn (mut app Resolver) !&T) {
	r.factory[T](.transient, factory)
}

// bind_as registers a service under the interface I that is built every
// time something asks for it.
pub fn (mut r Registrar) bind_as[I](factory fn (mut app Resolver) !I) {
	r.factory_as[I](.transient, factory)
}

// singleton_struct registers T as a singleton that the container builds
// from its fields: each field marked `@[container.Inject]` is resolved,
// and every other field starts from its default.
pub fn (mut r Registrar) singleton_struct[T]() {
	r.factory[T](.singleton, fn [T](mut app Resolver) !&T {
		return app.build[T]()
	})
}

// bind_struct registers T as a service that the container builds from
// its fields every time something asks for it.
pub fn (mut r Registrar) bind_struct[T]() {
	r.factory[T](.transient, fn [T](mut app Resolver) !&T {
		return app.build[T]()
	})
}
