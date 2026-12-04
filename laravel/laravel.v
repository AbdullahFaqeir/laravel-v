// Module laravel builds and runs an application from its Options.
module laravel

import context
import os
import laravel.config
import laravel.console
import laravel.db
import laravel.foundation
import laravel.middleware
import laravel.routing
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
}

// Middleware lists the middleware the kernel runs: global on every request
// before routing, web and api on the routes in routes/web.v and routes/api.v.
pub struct Middleware {
pub mut:
	global []web.Middleware
	web    []web.Middleware
	api    []web.Middleware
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
	services   ServicesBuilder = unsafe { nil }
	// drivers lists the database drivers the application compiles in, such
	// as sqlite.driver. DATABASE_URL picks one by its scheme.
	drivers    []db.Driver
	migrations []db.Migration
	seeders    []Seeder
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
mut:
	handler web.Handler     = unsafe { nil } // global middleware around the router
	base    context.Context = context.background() // carries the app; shared by every request
	dotenv  map[string]string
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

// new builds the application and checks it. Problems such as invalid
// environment variables or conflicting routes are all reported together.
pub fn new(opts Options) !&Application {
	root := if opts.root != '' { os.real_path(opts.root) } else { find_root() }
	mut env := if opts.testing { config.read_testing_env(root) } else { config.read_env(root) }
	env.with(opts.env)
	mut cfg := config.from_env(mut env)
	if opts.configure != unsafe { nil } {
		opts.configure(mut cfg, mut env)
	}
	mut app := &foundation.App{
		config: cfg
		env:    env
		root:   root
	}

	mut m := Middleware{
		global: [web.Middleware(middleware.SpoofMethods{})]
	}
	if opts.middleware != unsafe { nil } {
		opts.middleware(mut m, &app.config)
	}

	mut router := routing.new_router()
	if opts.routes.web != unsafe { nil } {
		mut group := router.middleware(...m.web).labelled('web')
		opts.routes.web(mut group, &app.config)
	}
	if opts.routes.api != unsafe { nil } {
		prefix := '/' + opts.routes.api_prefix.trim('/')
		mut group := router.prefix(prefix).middleware(...m.api).json().labelled('api')
		opts.routes.api(mut group, &app.config)
	}
	mut table := router.table()
	public := os.join_path(root, 'public')
	if os.is_dir(public) {
		table.serve_public(public)
	}

	mut problems := env.problems()
	problems << table.compile()
	settings := database_settings(app.config.database, opts.drivers, root)
	problems << db.check(settings)
	if app.config.database.default != '' && settings.default !in settings.connections {
		problems << 'db: DB_CONNECTION is set to "${settings.default}", but no connection has that name'
	}
	problems << db.check_migrations(opts.migrations)
	problems << check_seeders(opts.seeders)
	mut names := map[string]bool{}
	for c in builtin_commands() {
		names[c.name()] = true
	}
	for c in opts.commands {
		if c.name() in names {
			problems << 'console: the command "${c.name()}" is defined twice'
		}
		names[c.name()] = true
	}
	if problems.len > 0 {
		return StartupError{
			problems: problems
		}
	}

	app.routes = fn [table] (name string) ?string {
		return table.lookup(name)
	}
	if settings.connections.len > 0 {
		database := db.open(settings)!
		db.bind(mut app, database)
	}
	if opts.services != unsafe { nil } {
		app.services = opts.services(env, app)
	}
	mut bg := context.background()
	return &Application{
		base:     foundation.with_app(bg, app)
		app:      app
		table:    table
		health:   opts.routes.health
		commands: opts.commands
		migrations: opts.migrations
		seeders:  opts.seeders
		drivers:  opts.drivers
		handler:  web.through(fn [table] (mut r web.Request) web.Response {
			return table.dispatch(mut r)
		}, m.global)
		dotenv:   env.dotenv()
	}
}

// use_context makes ctx the context that every request and command of
// the application starts from. It is for test harnesses, which put the
// application inside a database transaction.
pub fn (mut a Application) use_context(ctx context.Context) {
	a.base = ctx
}

// close closes the application's idle database connections.
pub fn (mut a Application) close() {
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
	a.export_dotenv()
	code := a.call(os.args[1..])
	exit(code)
}
