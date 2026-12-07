module config

import context
import os
import time
import laravel.crypt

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
	// previous_keys lists older encryption keys, read from the
	// comma-separated APP_PREVIOUS_KEYS. They decrypt existing payloads
	// while the key rotates, but never encrypt new ones.
	previous_keys []string
	// signed_url_ignore lists the query parameters that verifying a signed
	// URL ignores, such as utm_source, read from the comma-separated
	// APP_SIGNED_URL_IGNORE.
	signed_url_ignore []string
	// cipher is the encryption algorithm, read from APP_CIPHER.
	cipher crypt.Cipher
	// base_path is the application's directory, read from APP_BASE_PATH.
	// The application resolves a relative one against the directory that
	// holds its .env file, and relative paths such as public and storage
	// against it.
	base_path string
	// cloud reports whether the application runs on Laravel Cloud, read
	// from LARAVEL_CLOUD. On Cloud it trusts Cloud's proxies, listens
	// where Cloud expects, and reads DATABASE_URL's credentials as Cloud
	// writes them.
	cloud bool
}

// storage_path joins parts onto the storage directory under base_path,
// where the application keeps the files it writes:
//
//	invoice := cfg.app.storage_path('app', 'invoices', '1234.pdf')
pub fn (a App) storage_path(parts ...string) string {
	mut all := ['storage']
	all << parts
	return os.join_path(a.base_path, ...all)
}

// public_path joins parts onto the public directory under base_path,
// which the application serves as static files:
//
//	logo := cfg.app.public_path('images', 'logo.svg')
pub fn (a App) public_path(parts ...string) string {
	mut all := ['public']
	all << parts
	return os.join_path(a.base_path, ...all)
}

// Auth holds the authentication settings.
pub struct Auth {
pub mut:
	// password_timeout is how many seconds a confirmed password counts for
	// auth.RequirePassword, from AUTH_PASSWORD_TIMEOUT: three hours by
	// default.
	password_timeout int
}

pub struct Server {
pub mut:
	host             string
	port             int
	shutdown_timeout int // seconds
	// max_file_uploads limits how many files a request may upload, from
	// SERVER_MAX_FILE_UPLOADS.
	max_file_uploads int = 20
	// max_input_vars limits how many fields a request may send, from
	// SERVER_MAX_INPUT_VARS.
	max_input_vars int = 1000
	// max_connections limits how many connections the server holds open at
	// once, from SERVER_MAX_CONNECTIONS; zero is no limit.
	max_connections int = 8192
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
	// write_url, read_hosts and sticky set the connection's writer and
	// read replicas, as they do for the default database.
	write_url  string
	read_hosts []string
	sticky     bool = true
	// max_lifetime is how long a pooled connection stays open before the
	// pool replaces it; zero keeps it open.
	max_lifetime time.Duration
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
	// max_lifetime is how long a pooled connection to the default
	// database stays open before the pool replaces it; zero keeps it open.
	max_lifetime time.Duration
	// time_precision is how many digits of a second the default database
	// keeps in a time, from DB_TIME_PRECISION: 6 unless you set it. Queries
	// truncate the times they write to it, and the schema builder's time
	// columns keep the same digits.
	time_precision int = 6
	// write_url is the writer's URL, from DB_WRITE_URL. When it is set,
	// writes and transactions run on it in place of url, which stays the
	// URL that read hosts take their credentials, database and options
	// from.
	write_url string
	// read_hosts lists the read replicas, from DB_READ_HOSTS, separated by
	// commas: a select outside a transaction runs on one of them. An entry
	// is a whole URL, or a host that takes the place of url's.
	read_hosts []string
	// sticky sends a request's or a command's reads to the writer after
	// it writes, so it reads its own writes while the replicas catch up.
	// DB_STICKY=false keeps them on the replicas.
	sticky bool = true
}

