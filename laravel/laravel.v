// Module laravel builds and runs an application from its Options.
module laravel

import context
import os
import laravel.tracing
import laravel.assets
import laravel.broadcast
import laravel.auth
import laravel.cache
import laravel.config
import laravel.console
import laravel.container
import laravel.crypt
import laravel.date
import laravel.db
import laravel.event
import laravel.feature
import laravel.head
import laravel.log
import laravel.lottery
import laravel.httpclient
import laravel.mail
import laravel.notification
import laravel.foundation
import laravel.middleware
import laravel.process
import laravel.queue
import laravel.redis
import laravel.schedule
import laravel.auth.social
import laravel.search
import laravel.workflow
import laravel.slack
import laravel.sms
import laravel.storage
import laravel.routing
import laravel.session
import laravel.vite
import laravel.view
import laravel.web

pub const version = foundation.version

// RouteFile registers the routes in one file, such as routes/web.v.
pub type RouteFile = fn (mut route routing.Router, cfg &config.Config)

pub struct Routes {
pub:
	web        RouteFile = unsafe { nil }
	api        RouteFile = unsafe { nil }
	api_prefix string    = '/api'
	health     string // a GET path answered with 200 before any middleware, such as /up
	// bare registers routes with no prefix and without the web or api
	// middleware, such as webhooks that use neither sessions nor CSRF
	// tokens. The global middleware still runs.
	bare RouteFile = unsafe { nil }
	// channels registers the callbacks that authorize subscriptions to
	// private and presence broadcast channels. Browsers authorize at POST
	// /broadcasting/auth, which runs the web middleware.
	channels fn (mut channel routing.Channels) = unsafe { nil }
}

// Middleware lists the middleware the kernel runs: global on every request
// before routing, web and api on the routes in routes/web.v and routes/api.v.
pub struct Middleware {
pub mut:
	global []web.Middleware
	web    []web.Middleware
	api    []web.Middleware
	// proxies lists the IP addresses and networks (10.0.0.0/8) of the
	// reverse proxies whose X-Forwarded-For, -Proto and -Host headers the
	// application believes, or "*" for whichever proxy calls it. On
	// Laravel Cloud it is "*"; otherwise none are trusted, and the headers
	// are removed.
	proxies []string
}

// replace swaps each middleware of replacement's type, in the global
// middleware and the web and api groups, for replacement, in its place:
//
//	m.replace(middleware.ValidateCSRFToken{except: ['webhooks/*']})
pub fn (mut m Middleware) replace(replacement web.Middleware) {
	web.replace_in(mut m.global, replacement)
	web.replace_in(mut m.web, replacement)
	web.replace_in(mut m.api, replacement)
}

// remove takes every middleware of the types given out of the global
// middleware and the web and api groups: m.remove(middleware.ConvertEmptyStrings{}).
pub fn (mut m Middleware) remove(kinds ...web.Middleware) {
	web.remove_from(mut m.global, ...kinds)
	web.remove_from(mut m.web, ...kinds)
	web.remove_from(mut m.api, ...kinds)
}

pub type ServicesBuilder = fn (env &config.Env, app &foundation.App) context.Any

// build_services adapts your services constructor, such as services.new.
pub fn build_services[T](f fn (env &config.Env, app &foundation.App) T) ServicesBuilder {
	return fn [f] [T](env &config.Env, app &foundation.App) context.Any {
		s := &T{
			...f(env, app)
		}
		return context.Any(s)
	}
}

