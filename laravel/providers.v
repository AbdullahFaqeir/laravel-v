module laravel

import context
import laravel.cache
import laravel.feature
import laravel.mail
import laravel.notification
import laravel.slack
import laravel.queue
import laravel.routing
import laravel.schedule
import laravel.auth.social
import laravel.search
import laravel.session
import laravel.workflow
import laravel.config
import laravel.console
import laravel.container
import laravel.db
import laravel.view
import laravel.log
import laravel.web

// ServiceProvider is the entry point for everything a package adds to an
// application. A package exposes one, and the application lists it in the
// providers of its options:
//
//	pub const provider = laravel.ServiceProvider{
//		name:     'inspire'
//		register: fn (mut app laravel.Registrar) {
//			app.singleton[Quotes](new_quotes)
//			app.web_routes(routes)
//		}
//	}
//
// All three functions are optional. Laravel calls them in this order:
//
//  1. config runs on every provider, to set the package's defaults in the
//     configuration. The application's own configure runs afterwards, so
//     its settings override a package's.
//  2. register runs on every provider, to register services, routes,
//     middleware, commands, migrations and seeders. The configuration is
//     final by then. Services aren't built yet, so a service that needs
//     another resolves it in its factory, not here.
//  3. boot runs once when the application starts, before it serves a
//     request or runs a command. Use it to check the package's setup: an
//     error stops the application, and names the provider.
//
// Providers run in the order they are listed, and the application's own
// callbacks always run after every provider, so the application can
// replace anything a package registers.
pub struct ServiceProvider {
pub:
	// name identifies the provider in error messages.
	name     string
	config   fn (mut cfg config.Config, mut env config.Env) = unsafe { nil }
	register fn (mut app Registrar)                         = unsafe { nil }
	boot     fn (mut app container.Resolver) !              = unsafe { nil }
}

// Registrar is what a service provider's register function receives, and
// the application's own register callback: the services of the
// application, and the routes, middleware, commands, migrations and
// seeders that a package adds to it.
@[heap]
pub struct Registrar {
mut:
	schedules []ScheduleDefinition
	services   container.Registrar
	web        []RouteFile
	api        []RouteFile
	channels   []fn (mut channel routing.Channels)
	middleware []fn (mut m Middleware, cfg &config.Config)
	commands   []console.Command
	migrations []db.Migration
	seeders    []Seeder
	listeners  []Listener
	views      []fn (mut v view.Config, cfg &config.Config)
	caches     map[string]cache.Store
	mailers    map[string]mail.Transport
	notification_channels []notification.Channel
	slack_actions         []slack.ActionType
	jobs       []queue.Definition
	queue_connections map[string]queue.Connection
	features          []feature.Definition
	feature_stores    map[string]feature.Store
	search_engines    map[string]search.Engine
	workflows         []workflow.Definition
	workflow_stores   map[string]workflow.Store
	social_providers  map[string]social.OAuth2
	error_handlers    []web.Errors
	bare              []RouteFile
	assets            map[string]map[string]string
	ticks             []Tick
	log_handlers      []fn (next log.Handler) log.Handler
	session_stores    map[string]session.Store
	// app is set while the application's own register runs, after the
	// providers'.
	app bool
	// problems are the mistakes found while the current provider
	// registered.
	problems []string
}

// config is the application's final configuration, after every provider's
// config and the application's configure have run.
pub fn (r &Registrar) config() &config.Config {
	return r.services.config()
}

// env reads the application's environment. Read and check a service's
// settings here, while the application starts, so that a missing or
// invalid variable stops it with the others:
//
//	mut env := app.env()
//	key := env.require('STRIPE_KEY')
//	app.singleton[Stripe](fn [key] (mut app container.Resolver) !&Stripe {
//		return stripe.new(key)
//	})
pub fn (r &Registrar) env() &config.Env {
	return r.services.env()
}

// is_bound reports whether a service is registered as T.
pub fn (mut r Registrar) is_bound[T]() bool {
	return r.services.is_bound[T]()
}

// instance registers a finished service, for one that needs nothing from
// your configuration or other services: `app.instance(&Pricing{rate: 0.07})`.
pub fn (mut r Registrar) instance[T](service &T) {
	r.services.instance[T](service)
}

// instance_as registers a finished service under the interface I.
pub fn (mut r Registrar) instance_as[I](service I) {
	r.services.instance_as[I](service)
}

// singleton registers a factory that runs the first time something asks
// for the service. The container shares what it builds from then on. If
// the factory fails, the code that asked gets the error, and the next
// resolution runs the factory again.
pub fn (mut r Registrar) singleton[T](factory fn (mut app container.Resolver) !&T) {
	r.services.singleton[T](factory)
}

