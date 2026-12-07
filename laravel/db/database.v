module db

import context
import sync
import time
import laravel.log
import laravel.tracing
import laravel.container

// Connection describes one named connection.
pub struct Connection {
pub mut:
	url             string
	max_connections int = 10
	// init holds statements to run on each new connection, such as a
	// PostgreSQL search_path or a SQLite pragma.
	init []string
	// idle_timeout closes a connection that has sat unused this long, so
	// the pool doesn't hand out one that a server or a firewall has
	// dropped. Zero means five minutes.
	idle_timeout time.Duration
	// time_precision is how many digits of a second the connection keeps
	// in a time, from 0 to 6. A query truncates the times it writes to
	// it, so the database never rounds one forward, and the schema
	// builder gives time columns the same digits.
	time_precision int = 6
	// write_url is the writer's URL, such as postgres://app@primary/app.
	// When it is set, writes and transactions run on it, and url stays
	// the URL that the read hosts given as hosts take their credentials,
	// database and options from. When it is empty, url is the writer.
	write_url string
	// read_hosts lists the read replicas. A select outside a transaction
	// runs on one of them, picked at random, and writes and transactions
	// run on the writer. An entry is a whole URL, such as
	// postgres://reader@replica-1/app, or a host, such as replica-1:5432,
	// which takes the place of url's host.
	read_hosts []string
	// sticky is where reads go after a write in the same request or
	// command: to the writer unless you set .never.
	sticky Sticky
	// listener is called after every query that completes without an
	// error, with what ran and how long it took.
	listener Listener = unsafe { nil }
	// max_lifetime is how long a connection stays open before the pool
	// replaces it, which spreads connections across replicas again after
	// a failover. Zero keeps a connection open while it's used.
	max_lifetime time.Duration
	// logger logs every statement at the debug level, the ones that fail
	// too, with its SQL as written, how long it took and the dialect:
	// `msg=query sql="select ..." duration_ms=0.25 dialect=sqlite`.
	// db.quiet(ctx) leaves a context's statements out.
	logger &log.Logger = unsafe { nil }
	// statement_savepoints sets a savepoint before each statement of a
	// PostgreSQL transaction, so a statement that fails leaves the
	// transaction usable, as it is on MySQL and SQLite, at the cost of
	// one more round trip for each statement. A statement in a nested
	// transaction isn't guarded: a failed one ends that savepoint.
	statement_savepoints bool
}

// ExecutedQuery describes a query that completed without an error.
pub struct ExecutedQuery {
pub:
	// statement is the SQL sent to the database, with its placeholders.
	// The values bound to them are left out, so secrets stay out of logs.
	statement string
	// duration is how long the query took.
	duration time.Duration
	dialect  Dialect
	// connection is the connection's name, such as default or reporting.
	connection string
}

// Listener is called after every query that completes without an error,
// with the query's context: use one to log slow queries or to count them.
// It runs before the query returns, so keep its work short.
//
//	fn (ctx context.Context, q db.ExecutedQuery) {
//		if q.duration > 500 * time.millisecond {
//			log.warn(ctx, 'slow query', {'sql': q.statement})
//		}
//	}
pub type Listener = fn (ctx context.Context, q ExecutedQuery)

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

// Idle is a connection waiting in the pool, and since when.
struct Idle {
	since time.Time
mut:
	conn Conn
}

@[heap]
struct Pool {
	name    string
	driver  Driver
	options Options
	dialect Dialect
	timeout time.Duration
	// single is a database that lives in its one connection, such as
	// SQLite in memory, which is never closed for sitting idle.
	single       bool
	size         int
	init         []string
	idle_timeout time.Duration
	max_lifetime time.Duration
	digits       int = 6
	// readers are the pools of the connection's read replicas.
	readers  []&Pool
	sticky   bool
	listener Listener = unsafe { nil }
	logger   &log.Logger = unsafe { nil }
	// guard_statements sets a savepoint before each statement of a
	// transaction.
	guard_statements bool
mut:
	mu   &sync.Mutex = sync.new_mutex()
	idle []Idle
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
	// unset names the connections that have no URL.
	unset []string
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
		if conn.time_precision < 0 || conn.time_precision > 6 {
			which := if name == settings.default { 'DB_TIME_PRECISION' } else { 'the time precision of the "${name}" connection' }
			problems << "db: ${which} is ${conn.time_precision}, which isn't a number of fractional digits from 0 to 6"
		}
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
			d.unset << name
			continue
		}
		scheme := scheme_of(conn.url)
		driver := settings.drivers.filter(scheme in it.schemes)[0]
		writer_url := if conn.write_url != '' { conn.write_url } else { conn.url }
		if scheme_of(writer_url) !in driver.schemes {
			return error("db: the write URL ${redact(writer_url)}: its scheme is ${scheme_of(writer_url)}, but the connection's driver opens ${driver.schemes.join(', ')}")
		}
		mut readers := []&Pool{}
		for entry in conn.read_hosts {
			url := reader_url(entry, conn.url)!
			if scheme_of(url) !in driver.schemes {
				return error("db: the read host ${redact(entry)}: its scheme is ${scheme_of(url)}, but the connection's driver opens ${driver.schemes.join(', ')}")
			}
			readers << new_pool(name, url, driver, conn, settings)
		}
		mut pool := new_pool(name, writer_url, driver, conn, settings)
		d.pools[name] = &Pool{
			...pool
			readers:          readers
			sticky:           conn.sticky == .after_writes
			guard_statements: conn.statement_savepoints && pool.dialect == .postgres
		}
	}
	return d
}