// Options describes an application; nothing runs until it is built.
pub struct Options {
pub:
	root       string            // the application's directory; found from the working directory when empty
	env        map[string]string // variables that override the environment (tests)
	testing    bool              // read .env.testing before .env
	configure  fn (mut cfg config.Config, mut env config.Env) = unsafe { nil }
	routes     Routes
	middleware fn (mut m Middleware, cfg &config.Config) = unsafe { nil }
	commands   []console.Command
	// providers lists the service providers of the packages the
	// application uses, in the order they run.
	providers []ServiceProvider
	// register registers the application's own services in the service
	// container. It runs after every provider's register, so it can
	// replace a package's service.
	register fn (mut app Registrar) = unsafe { nil }
	// booted runs once when the application starts, after every
	// provider's boot. It may resolve a service, so that one that can't
	// be built stops the application before it serves.
	booted fn (mut app container.Resolver) ! = unsafe { nil }
	// services builds your typed Services struct, the simplest way to
	// share what your application builds once: services.from(ctx).
	services   ServicesBuilder = unsafe { nil }
	// drivers lists the database drivers the application compiles in, such
	// as sqlite.driver. DATABASE_URL picks one by its scheme.
	drivers    []db.Driver
	migrations []db.Migration
	// schema holds the schema dumps that schema:dump writes, by file name,
	// typically embedded in the binary by database/schema as schema.dumps.
	// A dump is named for its connection, such as default-schema.sql, and
	// a .dump file takes the place of a .sql file for the same connection.
	// migrate loads a connection's dump into a database that has run no
	// migrations, before the migrations that are still pending. A
	// connection without a dump here reads its dump from database/schema
	// on disk.
	schema  map[string]string
	seeders []Seeder
	// listeners registers the application's event listeners (typically
	// listeners.all), which run after any that packages register:
	//
	//	listeners: [event.listen(send_receipt), event.listen_at_dispatch(reserve_stock),
	//		laravel.listen_queued(queue_invoice)]
	listeners []Listener
	// ticks run again and again in the server, each queue worker and each
	// long-running command that asks for them: laravel.Tick.
	ticks []Tick
	// schedule registers the application's scheduled tasks, which
	// schedule:run runs when they're due, after any that packages
	// register:
	//
	//	schedule: fn (mut s schedule.Schedule) {
	//		s.command('emails:send').daily_at('13:00')
	//	}
	schedule fn (mut s schedule.Schedule) = unsafe { nil }
	// http changes the client that httpclient sends through: it gets
	// Laravel's and returns the one to use, such as with a timeout or
	// hooks. Build on the client given, so test fakes still answer.
	http fn (client httpclient.Client) httpclient.Client = unsafe { nil }
	// users registers the auth.Users of each user type that differs from
	// auth.ModelUsers, such as one that leaves out suspended accounts:
	//
	//	users: [laravel.users[models.User](models.ActiveUsers{})]
	users []UserProvider
	// logger receives request logs, reported errors and what the
	// application and its database connections log. Without one, the
	// application builds a logger from the channels LOG_CHANNEL lists.
	logger &log.Logger = unsafe { nil }
	// log_handler wraps the application's handler, to send logs elsewhere
	// as well:
	//
	//	log_handler: fn (next log.Handler, env &config.Env) log.Handler {
	//		return log.new_multi_handler(next, tracker.handler())
	//	}
	//
	// Go's returns an error too; V can't compile a function type that
	// returns an interface's result here, so a setting it reads is checked
	// through env as any other.
	log_handler fn (next log.Handler, env &config.Env) log.Handler = unsafe { nil }
	// views holds the application's views, by their paths inside
	// resources/views, such as users/index.html: typically the files that
	// resources embeds as resources.views. Without them, views are read
	// from resources/views. In debug mode they are read from disk when it's
	// there, so an edited view shows without a rebuild.
	views map[string]string
	// with_views configures the views: data every view shares, packages'
	// namespaces, and filters and functions of your own. It runs after the
	// packages' providers configure theirs.
	with_views fn (mut v view.Config, cfg &config.Config) = unsafe { nil }
	// cache replaces the application's default cache store with a store of
	// your own; CACHE_STORE names it otherwise.
	cache ?cache.Store
	// cache_stores registers more cache stores by name, such as a Memcached
	// store, for CACHE_STORE, CACHE_FAILOVER_STORES and cache.use to name.
	cache_stores map[string]cache.Store
	// mailers registers more mailers by name, such as a Postmark
	// transport, for MAIL_MAILER, config.mail.failover and mail.use to
	// name. One named log or resend replaces Laravel's.
	mailers map[string]mail.Transport
	// notification_channels adds notification channels, such as Discord,
	// built with notification.channel.
	notification_channels []notification.Channel
	// slack_actions lists the Slack action types the application's
	// messages carry, so a click runs one: [slack.register[Refund]()].
	slack_actions []slack.ActionType
	// jobs lists the job types the application dispatches and its workers
	// run: [queue.job[jobs.ProcessPodcast]()].
	jobs []queue.Definition
	// queue_connections adds queue connections with drivers of their own,
	// or replaces those config.queue names.
	queue_connections map[string]queue.Connection
	// features lists the application's feature flags, so they can be
	// checked and feature:purge --except-defined knows them.
	features []feature.Definition
	// feature_store keeps the features' values in a store of your own;
	// FEATURE_STORE names one otherwise.
	feature_store ?feature.Store
	// searchable lists each model type that search.query searches, such
	// as search.searchable[models.Post](). Laravel reads each model's
	// search attributes and keeps its index in sync after model writes. A
	// listed type without search attributes, or with an option Laravel
	// doesn't know, stops the application from starting.
	searchable []search.Searchable
	// search_engines registers search engines of your own by name.
	// SEARCH_ENGINE selects one, and one named meilisearch, typesense,
	// turbopuffer or discard replaces Laravel's.
	search_engines map[string]search.Engine
	// search_embedder embeds the text of searchable models that Laravel
	// embeds when they sync, and the terms of semantic and hybrid
	// searches. Set it to a search.Embedder that calls your embedding
	// provider.
	search_embedder ?search.Embedder
	// workflows registers each workflow type the application starts, such
	// as workflow.define[workflows.OnboardUser](), so workers can resolve
	// a run by its workflow's name.
	workflows []workflow.Definition
	// workflow_store keeps the application's workflow runs in a store of
	// its own. None uses the store WORKFLOW_STORE names.
	workflow_store ?workflow.Store
	// social_providers adds social.OAuth2 login providers under the names
	// that social.redirect and social.user take, such as gitlab:
	//
	//	social_providers: {
	//		'gitlab': social.OAuth2{
	//			authorize_url: 'https://gitlab.com/oauth/authorize'
	//			token_url:     'https://gitlab.com/oauth/token'
	//			scopes:        ['openid', 'profile', 'email']
	//			client_id:     os.getenv('GITLAB_CLIENT_ID')
	//			client_secret: os.getenv('GITLAB_CLIENT_SECRET')
	//			user:          social.user_info('https://gitlab.com/oauth/userinfo')
	//		}
	//	}
	//
	// One named like a package's replaces the package's, and one named
	// google, github or microsoft replaces Laravel's. A provider without a
	// user function stops the application.
	social_providers map[string]social.OAuth2
	// head is the <head> metadata every page starts from: its defaults, and
	// the head of the error pages. Routes add theirs with with_head, and
	// handlers with head.merge.
	head head.Config
	// query_listener runs after every query that completes without an
	// error, on every connection, with what ran and how long it took: to
	// log slow queries, for example.
	query_listener db.Listener = unsafe { nil }
	// tracer exports traces instead of the OTLP exporter that the OTEL_*
	// variables describe, such as a tracing.Provider with a memory
	// exporter in a test. One with a shutdown method is shut down when the
	// application closes.
	tracer ?tracing.Tracer
	// session_stores adds session stores by name, such as a Memcached
	// store, for SESSION_DRIVER to name; one with the name of a built-in
	// driver, such as file, replaces it.
	session_stores map[string]session.Store
	// lottery decides the application's lottery draws, such as the one
	// that prunes expired sessions, in place of chance: tests pass
	// lottery.always_win or lottery.fix(true, false).
	lottery ?lottery.Results
	// errors customizes how the application reports and renders errors:
	// hooks that ignore some, send them to an error tracker, render a
	// response of their own or change every error response, and input
	// fields that are never flashed as old input.
	errors web.Errors
}