// Config is the framework's own configuration, read once at startup.
pub struct Config {
pub mut:
	app      App
	server   Server
	database Database
	hashing  Hashing
	log      Log
	cloud    LaravelCloud
	// tracing holds the OpenTelemetry trace exporter's settings, from
	// OTEL_*.
	tracing Tracing
	// auth holds the authentication settings, as PHP Laravel's
	// config/auth.php.
	auth     Auth
	session  Session
	cache    Cache
	inertia  Inertia
	mail     Mail
	queue    Queue
	// filesystems are the storage disks.
	filesystems Filesystems
	// sms holds the text message senders' settings.
	sms SMS
	// redis holds the Redis connections.
	redis Redis
	// slack holds the Slack app's credentials.
	slack Slack
	// features says where feature flags' values are kept.
	features Features
	// broadcasting holds the broadcast connections, which publish events
	// to browsers over WebSockets.
	broadcasting Broadcasting
	// reverb holds the settings of the Reverb server that reverb:start
	// runs.
	reverb Reverb
	// search holds the settings of model search.
	search Search
	// workflow says where durable workflows keep their runs.
	workflow Workflow
	// social holds the OAuth clients of the social login providers.
	social Social
}

// Queue holds the queue's settings: its connections, and where failed
// jobs are kept.
pub struct Queue {
pub mut:
	// default names the connection jobs go to when a dispatch names none,
	// from QUEUE_CONNECTION: database when DATABASE_URL is set, and sync
	// otherwise.
	default string = 'sync'
	// connections are the queue connections by name: database, sqs,
	// sync and discard, and redis and Laravel Cloud's cloud from the
	// environment. Add an entry for another, or set Options.queue_connections
	// for a driver of your own.
	connections map[string]QueueConnection = {
		'database': QueueConnection{
			driver: 'database'
			table:  'jobs'
			queue:  'default'
		}
		'sqs':      QueueConnection{
			driver: 'sqs'
			queue:  'default'
		}
		'sync':     QueueConnection{
			driver: 'sync'
			queue:  'default'
		}
		'discard':  QueueConnection{
			driver: 'discard'
			queue:  'default'
		}
	}
	// failed says where failed jobs are kept.
	failed FailedJobs
	// batches says where batches' progress is kept.
	batches JobBatches = JobBatches{
		table:      'job_batches'
		jobs_table: 'job_batch_jobs'
	}
}

// JobBatches says where batches' progress is kept: a table of batches and
// a table of their members, on a database connection (the default one when
// it's empty).
pub struct JobBatches {
pub mut:
	connection string
	table      string
	jobs_table string
}

// QueueConnection is a queue connection's settings.
pub struct QueueConnection {
pub mut:
	// driver is database, redis, sqs, cloud, sync or discard.
	driver string
	// connection names the database connection of the database driver,
	// the default one when it's empty, or the Redis connection in
	// config.redis.connections of the redis driver.
	connection string
	// table names the database driver's table.
	table string
	// queue is the queue jobs go to when a dispatch names none.
	queue string
	// block_for is how long a redis queue's worker waits on Redis for a
	// job before it looks again; zero doesn't wait.
	block_for time.Duration
	// sqs holds the Amazon SQS settings of the sqs and cloud drivers.
	sqs SQS
	// cloud holds the Laravel Cloud agent and event socket of the cloud
	// driver.
	cloud Cloud
}

// FailedJobs says where the jobs that fail for good are kept.
pub struct FailedJobs {
pub mut:
	// discard keeps no failed jobs.
	discard bool
	// connection names the database connection, from
	// DB_QUEUE_FAILED_CONNECTION; the default one when it's empty.
	connection string
	// table names the table, from DB_QUEUE_FAILED_TABLE.
	table string = 'failed_jobs'
}