// new_pool makes the pool of one server of a connection.
fn new_pool(name string, url string, driver Driver, conn Connection, settings Settings) &Pool {
	scheme := scheme_of(url)
	options := Options{
		url:       url
		scheme:    scheme
		base_path: settings.base_path
	}
	mut size := if conn.max_connections > 0 { conn.max_connections } else { 10 }
	single := driver.single != unsafe { nil } && driver.single(options)
	if single {
		size = 1
	}
	return &Pool{
		name:         name
		driver:       driver
		options:      options
		dialect:      driver.dialect(scheme)
		timeout:      settings.acquire_timeout
		single:       single
		size:         size
		init:         conn.init
		idle_timeout: if conn.idle_timeout > 0 { conn.idle_timeout } else { 5 * time.minute }
		max_lifetime: conn.max_lifetime
		digits:       conn.time_precision
		listener:     conn.listener
		logger:       conn.logger
		slots:        chan bool{cap: size}
	}
}

fn (mut p Pool) close_idle() {
	p.mu.lock()
	for mut entry in p.idle {
		entry.conn.close()
	}
	p.idle = []Idle{}
	p.mu.unlock()
}

// close closes every idle connection.
pub fn (mut d Database) close() {
	for _, mut pool in d.pools {
		pool.close_idle()
		for mut reader in pool.readers {
			reader.close_idle()
		}
	}
}

// listen tells the connection's listener about a statement that ran.
fn (p &Pool) listen(ctx context.Context, stmt string, start time.Time) {
	p.finish(ctx, stmt, start, none)
	record_write(ctx, p.name, stmt)
	if p.listener != unsafe { nil } {
		p.listener(ctx, ExecutedQuery{
			statement:  stmt
			duration:   time.since(start)
			dialect:    p.dialect
			connection: p.name
		})
	}
}

// finish traces and logs a statement that ran, whether it failed or not,
// as the Go port's finish does. The span holds the statement's SQL with
// its literals replaced by ?, never its values.
fn (p &Pool) finish(ctx context.Context, stmt string, start time.Time, failed ?IError) {
	// A statement is a span only inside another, such as a request's: the
	// statements outside any are not traced.
	mut span_ctx := ctx
	mut span := ?tracing.Span(none)
	if mut tracer := tracing.child(ctx) {
		operation, collection := statement_target(stmt)
		system := p.dialect.system()
		mut attrs := [tracing.str_attr('db.system.name', system)]
		if operation != '' {
			attrs << tracing.str_attr('db.operation.name', operation)
		}
		if collection != '' {
			attrs << tracing.str_attr('db.collection.name', collection)
		}
		text, ok := sanitize_sql(stmt, p.dialect.double_quoted_strings())
		if ok {
			attrs << tracing.str_attr('db.query.text', text)
		}
		sctx, s := tracer.start(ctx, span_name(operation, collection, system), .client,
			start, attrs)
		span_ctx = sctx
		span = s
	}
	// The line is logged inside the statement's span, so it is one of the
	// span's events.
	if p.logger != unsafe { nil } && !is_quiet(ctx) && p.logger.enabled(span_ctx, log.level_debug) {
		elapsed := f64(time.since(start).microseconds()) / 1000
		line_ctx := if p.dialect.double_quoted_strings() {
			log.with_double_quoted_strings(span_ctx)
		} else {
			span_ctx
		}
		p.logger.debug(line_ctx, 'query', log.attr('sql', stmt), log.attr('duration_ms', elapsed),
			log.attr('dialect', p.dialect.str()))
	}
	if mut s := span {
		if problem := failed {
			if problem is DriverError && problem.code != '' {
				s.set(tracing.str_attr('db.response.status_code', problem.code))
			} else if problem is QueryError && problem.code != '' {
				s.set(tracing.str_attr('db.response.status_code', problem.code))
			}
		}
		s.end(failed)
	}
}