// services_of reads your application's services from a request or context:
// `services.from(r)` calls it with your Services type.
pub fn services_of[T](ctx context.Context) ?&T {
	return foundation.services_of[T](ctx)
}

// Application is a built application, ready to serve or run commands.
@[heap]
pub struct Application {
pub mut:
	app      &foundation.App = unsafe { nil }
	table    &routing.Table  = unsafe { nil }
	health     string
	commands   []console.Command
	migrations []db.Migration
	seeders    []Seeder
	drivers    []db.Driver
	schema     map[string]string
	head       head.Config
	// logger is the application's logger.
	logger &log.Logger = unsafe { nil }
	// reload_streams are the reload streams the server keeps open.
	reload_streams &ReloadStreams = &ReloadStreams{}
	// ticks run in the server, the queue workers and the long-running
	// commands that ask for them.
	ticks []Tick
	// schedule holds the application's scheduled tasks.
	schedule &schedule.Schedule = unsafe { nil }
	// searcher holds the searchable models, when the application could
	// build it.
	searcher ?&search.Searcher
	// web_middleware is the web group's middleware, which a test client
	// reads to seed a session.
	web_middleware []web.Middleware
	// view_namespaces are the namespaces of views that vendor:publish
	// copies from.
	view_namespaces map[string]view.Source
mut:
	// serving is the server's host while it serves, which its requests
	// carry.
	serving ?Host
	// proxies are the reverse proxies whose forwarded headers requests
	// believe.
	proxies web.Proxies
	// tracer traces the application's requests, commands and jobs, or is
	// none when it exports no traces.
	tracer ?tracing.Tracer
	logs    &LogOutputs     = unsafe { nil }
	handler web.Handler     = unsafe { nil } // global middleware around the router
	base    context.Context = context.background() // carries the app; shared by every request
	dotenv  map[string]string
	redis   &redis.Connections = unsafe { nil }
}

// StartupError lists every problem found while building the application.
pub struct StartupError {
	Error
pub:
	problems []string
}

pub fn (e StartupError) msg() string {
	return 'The application could not start:\n' + e.problems.map('  - ${it}').join('\n')
}