// singleton_as registers a singleton under the interface I, so code can
// ask for the contract without naming its implementation.
pub fn (mut r Registrar) singleton_as[I](factory fn (mut app container.Resolver) !I) {
	r.services.singleton_as[I](factory)
}

// bind registers a factory that runs every time something asks for the
// service, inside the request that asks.
pub fn (mut r Registrar) bind[T](factory fn (mut app container.Resolver) !&T) {
	r.services.bind[T](factory)
}

// bind_as registers a service under the interface I that is built every
// time something asks for it.
pub fn (mut r Registrar) bind_as[I](factory fn (mut app container.Resolver) !I) {
	r.services.bind_as[I](factory)
}

// singleton_struct registers T as a singleton that the container builds
// from its fields marked `@[container.Inject]`.
pub fn (mut r Registrar) singleton_struct[T]() {
	r.services.singleton_struct[T]()
}

// bind_struct registers T as a service that the container builds from
// its fields marked `@[container.Inject]` every time something asks.
pub fn (mut r Registrar) bind_struct[T]() {
	r.services.bind_struct[T]()
}

// web_routes adds routes to the web group, with its middleware.
pub fn (mut r Registrar) web_routes(routes RouteFile) {
	if routes != unsafe { nil } {
		r.web << routes
	}
}

// api_routes adds routes to the API group, under its prefix.
pub fn (mut r Registrar) api_routes(routes RouteFile) {
	if routes != unsafe { nil } {
		r.api << routes
	}
}

// bare_routes adds routes with no prefix and without the web or api
// middleware, beside Routes.bare, such as webhooks that use neither
// sessions nor CSRF tokens.
pub fn (mut r Registrar) bare_routes(routes RouteFile) {
	if routes != unsafe { nil } {
		r.bare << routes
	}
}

// assets publishes a package's files, such as its stylesheets and
// scripts, at /vendor/<namespace>/, by their paths inside the namespace:
//
//	app.assets('inspire', {
//		'inspire.css': $embed_file('assets/inspire.css').to_string()
//	})
//
// Views link them with vendor_asset('inspire', 'inspire.css'), and code
// with assets.url(ctx, 'inspire', 'inspire.css'). An application
// replaces a file with its own copy in public/vendor/<namespace>/.
pub fn (mut r Registrar) assets(namespace string, files map[string]string) {
	if namespace == '' || namespace.contains_any('/:.') {
		r.problems << 'the assets namespace "${namespace}" isn\'t a name: use letters, digits, dashes, and underscores'
	} else if files.len == 0 {
		r.problems << 'the assets namespace ${namespace} has no files: give it files, such as ones \$embed_file reads'
	} else if namespace in r.assets {
		r.problems << 'the assets namespace ${namespace} is already taken by another package'
	} else {
		r.assets[namespace] = files.clone()
	}
}

// ticks adds work that runs again and again in the server, each queue
// worker and each long-running command, beside Options.ticks. Start each
// tick's name with the package's (flags:refresh): two ticks of one name
// stop the application.
pub fn (mut r Registrar) ticks(ticks ...Tick) {
	r.ticks << ticks
}

// log_handler wraps the application's log handler, to see or send on what
// it logs, such as errors for a tracker:
//
//	app.log_handler(fn (next log.Handler) log.Handler {
//		return log.new_multi_handler(next, tracker.handler())
//	})
//
// A handler receives the context of each record, so log.request_id reads
// the request's ID. A provider listed later wraps the ones before it, and
// Options.log_handler wraps them all, so it sees each record first.
pub fn (mut r Registrar) log_handler(wrap fn (next log.Handler) log.Handler) {
	if wrap != unsafe { nil } {
		r.log_handlers << wrap
	}
}

// channels registers the callbacks that authorize subscriptions to the
// package's private and presence broadcast channels, beside
// Routes.channels. A package's patterns should start with its name, as
// billing.invoices.{invoice}, and leave Channels.via to the application,
// which chooses the broadcast connection of every channel.
pub fn (mut r Registrar) channels(channels fn (mut channel routing.Channels)) {
	if channels != unsafe { nil } {
		r.channels << channels
	}
}

// middleware changes the middleware lists. The application's own
// middleware function runs after every provider's, so it can remove what
// a package added.
pub fn (mut r Registrar) middleware(change fn (mut m Middleware, cfg &config.Config)) {
	if change != unsafe { nil } {
		r.middleware << change
	}
}

// commands adds console commands.
pub fn (mut r Registrar) commands(commands ...console.Command) {
	r.commands << commands
}

// migrations adds a package's migrations, which migrate runs together
// with the application's, in name order.
pub fn (mut r Registrar) migrations(migrations []db.Migration) {
	r.migrations << migrations
}