const quiet_key = 'laravel.db.quiet'

// quiet returns a copy of ctx whose statements the connection's logger
// leaves out, for work that polls the database, such as a queue worker.
pub fn quiet(ctx context.Context) context.Context {
	return context.with_value(ctx, quiet_key, context.Any(true))
}

fn is_quiet(ctx context.Context) bool {
	v := ctx.value(quiet_key) or { return false }
	return v is bool && v
}

fn (d &Database) pool(name string) !&Pool {
	return d.pools[name] or {
		if name in d.unset {
			return error('db: the connection `${name}` has no URL; set the variable that its URL is read from')
		}
		if name == d.default {
			return error('db: no database is configured; set DATABASE_URL in your .env file')
		}
		return error('db: database connection `${name}` isn\'t defined; add it to cfg.database.connections')
	}
}

// dialect returns the SQL dialect of a connection ('' for the default).
pub fn (d &Database) dialect(name string) !Dialect {
	pool := d.pool(if name == '' { d.default } else { name })!
	return pool.dialect
}

// time_precision returns how many digits of a second a connection keeps
// in a time ('' for the default).
pub fn (d &Database) time_precision(name string) !int {
	pool := d.pool(if name == '' { d.default } else { name })!
	return pool.digits
}

// acquire borrows a connection: an idle one that is still usable, or a new
// one. It waits when every connection is in use.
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
	for {
		p.mu.lock()
		if p.idle.len == 0 {
			p.mu.unlock()
			break
		}
		mut entry := p.idle.pop()
		p.mu.unlock()
		// A connection that sat too long, that has lived past its lifetime,
		// or that the server closed, isn't handed out again.
		if !p.single && (time.since(entry.since) > p.idle_timeout || p.expired(entry.conn)
			|| !entry.conn.alive()) {
			entry.conn.close()
			continue
		}
		return entry.conn
	}
	mut conn := p.driver.open(p.options) or {
		_ := <-p.slots
		return QueryError{
			message: err.msg()
			failure: if err is DriverError { err.failure } else { Failure.connection_failure }
			code:    if err is DriverError { err.code } else { '' }
		}
	}
	for stmt in p.init {
		conn.exec(stmt, []Value{}) or {
			conn.close()
			_ := <-p.slots
			return wrap(err, stmt)
		}
	}
	return conn
}

// expired reports whether a connection has lived past the pool's
// max_lifetime.
fn (p &Pool) expired(conn Conn) bool {
	return p.max_lifetime > 0 && time.since(conn.opened_at()) > p.max_lifetime
}

// release gives a connection back for the next query. One that has lived
// past its lifetime closes instead.
fn (mut p Pool) release(conn Conn) {
	if !p.single && p.expired(conn) {
		mut done := conn
		done.close()
		_ := <-p.slots
		return
	}
	p.mu.lock()
	p.idle << Idle{
		since: time.now()
		conn:  conn
	}
	p.mu.unlock()
	_ := <-p.slots
}

// discard closes a connection that broke, so the next query opens a new
// one. A database that lives in its connection is kept.
fn (mut p Pool) discard(mut conn Conn) {
	if p.single {
		p.release(conn)
		return
	}
	conn.close()
	_ := <-p.slots
}

// prune closes the idle connections that have sat too long.
fn (mut p Pool) prune() {
	if p.single {
		return
	}
	p.mu.lock()
	mut kept := []Idle{cap: p.idle.len}
	for mut entry in p.idle {
		if time.since(entry.since) > p.idle_timeout {
			entry.conn.close()
		} else {
			kept << entry
		}
	}
	p.idle = kept
	p.mu.unlock()
}

const database_key = 'laravel.db'
const connection_key = 'laravel.db.connection'

// with_database returns a context whose queries run on d. Applications
// don't need it: their contexts carry the database already.
pub fn with_database(parent context.Context, d &Database) context.Context {
	return context.with_value(parent, database_key, context.Any(d))
}

// from returns the database a context carries: the one given to
// with_database, or else the application's, which is a service in its
// container.
pub fn from(ctx context.Context) !&Database {
	if v := ctx.value(database_key) {
		if v is &Database {
			return v
		}
	}
	if mut services := container.from(ctx) {
		// The application registers its database as a finished service,
		// so reading it never runs a factory.
		return services.built[Database]() or {
			return error('db: the application has no database; list a driver in drivers and set DATABASE_URL')
		}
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