// find_root walks up from the working directory to the directory that
// holds v.mod, so commands and tests work from any subdirectory. Without
// a v.mod, it is the working directory.
pub fn find_root() string {
	start := os.getwd()
	mut dir := start
	for {
		if os.is_file(os.join_path(dir, 'v.mod')) {
			return dir
		}
		parent := os.dir(dir)
		if parent == dir || parent == '' || parent == '.' {
			return start
		}
		dir = parent
	}
	return start
}

// test_fallbacks are the variables a test's application gets when neither
// the environment nor the test sets them, as the Go port's testFallbacks.
const test_fallbacks = {
	'APP_DEBUG':            'true'
	'BCRYPT_ROUNDS':        '4'
	'BROADCAST_CONNECTION': 'discard'
	'CACHE_STORE':          'memory'
	'FEATURE_STORE':        'memory'
	'INERTIA_SSR':          'false'
	'MAIL_MAILER':          'log'
	'OTEL_SDK_DISABLED':    'true'
	'QUEUE_CONNECTION':     'sync'
	'SESSION_DRIVER':       'memory'
	'SMS_SENDER':           'log'
	'WORKFLOW_STORE':       'memory'
}

// new builds the application and checks it. Problems such as invalid
// environment variables or conflicting routes are all reported together.
//
// The application is put together in this order: the configuration (each
// provider's config, then the application's configure), the framework's
// own services, each provider's register, the application's register, the
// checks, each provider's boot, and the application's booted.
pub fn new(opts Options) !&Application {
	root := if opts.root != '' { os.real_path(opts.root) } else { find_root() }
	mut env := if opts.testing { config.read_testing_env(root) } else { config.read_env(root) }
	env.with(opts.env)
	if opts.testing && env.lookup('APP_KEY') == none {
		// A test encrypts with a key of its own when the application sets
		// none, as the Go port's tests do.
		env.with({
			'APP_KEY': crypt.generate_key(.aes_256_cbc)
		})
	}
	if opts.testing {
		// A test gets fast, in-memory stores and the log mailer and texter
		// for what neither the environment nor the test sets, as the Go
		// port's laraveltest does; hashing, slow on purpose, uses bcrypt's
		// fewest rounds.
		for name, value in test_fallbacks {
			if env.lookup(name) == none {
				env.with({
					name: value
				})
			}
		}
	}
	mut cfg := config.from_env(mut env)
	// Paths resolve against APP_BASE_PATH, which is relative to the
	// directory that holds .env.
	if !os.is_abs_path(cfg.app.base_path) {
		cfg.app.base_path = os.join_path(root, cfg.app.base_path)
	}
	cfg.app.base_path = os.norm_path(cfg.app.base_path)
	for provider in opts.providers {
		if provider.config != unsafe { nil } {
			provider.config(mut cfg, mut env)
		}
	}
	if opts.configure != unsafe { nil } {
		opts.configure(mut cfg, mut env)
	}
	base_path := cfg.app.base_path
	mut app := &foundation.App{
		config: cfg
		env:    env
		root:   root
	}
	app.container = container.new(&app.config, env)
	users_by, users_problems := users_by_type(opts.users)
	app.users = users_by
	// The build's manifest is read once in production, and again when it
	// changes in debug mode, as the Go port's.
	app.assets = vite.new(os.join_path(base_path, 'public'))
	app.assets.cache = !app.config.app.debug
	mut registrar := &Registrar{
		services: app.container.registrar()
	}

	// The framework's own services come first, so a provider or the
	// application can replace one.
	registrar.services.instance[date.Clock](date.new_clock())
	mut logger := opts.logger
	mut log_outputs := &LogOutputs{}
	mut log_problems := []string{}
	if logger == unsafe { nil } {
		logger, log_outputs, log_problems = new_logger(&app.config, base_path)
	}
	// The logger writes through the log handlers that providers register
	// later, and the application's, which wraps theirs, since the
	// database's logger is made before them.
	base_handler := logger.handler()
	late_handler, log_slot := log.new_late_handler(base_handler)
	logger = log.new(late_handler)
	settings := database_settings(app.config.database, opts.drivers, base_path, logger, opts.query_listener)
	mut database_problems := db.check(settings)
	if app.config.database.default != '' && settings.default !in settings.connections {
		database_problems << 'db: DB_CONNECTION is set to "${settings.default}", but no connection has that name'
	}
	if database_problems.len == 0 && settings.connections.len > 0 {
		registrar.services.instance[db.Database](db.open(settings)!)
	}

	mut names := map[string]bool{}
	mut provider_problems := []string{}
	for provider in opts.providers {
		if provider.name == '' {
			provider_problems << 'providers: every service provider needs a name'
			continue
		}
		if provider.name in names {
			provider_problems << 'providers: `${provider.name}` is listed twice'
		}
		names[provider.name] = true
		registrar.services.provider = provider.name
		registrar.problems = []
		if provider.register != unsafe { nil } {
			provider.register(mut registrar)
		}
		for problem in registrar.problems {
			provider_problems << 'laravel: the provider `${provider.name}`: ${problem}'
		}
	}
	registrar.services.provider = ''
	registrar.problems = []
	registrar.app = true
	if opts.register != unsafe { nil } {
		opts.register(mut registrar)
	}
	for problem in registrar.problems {
		provider_problems << 'laravel: Options.register: ${problem}'
	}
	mut handler := base_handler
	for wrap in registrar.log_handlers {
		handler = wrap(handler)
	}
	if opts.log_handler != unsafe { nil } {
		handler = opts.log_handler(handler, env)
	}
	// Every record is an event of its context's span, once, outside the
	// channels and the log handlers, as the Go port's spanEvents.
	mut span_events := SpanEvents{
		inner: handler
	}
	if opts.logger == unsafe { nil } && app.config.log.levels.len > 0 {
		span_events = SpanEvents{
			...span_events
			base:      min_base_level(&app.config)
			overrides: app.config.log.levels.clone()
		}
	}
	log_slot.set(span_events)
	social_providers, social_problems := social_drivers(registrar.social_providers, opts.social_providers)
	provider_problems << social_problems

	views_dir := os.join_path(base_path, 'resources', 'views')
	mut views := view.Config{
		app: if opts.views.len > 0 {
			view.Source(view.Embedded{
				dir:   views_dir
				files: opts.views
			})
		} else {
			view.Source(views_dir)
		}
	}
	views.namespace('laravel', view.Embedded{
		dir:   '<laravel>'
		files: laravel_views()
	})
	for configure in registrar.views {
		configure(mut views, &app.config)
	}
	if opts.with_views != unsafe { nil } {
		opts.with_views(mut views, &app.config)
	}
	view_namespaces := views.namespaces()
	app.views = foundation.Views(view.new(views, &app.config))

	mut cache_stores := registrar.caches.clone()
	for name, own in opts.cache_stores {
		cache_stores[name] = own
	}
	redis_connections := redis.new(app.config.redis)
	caches, cache_problems := app_caches(&app.config, settings, redis_connections, cache_stores,
		opts.cache)
	disks, storage_problems := storage.open_disks(app.config.filesystems, base_path, logger.in_package('laravel/storage'))
	mailers, mail_problems := app_mailers(&app.config, logger, base_path, disks.with_urls(),
		registrar.mailers, opts.mailers)
	mut all_listeners := registrar.listeners.clone()
	all_listeners << opts.listeners
	mut jobs := registrar.jobs.clone()
	jobs << opts.jobs
	jobs << queued_jobs(all_listeners)
	jobs << mail.delivery_job()
	jobs << notification.delivery_job()
	jobs << sms.delivery_job()
	jobs << slack.action_job()
	jobs << queue.job[DeliverBroadcast]()
	jobs << queue.job[search.SearchSync]()
	jobs << queue.job[workflow.AdvanceRun]()
	mut slack_actions := registrar.slack_actions.clone()
	slack_actions << opts.slack_actions
	bot, slack_problems := slack.new(
		actions: slack_actions
		queue:   slack.queue_action
		logger:  logger.in_package('laravel/slack')
	)
	broadcaster, broadcast_problems := new_broadcaster(&app.config, logger)
	mut searcher := ?&search.Searcher(none)
	mut search_problems := []string{}
	if built := new_searcher(&app.config, registrar.search_engines, opts) {
		searcher = built
	} else {
		search_problems = err.msg().split('\n')
	}
	mut workflow_definitions := registrar.workflows.clone()
	workflow_definitions << opts.workflows
	workflows, workflow_problems := app_workflows(&app.config, settings, workflow_definitions,
		registrar.workflow_stores, opts.workflow_store, logger)
	texter, sms_problems := sms.new(
		config: app.config.sms
		queue:  sms.queue_delivery
		logger: logger.in_package('laravel/sms')
	)
	mut channels := [
		sms.channel().on_connection(app.config.sms.queue_connection).on_queue(app.config.sms.queue),
		slack.channel(),
	]
	channels << registrar.notification_channels
	channels << opts.notification_channels
	notifier, notification_problems := notification.new(
		mailer:   mailers.mailer()
		channels: channels
		queue:    notification.queue_delivery
	)
	mut feature_flags := registrar.features.clone()
	feature_flags << opts.features
	features, feature_problems := app_features(&app.config, settings, feature_flags, registrar.feature_stores,
		opts.feature_store)
	queued, queue_problems := app_queue(&app.config, settings, redis_connections, logger, caches,
		jobs, registrar.queue_connections, opts.queue_connections)

	mut session_stores := registrar.session_stores.clone()
	for name, own in opts.session_stores {
		session_stores[name] = own
	}
	store, store_problem := session_store(&app.config, base_path, settings, redis_connections,
		session_stores)
	mut m := Middleware{
		global: [web.Middleware(middleware.SecurityHeaders{}), middleware.TrustHosts{},
			middleware.HandleCORS{}, middleware.PreventRequestsDuringMaintenance{},
			middleware.SpoofMethods{}, middleware.TrimStrings{}, middleware.ConvertEmptyStrings{}]
		web:    [web.Middleware(middleware.EncryptCookies{}), middleware.StartSession{
			store: store
		}, middleware.ValidateCSRFToken{}]
	}
	if app.config.app.cloud {
		m.proxies = ['*']
	}
	for change in registrar.middleware {
		change(mut m, &app.config)
	}
	if opts.middleware != unsafe { nil } {
		opts.middleware(mut m, &app.config)
	}
	mut proxies := web.Proxies{}
	if parsed := web.parse_proxies(...m.proxies) {
		proxies = parsed
	} else {
		provider_problems << 'laravel: Middleware.proxies: ${err.msg()}'
	}
	// An unknown driver is fine once the application has replaced
	// StartSession with one that has a store of its own.
	if store_problem != '' && keeps_cookie_sessions(m) {
		provider_problems << store_problem
	}

	mut web_files := registrar.web.clone()
	if opts.routes.web != unsafe { nil } {
		web_files << opts.routes.web
	}
	mut api_files := registrar.api.clone()
	if opts.routes.api != unsafe { nil } {
		api_files << opts.routes.api
	}
	mut router := routing.new_router()
	for routes in web_files {
		mut group := router.middleware(...m.web).labelled('web')
		routes(mut group, &app.config)
	}
	prefix := '/' + opts.routes.api_prefix.trim('/')
	for routes in api_files {
		mut group := router.prefix(prefix).middleware(...m.api).json().labelled('api')
		routes(mut group, &app.config)
	}
	if api_files.len > 0 {
		// A path under the prefix that matches no route is a JSON 404, as
		// the errors of matched API routes are. A fallback of the
		// application's own comes first.
		mut api := router.prefix(prefix).middleware(...m.api).json().labelled('api')
		api.fallback(fn (mut r web.Request) web.Response {
			return web.abort(404)
		})
	}
	mut bare_files := registrar.bare.clone()
	if opts.routes.bare != unsafe { nil } {
		bare_files << opts.routes.bare
	}
	for routes in bare_files {
		mut group := router.middleware()
		routes(mut group, &app.config)
	}
	mut channel_routes := registrar.channels.clone()
	if opts.routes.channels != unsafe { nil } {
		channel_routes << opts.routes.channels
	}
	if channel_routes.len > 0 {
		mut broadcast_channels := routing.new_channels()
		for routes in channel_routes {
			routes(mut broadcast_channels)
		}
		mut group := router.middleware(...m.web).labelled('web')
		group.post('/broadcasting/auth', broadcast_channels.authorize)
	}
	mount_disks(mut router, app.config.filesystems)
	// The resume endpoint is outside the web middleware, so webhooks can
	// post to it without a CSRF token.
	if workflow_definitions.len > 0 {
		workflow.routes(mut router)
	}
	mut table := router.table()
	public := os.join_path(base_path, 'public')
	if os.is_dir(public) {
		table.serve_public(public)
	}
	vendor_assets := assets.new(registrar.assets, public)
	if registrar.assets.len > 0 {
		table.serve_vendor(fn [vendor_assets] (r &web.Request) ?web.Response {
			return vendor_assets.serve(r)
		})
	}

	commands, command_problems := check_commands(registrar.commands, opts.commands, builtin_commands())
	mut migrations := registrar.migrations.clone()
	migrations << opts.migrations
	seeders := merge_seeders(registrar.seeders, opts.seeders)

	mut problems := env.problems()
	problems << log_problems
	problems << table.compile()
	problems << auth.check_pages(fn [table] (name string) ?string {
		return table.lookup(name)
	})
	problems << database_problems
	problems << provider_problems
	problems << feature_problems
	problems << users_problems
	problems << cache_problems
	problems << mail_problems
	problems << notification_problems
	problems << sms_problems
	problems << broadcast_problems
	problems << search_problems
	problems << slack_problems
	problems << storage_problems
	problems << queue_problems
	problems << workflow_problems
	problems << check_listeners(all_listeners, queued)
	mut ticks := registrar.ticks.clone()
	ticks << opts.ticks
	problems << check_ticks(ticks)
	problems << db.check_migrations(migrations)
	problems << check_seeders(seeders)
	problems << command_problems
	mut command_names := map[string]bool{}
	for c in builtin_commands() {
		command_names[c.name()] = true
	}
	for c in commands {
		command_names[c.name()] = true
	}
	mut command_list := command_names.keys()
	command_list.sort()
	mut holder := &AppHolder{}
	tasks := build_schedule(&app.config, caches.default_cache, logger, base_path, command_list, mut holder,
		registrar.schedules, opts.schedule)
	problems << tasks.check()
	if problems.len > 0 {
		log_outputs.close()
		return StartupError{
			problems: problems
		}
	}

	app.routes = fn [table] (name string) ?foundation.NamedRoute {
		uri := table.lookup(name)?
		return foundation.NamedRoute{
			uri:    uri
			domain: table.lookup_domain(name)
		}
	}
	if opts.services != unsafe { nil } {
		app.services = opts.services(env, app)
	}
	// Syncing searchable models' indexes comes before the packages' and
	// the application's listeners, as the Go port's.
	mut bound := []event.Listener{}
	if s := searcher {
		bound << s.listeners()
	}
	bound << bind_listeners(all_listeners)
	mut events := event.new(bound)
	events.broadcasting()
	app.events = events
	mut bg := log.with_logger(context.background(), logger)
	error_hooks := &web.Errors{
		...combine_errors(registrar.error_handlers, opts.errors)
	}
	bg = web.with_errors(bg, error_hooks)
	bg = assets.with_assets(bg, vendor_assets)
	tracer := start_tracing(&app.config, logger, opts.tracer)
	if t := tracer {
		bg = tracing.with_tracer(bg, t)
	}
	bg = log.with_reporter(bg, &log.Reporter{
		fault:  web.is_fault
		ignore: error_hooks.ignore
		report: error_hooks.report
	})
	if results := opts.lottery {
		bg = lottery.with_results(bg, results)
	}
	bg = cache.with_caches(bg, caches)
	bg = mail.with_mailers(bg, mailers)
	bg = notification.with_notifier(bg, notifier)
	bg = sms.with_texter(bg, texter)
	bg = broadcast.with_broadcaster(bg, broadcaster)
	if s := searcher {
		bg = search.with_searcher(bg, s)
	}
	bg = workflow.with_workflows(bg, workflows)
	bg = social.with_drivers(bg, social_providers)
	bg = slack.with_bot(bg, bot)
	bg = redis.with_connections(bg, redis_connections)
	mut http_client := httpclient.new(
		base_path:  base_path
		logger:     logger.in_package('laravel/httpclient')
		user_agent: 'Laravel-V/' + version
	)
	if opts.http != unsafe { nil } {
		http_client = opts.http(http_client)
	}
	bg = httpclient.with_client(bg, http_client)
	bg = storage.with_disk(bg, disks.with_urls())
	bg = queue.with_queue(bg, queued)
	bg = feature.with_features(bg, features)
	bg = process.with_runner(bg, process.new(base_path: base_path, logger: logger.in_package('laravel/process')))
	bg = context.with_value(bg, background_key, context.Any(&BackgroundGroup{}))
	base := foundation.with_app(bg, app)
	app.container.use_context(base)
	disks.in_application(base)

	// Booting builds no service by itself: each is built the first time
	// something asks for it. A boot hook that resolves one checks it now.
	mut resolver := app.container.resolver(base)
	for provider in opts.providers {
		if provider.boot != unsafe { nil } {
			mut hooked := Hooked{}
			run_hook(provider.boot, mut resolver, mut hooked)
			if failed := hooked.failed {
				log_outputs.close()
				return StartupError{
					problems: ['booting `${provider.name}` failed: ${failed.msg()}']
				}
			}
		}
	}
	if opts.booted != unsafe { nil } {
		mut hooked := Hooked{}
		run_hook(opts.booted, mut resolver, mut hooked)
		if failed := hooked.failed {
			log_outputs.close()
			return StartupError{
				problems: ['booting the application failed: ${failed.msg()}']
			}
		}
	}

	mut application := &Application{
		base:       base
		app:        app
		table:      table
		health:     opts.routes.health
		commands:   commands
		migrations: migrations
		seeders:    seeders
		drivers:    opts.drivers
		schema:     opts.schema
		head:       opts.head
		proxies:    proxies
		tracer:     tracer
		ticks:      ticks
		schedule:   tasks
		handler:    web.through(fn [table] (mut r web.Request) web.Response {
			return table.dispatch(mut r)
		}, m.global)
		dotenv:     env.dotenv()
		logger:     logger
		logs:       log_outputs
		redis:      redis_connections
		searcher:   searcher
		view_namespaces: view_namespaces
		web_middleware:  m.web.clone()
	}
	holder.app = application
	return application
}