// seeders adds a package's seeders. An application's seeder with the same
// name takes a package's place.
pub fn (mut r Registrar) seeders(seeders []Seeder) {
	r.seeders << seeders
}

// schedule adds a package's scheduled tasks, before the application's
// own.
pub fn (mut r Registrar) schedule(define fn (mut s schedule.Schedule)) {
	if define != unsafe { nil } {
		r.schedules << ScheduleDefinition{define}
	}
}

// ScheduleDefinition holds a package's schedule function: V 0.5 copies a
// list of bare function values wrongly when it passes one along.
struct ScheduleDefinition {
	define fn (mut s schedule.Schedule) = unsafe { nil }
}

// views configures the application's views, such as to register a
// package's views under a namespace, or a filter its views use:
//
//	app.views(fn (mut v view.Config, _ &config.Config) {
//		v.namespace('billing', view.Embedded{dir: 'resources/views', files: files})
//	})
pub fn (mut r Registrar) views(configure fn (mut v view.Config, cfg &config.Config)) {
	if configure != unsafe { nil } {
		r.views << configure
	}
}

// cache_store registers a cache store by name, such as a Memcached store,
// for CACHE_STORE, CACHE_FAILOVER_STORES and cache.use to name. The
// built-in stores' names (memory, database, redis, failover and discard)
// are Laravel's, and a name another package took is that package's:
// either stops the application.
pub fn (mut r Registrar) cache_store(name string, store cache.Store) {
	if r.store_name_problem('cache', name, ['memory', 'database', 'redis', 'failover', 'discard'],
		name in r.caches)
	{
		return
	}
	r.caches[name] = store
}

// store_name_problem reports whether name can't name a package's store of
// a kind, and why: it is empty, Laravel's, or another package's. The
// application's own register may replace any.
fn (mut r Registrar) store_name_problem(kind string, name string, laravel []string, taken bool) bool {
	if name == '' || (!r.app && name in laravel) {
		r.problems << 'the ${kind} store name "${name}" is Laravel\'s: give the package\'s store a name of its own'
		return true
	}
	if !r.app && taken {
		r.problems << 'the ${kind} store ${name} is already taken by another package'
		return true
	}
	return false
}

// mailer registers a mailer by name, such as a Postmark transport, for
// MAIL_MAILER, config.mail.failover and mail.use to name.
pub fn (mut r Registrar) mailer(name string, transport mail.Transport) {
	if name == '' {
		r.problems << 'the mailer has no name: give it a name, such as postmark'
		return
	}
	if !r.app && name in r.mailers {
		r.problems << 'the mailer ${name} is already taken by another package'
		return
	}
	r.mailers[name] = transport
}

// notification_channels adds notification channels a package sends on,
// such as Discord, built with notification.channel.
pub fn (mut r Registrar) notification_channels(channels ...notification.Channel) {
	r.notification_channels << channels
}

// slack_actions adds the Slack action types a package's messages carry:
// [slack.register[Refund]()].
pub fn (mut r Registrar) slack_actions(actions ...slack.ActionType) {
	r.slack_actions << actions
}

// jobs adds job types a package dispatches: [queue.job[SyncInvoices]()].
pub fn (mut r Registrar) jobs(definitions ...queue.Definition) {
	r.jobs << definitions
}

// features adds the feature flags a package checks.
pub fn (mut r Registrar) features(flags ...feature.Definition) {
	r.features << flags
}

// session_store registers a session store by name, such as a Memcached
// store, for SESSION_DRIVER to name. The built-in drivers' names (cookie,
// database, file, memory and redis) are Laravel's, and a name another
// package took is that package's: either stops the application. A store
// in Options.session_stores with the same name replaces the package's.
pub fn (mut r Registrar) session_store(name string, store session.Store) {
	if r.store_name_problem('session', name, ['cookie', 'database', 'file', 'memory', 'redis'],
		name in r.session_stores)
	{
		return
	}
	r.session_stores[name] = store
}

// feature_store registers a feature store by name, for FEATURE_STORE to
// name.
pub fn (mut r Registrar) feature_store(name string, store feature.Store) {
	if r.store_name_problem('feature', name, ['database', 'memory'], name in r.feature_stores) {
		return
	}
	r.feature_stores[name] = store
}

// search_engine registers a named search engine that SEARCH_ENGINE can
// select. An engine with the same name in Options.search_engines replaces
// it.
pub fn (mut r Registrar) search_engine(name string, engine search.Engine) {
	if name == '' {
		r.problems << 'the search engine has no name: give it a name, such as algolia'
		return
	}
	if !r.app && name in r.search_engines {
		r.problems << 'the search engine ${name} is already taken by another package'
		return
	}
	r.search_engines[name] = engine
}