// Mail holds the email settings: the default mailer, the default sender,
// and the settings of the built-in mailers.
pub struct Mail {
pub mut:
	// mailer names the default mailer, from MAIL_MAILER: log, resend,
	// failover, or a mailer that a package or the application registers.
	// log by default.
	mailer string = 'log'
	// from_address is the sender's address of an email that doesn't name
	// one, from MAIL_FROM_ADDRESS.
	from_address string = 'hello@example.com'
	// from_name is the sender's name of an email that doesn't name one,
	// from MAIL_FROM_NAME. It defaults to APP_NAME.
	from_name string = 'Laravel'
	// logo_url is the image the mail layout's header shows, from
	// MAIL_LOGO_URL. Without it, the header shows APP_NAME.
	logo_url string
	// failover lists the mailers the failover mailer tries in order. When
	// it's empty and the resend and ses mailers both exist, the failover
	// mailer tries resend, then ses.
	failover []string
	// resend holds the resend mailer's settings.
	resend Resend
	// ses holds the ses mailer's settings.
	ses SES
	// queue_connection names the queue connection of queued email, from
	// MAIL_QUEUE_CONNECTION; the default one when it's empty.
	queue_connection string
	// queue names the queue of queued email, from MAIL_QUEUE; the
	// connection's own when it's empty.
	queue string
}

// Resend holds the settings for sending email through Resend.
pub struct Resend {
pub mut:
	// key is the Resend API key, from RESEND_API_KEY.
	key string
}

// SES holds the settings for sending email through Amazon SES.
pub struct SES {
pub mut:
	// region is the AWS region, from AWS_DEFAULT_REGION. When it's empty,
	// the mailer finds the region as the AWS SDKs do (AWS_REGION, the AWS
	// profile, or the EC2 instance metadata), falling back to us-east-1.
	region string
	// credentials holds the keys requests are signed with. When they're
	// empty, the mailer finds credentials as the AWS SDKs do, such as an
	// IAM role's.
	credentials AWSCredentials
	// configuration_set names the SES configuration set every email is
	// sent with, from SES_CONFIGURATION_SET.
	configuration_set string
	// endpoint replaces the region's SES endpoint, from
	// AWS_ENDPOINT_URL_SESV2, such as for a local SES emulator.
	endpoint string
}

// Cache holds the cache's settings.
pub struct Cache {
pub mut:
	// store names the default cache store, from CACHE_STORE: memory,
	// database, failover, discard, or a store a package or the application
	// registers. memory by default.
	store string = 'memory'
	// connection names the database store's connection, from
	// DB_CACHE_CONNECTION; the default connection when empty.
	connection string
	// prefix goes before every cache key, from CACHE_PREFIX, so
	// applications that share a store don't read each other's values. By
	// default it comes from the application's name, such as laravel_cache_.
	prefix string = 'laravel_cache_'
	// table names the database store's table of values, from
	// DB_CACHE_TABLE.
	table string = 'cache'
	// lock_connection names the connection of the database store's locks,
	// from DB_CACHE_LOCK_CONNECTION; connection when empty.
	lock_connection string
	// lock_table names the database store's table of locks, from
	// DB_CACHE_LOCK_TABLE.
	lock_table string = 'cache_locks'
	// failover_stores lists the stores the failover store tries in order,
	// from CACHE_FAILOVER_STORES, such as database,memory (the default).
	failover_stores []string = ['database', 'memory']
	// redis_connection names the redis store's connection in
	// config.redis.connections, from REDIS_CACHE_CONNECTION: cache, so
	// flushing the cache leaves the application's other keys.
	redis_connection string = 'cache'
	// redis_lock_connection names the connection of the redis store's
	// locks, from REDIS_CACHE_LOCK_CONNECTION: default, so a flush keeps
	// them.
	redis_lock_connection string = 'default'
}

// Inertia holds the server-side rendering settings of Inertia pages.
pub struct Inertia {
pub mut:
	// ssr renders Inertia pages on the server, from INERTIA_SSR.
	ssr bool
	// ssr_url is the address of the SSR server, without a trailing slash,
	// from INERTIA_SSR_URL: http://127.0.0.1:13714 by default.
	ssr_url string = 'http://127.0.0.1:13714'
}

// Hashing holds the password hashing configuration.
pub struct Hashing {
pub mut:
	// rounds is the bcrypt cost factor, from BCRYPT_ROUNDS, from 4 to 31.
	// Each one more doubles the time a hash takes.
	rounds int = 12
}

fn parse_rounds(s string) !int {
	n := s.int()
	if n.str() != s || n < 4 || n > 31 {
		return error("isn't a whole number from 4 to 31")
	}
	return n
}