// session_store returns the store SESSION_DRIVER names, or none for the
// cookie driver, and what is wrong with it.
fn session_store(cfg &config.Config, root string, settings db.Settings, connections &redis.Connections, stores map[string]session.Store) (?session.Store, string) {
	s := cfg.session
	if store := stores[s.driver] {
		return store, ''
	}
	match s.driver {
		'cookie' {
			return none, ''
		}
		'database' {
			if settings.connections.len == 0 {
				return none, 'laravel: SESSION_DRIVER is set to database, but the application has no database: set DATABASE_URL'
			}
			if s.connection != '' && s.connection !in settings.connections {
				return none, 'laravel: SESSION_CONNECTION is set to "${s.connection}", but no database connection has that name'
			}
			return session.Store(session.new_database_store(s.connection, s.table, s.lifetime)), ''
		}
		'file' {
			return session.Store(session.new_file_store(os.join_path(root, 'storage', 'framework',
				'sessions'), s.lifetime)), ''
		}
		'memory' {
			return session.Store(session.new_memory_store(s.lifetime)), ''
		}
		'redis' {
			mut all := unsafe { connections }
			client := all.client(if s.connection != '' { s.connection } else { 'default' }) or {
				return none, "laravel: SESSION_DRIVER is set to redis, but SESSION_CONNECTION can't be used: ${err.msg()}"
			}
			return session.Store(redis.new_session_store(client, cfg.cache.prefix, s.lifetime)), ''
		}
		else {
			mut names := ['cookie', 'file', 'database', 'redis', 'memory']
			mut own := stores.keys()
			own.sort()
			names << own
			listed := names[..names.len - 1].join(', ') + ', or ' + names.last()
			return none, 'laravel: SESSION_DRIVER is set to "${s.driver}", which isn\'t a session driver: use ${listed}, or replace the StartSession middleware with one that has your store'
		}
	}
}