// queue_connection registers a queue connection with a driver of its own,
// for QUEUE_CONNECTION and queue.on_connection to name.
pub fn (mut r Registrar) queue_connection(name string, connection queue.Connection) {
	if name == '' {
		r.problems << 'the queue connection has no name: give it a name, such as cloudflare'
		return
	}
	if !r.app && name in r.queue_connections {
		r.problems << 'the queue connection ${name} is already taken by another package'
		return
	}
	r.queue_connections[name] = connection
}

// listeners adds a package's event listeners, which run before the
// application's own: event.listen and event.listen_at_dispatch listeners,
// and listen_queued ones.
pub fn (mut r Registrar) listeners(listeners ...Listener) {
	r.listeners << listeners
}

// merge_seeders returns the packages' seeders that the application
// doesn't replace, then the application's own.
fn merge_seeders(packages []Seeder, own []Seeder) []Seeder {
	mut merged := packages.filter(fn [own] (seeder Seeder) bool {
		return !own.any(it.name == seeder.name)
	})
	merged << own
	return merged
}

// Hooked is how a boot hook ended.
struct Hooked {
mut:
	failed ?IError
}

// run_hook runs a boot hook, and turns a panic into its error.
fn run_hook(hook fn (mut app container.Resolver) !, mut app container.Resolver, mut out Hooked) {
	defer {
		if message := recover() {
			out.failed = error('it panicked: ${message}')
		}
	}
	hook(mut app) or { out.failed = err }
}

// social_provider adds an OAuth2 login provider under name, such as
// gitlab, that social.redirect and social.user take. A provider of that
// name in Options.social_providers replaces it. A provider without a user
// function, an empty name, the name of one of Laravel's providers
// (google, github or microsoft), or a name another package took, is a
// problem that stops the application.
pub fn (mut r Registrar) social_provider(name string, provider social.OAuth2) {
	if name == '' || (!r.app && name in [social.google, social.github, social.microsoft]) {
		r.problems << 'the social provider name "${name}" is Laravel\'s: give the package\'s provider a name of its own'
	} else if !provider.has_user() {
		r.problems << "the social provider ${name} has no user function: set user, such as to social.user_info with the provider's user info URL"
	} else if !r.app && name in r.social_providers {
		r.problems << 'the social provider ${name} is already taken by another package'
	} else {
		r.social_providers[name] = provider
	}
}

// errors customizes how the application reports and renders errors,
// alongside Options.errors, for example to keep a payment form's card
// number out of old input:
//
//	app.errors(web.Errors{
//		ignore:     fn (err IError) bool { return err is CardDeclined }
//		dont_flash: ['card.number', 'card.cvc']
//	})
//
// The application's own Options.errors comes first in rendering: its
// render runs first, and the providers' when it returns none, while its
// respond runs last, on the response the providers' returned. Every
// report hook runs, any ignore that matches keeps an error unreported, and
// every dont_flash field stays out of old input.
pub fn (mut r Registrar) errors(hooks web.Errors) {
	r.error_handlers << hooks
}

// combine_errors returns the application's error handling, after the
// providers', as the Go port's Registrar.errors combines them.
fn combine_errors(provided []web.Errors, own web.Errors) web.Errors {
	if provided.len == 0 {
		return own
	}
	// In the order they were registered: the providers', then the
	// application's own.
	mut all := provided.clone()
	all << own
	mut dont_flash := []string{}
	for i := all.len - 1; i >= 0; i-- {
		dont_flash << all[i].dont_flash
	}
	return web.Errors{
		ignore:     fn [all] (err IError) bool {
			for e in all {
				if e.ignore != unsafe { nil } && e.ignore(err) {
					return true
				}
			}
			return false
		}
		report:     fn [all] (ctx context.Context, err IError) {
			for e in all {
				if e.report != unsafe { nil } {
					e.report(ctx, err)
				}
			}
		}
		// Render asks the application first, so it reads the list
		// backwards.
		render:     fn [all] (r &web.Request, err IError) ?web.Response {
			for i := all.len - 1; i >= 0; i-- {
				e := all[i]
				if e.render != unsafe { nil } {
					if res := e.render(r, err) {
						return res
					}
				}
			}
			return none
		}
		respond:    fn [all] (r &web.Request, res web.Response, err IError) ?web.Response {
			mut out := res
			for e in all {
				if e.respond != unsafe { nil } {
					if adjusted := e.respond(r, out, err) {
						out = adjusted
					}
				}
			}
			return out
		}
		dont_flash: dont_flash
	}
}