// cloud_database_url reads a server database's credentials as Laravel
// Cloud writes them, with + for a space: app+user becomes app%20user.
pub fn cloud_database_url(url string) string {
	if !url.contains('://') {
		return url
	}
	scheme := url.all_before('://')
	rest := url.all_after('://')
	if scheme.to_lower() !in ['postgres', 'postgresql', 'mysql', 'mariadb'] {
		return url
	}
	mut authority_end := rest.len
	for i, c in rest {
		if c in [`/`, `?`, `#`] {
			authority_end = i
			break
		}
	}
	at := rest[..authority_end].last_index('@') or { return url }
	if !rest[..at].contains('+') {
		return url
	}
	return scheme + '://' + rest[..at].replace('+', '%20') + rest[at..]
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

fn parse_cipher(s string) !crypt.Cipher {
	return crypt.parse_cipher(s) or {
		return error("isn't a supported cipher: aes-128-cbc, aes-256-cbc, aes-128-gcm, or aes-256-gcm")
	}
}

// from_env builds the configuration, recording invalid values on env.
pub fn from_env(mut env Env) Config {
	name := env.string('APP_NAME', 'Laravel')
	cloud := env.bool('LARAVEL_CLOUD', false)
	// Laravel Cloud's server listens on every interface and on its PORT,
	// unless SERVER_HOST or SERVER_PORT say otherwise. PORT is Cloud's to
	// set, so an invalid one keeps the default.
	mut port := 8000
	if cloud {
		port = parse_port(env.string('PORT', '')) or { 8000 }
	}
	database_url := if cloud {
		cloud_database_url(env.string('DATABASE_URL', ''))
	} else {
		env.string('DATABASE_URL', '')
	}
	return Config{
		app:    App{
			name:          env.string('APP_NAME', 'Laravel')
			env:           env.string('APP_ENV', production)
			debug:         env.bool('APP_DEBUG', false)
			url:           env.string('APP_URL', 'http://localhost').trim_right('/')
			key:           env.string('APP_KEY', '')
			previous_keys: env.list('APP_PREVIOUS_KEYS')
			signed_url_ignore: env.list('APP_SIGNED_URL_IGNORE')
			cipher:        env.value('APP_CIPHER', crypt.Cipher.aes_256_cbc, parse_cipher)
			base_path:     env.string('APP_BASE_PATH', '.')
			cloud:         cloud
		}
		server: Server{
			host:             env.string('SERVER_HOST', if cloud { '::' } else { '127.0.0.1' })
			port:             env.value('SERVER_PORT', port, parse_port)
			shutdown_timeout: env.value('SERVER_SHUTDOWN_TIMEOUT', 20, parse_count)
			max_file_uploads: env.value('SERVER_MAX_FILE_UPLOADS', 20, parse_count)
			max_input_vars:   env.value('SERVER_MAX_INPUT_VARS', 1000, parse_count)
			max_connections:  env.value('SERVER_MAX_CONNECTIONS', 8192, parse_count)
		}
		database: Database{
			url:             database_url
			max_connections: env.value('DB_MAX_CONNECTIONS', 10, parse_count)
			default:         env.string('DB_CONNECTION', '')
			time_precision:  env.value('DB_TIME_PRECISION', 6, parse_time_precision)
			write_url:       env.string('DB_WRITE_URL', '')
			read_hosts:      env.list('DB_READ_HOSTS')
			sticky:          env.bool('DB_STICKY', true)
		}
		hashing:  Hashing{
			rounds: env.value('BCRYPT_ROUNDS', 12, parse_rounds)
		}
		log:      log_from_env(mut env)
		auth:     Auth{
			password_timeout: env.value('AUTH_PASSWORD_TIMEOUT', 10800, parse_count)
		}
		session:  session_from_env(mut env, name)
		cache:    Cache{
			store:           env.string('CACHE_STORE', 'memory').to_lower()
			connection:      env.string('DB_CACHE_CONNECTION', '')
			prefix:          env.string('CACHE_PREFIX', slug(name) + '_cache_')
			table:           env.string('DB_CACHE_TABLE', 'cache')
			lock_connection: env.string('DB_CACHE_LOCK_CONNECTION', '')
			lock_table:      env.string('DB_CACHE_LOCK_TABLE', 'cache_locks')
			failover_stores: failover_stores(mut env)
			redis_connection:      env.string('REDIS_CACHE_CONNECTION', 'cache')
			redis_lock_connection: env.string('REDIS_CACHE_LOCK_CONNECTION', 'default')
		}
		queue:    queue_from_env(mut env)
		filesystems: filesystems_from_env(mut env)
		sms:         sms_from_env(env)
		redis:       redis_from_env(mut env)
		slack:       slack_from_env(env)
		features:    features_from_env(mut env)
		broadcasting: broadcasting_from_env(mut env)
		reverb:      reverb_from_env(mut env)
		search:      search_from_env(mut env)
		workflow:    workflow_from_env(mut env)
		social:      social_from_env(env)
		mail:     Mail{
			mailer:       env.string('MAIL_MAILER', 'log').to_lower()
			from_address: env.string('MAIL_FROM_ADDRESS', 'hello@example.com')
			from_name:    env.string('MAIL_FROM_NAME', name)
			logo_url:     env.string('MAIL_LOGO_URL', '')
			queue_connection: env.string('MAIL_QUEUE_CONNECTION', '')
			queue:        env.string('MAIL_QUEUE', '')
			resend:       Resend{
				key: env.string('RESEND_API_KEY', '')
			}
			ses:          SES{
				region:            env.string('AWS_DEFAULT_REGION', '')
				credentials:       aws_credentials_from_env(env)
				configuration_set: env.string('SES_CONFIGURATION_SET', '')
				endpoint:          env.string('AWS_ENDPOINT_URL_SESV2', '')
			}
		}
		inertia:  Inertia{
			ssr:     env.bool('INERTIA_SSR', false)
			ssr_url: env.string('INERTIA_SSR_URL', 'http://127.0.0.1:13714').trim_right('/')
		}
		tracing:  tracing_from_env(mut env)
		cloud:    LaravelCloud{
			socket: env.string('LARAVEL_CLOUD_LOG_SOCKET', 'unix:///tmp/cloud-init.sock')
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

// lookup returns the configuration that a context carries, or none when it
// carries no application.
pub fn lookup(ctx context.Context) ?&Config {
	v := ctx.value(context_key)?
	if v is &Config {
		return v
	}
	return none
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

fn queue_from_env(mut env Env) Queue {
	fallback := if env.string('DATABASE_URL', '') != '' { 'database' } else { 'sync' }
	mut queue := Queue{
		default:     env.string('QUEUE_CONNECTION', fallback)
		connections: {
			'database': QueueConnection{
				driver:     'database'
				connection: env.string('DB_QUEUE_CONNECTION', '')
				table:      env.string('DB_QUEUE_TABLE', 'jobs')
				queue:      env.string('DB_QUEUE', 'default')
			}
			'sqs':      QueueConnection{
				driver: 'sqs'
				queue:  env.string('SQS_QUEUE', 'default')
				sqs:    sqs_from_env(mut env)
			}
			'redis':    QueueConnection{
				driver:     'redis'
				connection: env.string('REDIS_QUEUE_CONNECTION', 'default')
				queue:      env.string('REDIS_QUEUE', 'default')
			}
			'sync':     QueueConnection{
				driver: 'sync'
				queue:  'default'
			}
			'discard':  QueueConnection{
				driver: 'discard'
				queue:  'default'
			}
		}
		failed:      FailedJobs{
			connection: env.string('DB_QUEUE_FAILED_CONNECTION', '')
			table:      env.string('DB_QUEUE_FAILED_TABLE', 'failed_jobs')
		}
		batches:     JobBatches{
			table:      'job_batches'
			jobs_table: 'job_batch_jobs'
		}
	}
	cloud_queues(mut env, mut queue)
	return queue
}

fn failover_stores(mut env Env) []string {
	stores := env.list('CACHE_FAILOVER_STORES')
	if stores.len == 0 {
		return ['database', 'memory']
	}
	return stores.map(it.to_lower())
}