// keeps_cookie_sessions reports whether the middleware still has a
// StartSession without a store, which keeps each session in a cookie.
fn keeps_cookie_sessions(m Middleware) bool {
	mut all := m.global.clone()
	all << m.web
	all << m.api
	for mw in all {
		if mw is middleware.StartSession {
			if _ := mw.store {
				continue
			}
			return true
		}
	}
	return false
}

// container is the application's service container.
pub fn (a &Application) container() &container.Container {
	return a.app.container
}

// use_context makes ctx the context that every request and command of
// the application starts from. It is for test harnesses, which put the
// application inside a database transaction.
pub fn (mut a Application) use_context(ctx context.Context) {
	a.base = ctx
}

// close closes the application's idle database connections and its log
// files and Laravel Cloud's log socket.
pub fn (mut a Application) close() {
	a.shut_down_tracing()
	if a.logs != unsafe { nil } {
		a.logs.close()
	}
	if !isnil(a.redis) {
		mut connections := a.redis
		connections.close() or {}
	}
	mut database := db.from(a.base) or { return }
	database.close()
}

// context returns a context carrying the application, for code outside a
// request such as commands and tests.
pub fn (a &Application) context() context.Context {
	return a.base
}

// config is the application's configuration.
pub fn (a &Application) config() &config.Config {
	return &a.app.config
}

