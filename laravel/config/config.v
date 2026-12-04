module config

pub enum Environment {
	production
	local
	testing
	staging
}

pub fn parse_environment(s string) !Environment {
	return match s.to_lower() {
		'production' { .production }
		'local' { .local }
		'testing' { .testing }
		'staging' { .staging }
		else { error("isn't one of production, local, testing, staging") }
	}
}

pub struct App {
pub mut:
	name  string
	env   Environment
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

// Config is the framework's own configuration, read once at startup.
pub struct Config {
pub mut:
	app    App
	server Server
}

fn parse_port(s string) !int {
	n := s.int()
	if n.str() != s || n < 1 || n > 65535 {
		return error("isn't a port between 1 and 65535")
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
			env:   env.value('APP_ENV', Environment.production, parse_environment)
			debug: env.bool('APP_DEBUG', false)
			url:   env.string('APP_URL', 'http://localhost').trim_right('/')
			key:   env.string('APP_KEY', '')
		}
		server: Server{
			host:             env.string('SERVER_HOST', '127.0.0.1')
			port:             env.value('SERVER_PORT', 8000, parse_port)
			shutdown_timeout: env.value('SERVER_SHUTDOWN_TIMEOUT', 20, parse_count)
		}
	}
}

pub fn (c &Config) is_local() bool {
	return c.app.env == .local
}
