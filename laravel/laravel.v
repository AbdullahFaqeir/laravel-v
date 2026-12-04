// Module laravel builds and runs an application from its Options.
module laravel

import context
import os
import laravel.config
import laravel.console
import laravel.foundation
import laravel.routing
import laravel.web

pub const version = foundation.version

// RouteFile registers the routes in one file, such as routes/web.v.
pub type RouteFile = fn (mut route routing.Router, cfg &config.Config)

pub struct Routes {
pub:
	web    RouteFile = unsafe { nil }
	api    RouteFile = unsafe { nil }
	health string // a GET path answered with 200 before any middleware, such as /up
}

// Middleware lists the middleware the kernel runs: global on every request,
// web and api on the routes in routes/web.v and routes/api.v.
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
	root       string // the application's directory; defaults to the working directory
	env        map[string]string // variables that override the environment (tests)
	testing    bool // read .env.testing before .env
	configure  fn (mut cfg config.Config, mut env config.Env) = unsafe { nil }
	routes     Routes
	middleware fn (mut m Middleware, cfg &config.Config) = unsafe { nil }
	commands   []console.Command
	services   ServicesBuilder = unsafe { nil }
}

// services_of reads your application's services from a request or context:
// `services.from(r.ctx)` calls it with your Services type.
pub fn services_of[T](ctx context.Context) ?&T {
	return foundation.services_of[T](ctx)
}

// Application is a built application, ready to serve or run commands.
@[heap]
pub struct Application {
pub mut:
	app        &foundation.App = unsafe { nil }
	router     &routing.Router = unsafe { nil }
	middleware Middleware
	health     string
	commands   []console.Command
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

// new builds the application and checks it. Problems such as invalid
// environment variables or conflicting routes are all reported together.
pub fn new(opts Options) !&Application {
	root := if opts.root != '' { os.real_path(opts.root) } else { os.getwd() }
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
		global: [web.Middleware(MethodSpoofing{})]
	}
	if opts.middleware != unsafe { nil } {
		opts.middleware(mut m, &app.config)
	}

	mut router := routing.new_router()
	if opts.routes.web != unsafe { nil } {
		f := opts.routes.web
		c := &app.config
		router.in_group('web', '', m.web, fn [f, c] (mut rt routing.Router) {
			f(mut rt, c)
		})
	}
	if opts.routes.api != unsafe { nil } {
		f := opts.routes.api
		c := &app.config
		router.in_group('api', '/api', m.api, fn [f, c] (mut rt routing.Router) {
			f(mut rt, c)
		})
	}

	mut problems := env.problems()
	problems << router.check()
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

	if opts.services != unsafe { nil } {
		app.services = opts.services(env, app)
	}
	return &Application{
		app:        app
		router:     router
		middleware: m
		health:     opts.routes.health
		commands:   opts.commands
	}
}

// context returns a context carrying the application, for code outside a
// request such as commands and tests.
pub fn (a &Application) context() context.Context {
	mut bg := context.background()
	return foundation.with_app(bg, a.app)
}

// config is the application's configuration.
pub fn (a &Application) config() &config.Config {
	return &a.app.config
}

// url builds the path of a named route.
pub fn (a &Application) url(name string, params map[string]string) !string {
	return a.router.url(name, params)
}

// run builds the application and runs the command named on the command
// line, or `serve` when none is named. It exits with an error status when
// the application can't start or the command fails.
pub fn run(opts Options) {
	mut a := new(opts) or {
		eprintln(err.msg())
		exit(1)
	}
	words := os.args[1..]
	code := a.call(words)
	exit(code)
}
