module config

import context

// The environments Laravel knows by name. APP_ENV may hold any name, such
// as staging; these three change the framework's own behavior.
pub const production = 'production'
pub const local = 'local'
pub const testing = 'testing'

pub struct App {
pub mut:
	name  string
	env   string
	debug bool
	url   string
	key   string
}

pub struct Server {
pub mut:
	host             string
	port             int
	shutdown_timeout int // seconds
}

// Connection is one database connection.
pub struct Connection {
pub mut:
	url             string
	max_connections int = 10
	// init holds statements to run on each new connection, such as a
	// PostgreSQL search_path or a SQLite pragma.
	init []string
	// time_precision is how many digits of a second the connection keeps
	// in a time, from 0 to 6.
	time_precision int = 6
}

// Database holds the default database, read from DATABASE_URL and
// DB_MAX_CONNECTIONS, and any connections you add in your options'
// configure function:
//
//	cfg.database.connections['reporting'] = config.Connection{
//		url: env.string('REPORTING_DATABASE_URL', '')
//	}
pub struct Database {
pub mut:
	url             string
	max_connections int = 10
	// default names the connection in connections to use by default,
	// from DB_CONNECTION, in place of the one DATABASE_URL describes.
	default     string
	connections map[string]Connection
	// init holds statements to run on each new connection to the
	// default database.
	init []string
	// time_precision is how many digits of a second the default database
	// keeps in a time, from DB_TIME_PRECISION: 6 unless you set it. Queries
	// truncate the times they write to it, and the schema builder's time
	// columns keep the same digits.
	time_precision int = 6
}

// Config is the framework's own configuration, read once at startup.
pub struct Config {
pub mut:
	app      App
	server   Server
	database Database
}

fn parse_port(s string) !int {
	n := s.int()
	if n.str() != s || n < 1 || n > 65535 {
		return error("isn't a port between 1 and 65535")
	}
	return n
}

fn parse_time_precision(s string) !int {
	n := s.int()
	if n.str() != s || n < 0 || n > 6 {
		return error("isn't a number of fractional digits from 0 to 6")
	}
	return n
}

fn parse_count(s string) !int {
	n := s.int()
	if n.str() != s || n < 0 {
		return error("isn't a whole number of zero or more")
	}
	return n
}

// from_env builds the configuration, recording invalid values on env.
pub fn from_env(mut env Env) Config {
	return Config{
		app:    App{
			name:  env.string('APP_NAME', 'Laravel')
			env:   env.string('APP_ENV', production)
			debug: env.bool('APP_DEBUG', false)
			url:   env.string('APP_URL', 'http://localhost').trim_right('/')
			key:   env.string('APP_KEY', '')
		}
		server: Server{
			host:             env.string('SERVER_HOST', '127.0.0.1')
			port:             env.value('SERVER_PORT', 8000, parse_port)
			shutdown_timeout: env.value('SERVER_SHUTDOWN_TIMEOUT', 20, parse_count)
		}
		database: Database{
			url:             env.string('DATABASE_URL', '')
			max_connections: env.value('DB_MAX_CONNECTIONS', 10, parse_count)
			default:         env.string('DB_CONNECTION', '')
			time_precision:  env.value('DB_TIME_PRECISION', 6, parse_time_precision)
		}
	}
}

pub fn (c &Config) is_local() bool {
	return c.app.env == local
}

pub fn (c &Config) is_production() bool {
	return c.app.env == production
}

const context_key = 'laravel.config'

// with_config returns a context that carries the configuration.
pub fn with_config(parent context.Context, cfg &Config) context.Context {
	return context.with_value(parent, context_key, context.Any(cfg))
}

// from reads the application's configuration from a request or a context:
// config.from(r).app.name. It panics when the context carries no application.
pub fn from(ctx context.Context) &Config {
	v := ctx.value(context_key) or {
		panic('config.from: the context does not carry an application; pass the request or a context from the application')
	}
	if v is &Config {
		return v
	}
	panic('config.from: the context holds something other than the configuration')
}
