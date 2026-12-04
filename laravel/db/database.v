module db

import context
import sync
import time
import laravel.foundation

// Connection describes one named connection.
pub struct Connection {
pub mut:
	url             string
	max_connections int = 10
}

// Settings describe an application's databases.
pub struct Settings {
pub mut:
	drivers     []Driver
	default     string = 'default' // the name of the default connection
	connections map[string]Connection
	base_path   string
	// acquire_timeout is how long a query waits for a free connection.
	acquire_timeout time.Duration = 30 * time.second
}

struct Pool {
	name    string
	driver  Driver
	options Options
	dialect Dialect
	timeout time.Duration
mut:
	mu   &sync.Mutex = sync.new_mutex()
	idle []Conn
	// slots holds one token per connection in use; a full channel makes
	// the next query wait its turn.
	slots chan bool
}

// Database holds an application's connections. It opens none until the
// first query, and keeps a pool of them for each connection.
@[heap]
pub struct Database {
	default string
mut:
	pools map[string]&Pool
}

fn scheme_of(url string) string {
	return url.all_before(':').to_lower()
}

// check validates settings without opening anything, and returns every
// problem it finds: a missing URL, or a scheme that no listed driver handles.
pub fn check(settings Settings) []string {
	mut problems := []string{}
	for name, conn in settings.connections {
		label := if name == settings.default { 'DATABASE_URL' } else { 'the "${name}" connection' }
		if conn.url == '' {
			continue
		}
		scheme := scheme_of(conn.url)
		if !conn.url.contains(':') {
			problems << 'db: ${label} is set to "${conn.url}", which has no scheme such as postgres:// or sqlite:'
			continue
		}
		if settings.drivers.filter(scheme in it.schemes).len == 0 {
			problems << 'db: ${label} uses ${scheme}:, which no driver handles; add the ${driver_hint(scheme)} driver to drivers in bootstrap/app.v'
		}
	}
	return problems
}

fn driver_hint(scheme string) string {
	return match scheme {
		'postgres', 'postgresql' { 'postgres.driver' }
		'mysql', 'mariadb' { 'mysql.driver' }
		'sqlite' { 'sqlite.driver' }
		else { 'matching' }
	}
}

// open builds a Database from settings. It connects to nothing yet.
pub fn open(settings Settings) !&Database {
	problems := check(settings)
	if problems.len > 0 {
		return error(problems.join('; '))
	}
	mut d := &Database{
		default: settings.default
	}
	for name, conn in settings.connections {
		if conn.url == '' {
			continue
		}
		scheme := scheme_of(conn.url)
		driver := settings.drivers.filter(scheme in it.schemes)[0]
		options := Options{
			url:       conn.url
			scheme:    scheme
			base_path: settings.base_path
		}
		mut size := if conn.max_connections > 0 { conn.max_connections } else { 10 }
		if driver.single != unsafe { nil } && driver.single(options) {
			size = 1
		}
		d.pools[name] = &Pool{
			name:    name
			driver:  driver
			options: options
			dialect: driver.dialect(scheme)
			timeout: settings.acquire_timeout
			slots:   chan bool{cap: size}
		}
	}
	return d
}

// close closes every idle connection.
pub fn (mut d Database) close() {
	for _, mut pool in d.pools {
		pool.mu.lock()
		for mut conn in pool.idle {
			conn.close()
		}
		pool.idle = []Conn{}
		pool.mu.unlock()
	}
}

fn (d &Database) pool(name string) !&Pool {
	return d.pools[name] or {
		if name == d.default {
			return error('db: no database is configured; set DATABASE_URL in your .env file')
		}
		return error('db: no connection is named "${name}"')
	}
}

// dialect returns the SQL dialect of a connection ('' for the default).
pub fn (d &Database) dialect(name string) !Dialect {
	pool := d.pool(if name == '' { d.default } else { name })!
	return pool.dialect
}

fn (mut p Pool) acquire() !Conn {
	select {
		p.slots <- true {}
		p.timeout {
			return QueryError{
				message: 'timed out after ${p.timeout} waiting for a free connection to "${p.name}"; a query outside a transaction may be waiting for that transaction\'s connection'
				failure: .lock_timeout
			}
		}
	}
	p.mu.lock()
	if p.idle.len > 0 {
		conn := p.idle.pop()
		p.mu.unlock()
		return conn
	}
	p.mu.unlock()
	conn := p.driver.open(p.options) or {
		_ := <-p.slots
		return QueryError{
			message: err.msg()
			failure: if err is DriverError { err.failure } else { Failure.connection_failure }
		}
	}
	return conn
}

fn (mut p Pool) release(conn Conn) {
	p.mu.lock()
	p.idle << conn
	p.mu.unlock()
	_ := <-p.slots
}

const database_key = 'laravel.db'
const connection_key = 'laravel.db.connection'
const binding = 'db'

// with_database returns a context whose queries run on d. Applications
// don't need it: their contexts carry the database already.
pub fn with_database(parent context.Context, d &Database) context.Context {
	return context.with_value(parent, database_key, context.Any(d))
}

// bind attaches the database to an application, at startup.
pub fn bind(mut app foundation.App, d &Database) {
	app.bind(binding, context.Any(d))
}

// from returns the database a context carries.
pub fn from(ctx context.Context) !&Database {
	if v := ctx.value(database_key) {
		if v is &Database {
			return v
		}
	}
	if app := foundation.app_from(ctx) {
		if v := app.binding(binding) {
			if v is &Database {
				return v
			}
		}
		return error('db: the application has no database; list a driver in drivers and set DATABASE_URL')
	}
	return error('db: the context does not carry an application; pass the request or a context from the application')
}

// connection returns a context whose queries use a named connection:
// db.select[Row](db.connection(r, 'reporting'), 'select ...').
pub fn connection(ctx context.Context, name string) context.Context {
	return context.with_value(ctx, connection_key, context.Any(name))
}

fn connection_name(ctx context.Context, d &Database) string {
	if v := ctx.value(connection_key) {
		if v is string {
			return v
		}
	}
	return d.default
}