// routes lists the registered routes, for route:list.
pub fn (a &Application) routes() []&routing.Route {
	return a.table.routes
}

// export_dotenv copies the variables from the .env file into the process's
// environment, so a library that reads the environment itself sees them
// too. A variable the process already has keeps its value.
pub fn (a &Application) export_dotenv() {
	for name, value in a.dotenv {
		if _ := os.getenv_opt(name) {
			continue
		}
		os.setenv(name, value, false)
	}
}

// run builds the application and runs the command named on the command
// line, or `serve` when none is named. It exits with an error status when
// the application can't start or the command fails.
pub fn run(opts Options) {
	mut a := new(opts) or {
		eprintln(err.msg())
		exit(1)
	}
	// The application's logger is the default one, for code that logs
	// without the application's context.
	log.set_default(a.logger)
	a.export_dotenv()
	code := a.call(os.args[1..])
	exit(code)
}

// social_drivers returns the social login providers that packages and
// then the application add, so the application's replace the packages'.
fn social_drivers(packages map[string]social.OAuth2, own map[string]social.OAuth2) (map[string]social.OAuth2, []string) {
	mut drivers := packages.clone()
	mut problems := []string{}
	mut names := own.keys()
	names.sort()
	for name in names {
		provider := own[name] or { continue }
		if !provider.has_user() {
			problems << 'laravel: Options.social_providers["${name}"] has no user function: set user, such as to social.user_info with the provider\'s user info URL'
			continue
		}
		drivers[name] = provider
	}
	return drivers, problems
}
