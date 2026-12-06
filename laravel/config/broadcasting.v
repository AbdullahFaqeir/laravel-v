module config

import time

// Broadcasting holds the settings for publishing events to browsers over
// WebSockets.
pub struct Broadcasting {
pub mut:
	// connection names the default broadcast connection in connections,
	// from BROADCAST_CONNECTION. The built-in connections are reverb, log
	// and discard. When it's unset, Laravel discards broadcasts.
	connection string = 'discard'
	// connections maps broadcast connection names to their settings.
	// broadcasting_from_env defines reverb (from the REVERB_* variables),
	// log and discard. Add one to publish through another server:
	//
	//	cfg.broadcasting.connections['pusher'] = config.BroadcastConnection{
	//		driver: 'reverb'
	//		app_id: env.string('PUSHER_APP_ID', '')
	//		key:    env.string('PUSHER_APP_KEY', '')
	//		secret: env.string('PUSHER_APP_SECRET', '')
	//		url:    'https://api-mt1.pusher.com'
	//	}
	connections map[string]BroadcastConnection
	// queue_connection names the queue connection of queued broadcasts,
	// from BROADCAST_QUEUE_CONNECTION; the default one when it's empty.
	queue_connection string
	// queue names the queue of queued broadcasts, from BROADCAST_QUEUE;
	// the connection's own when it's empty.
	queue string
}

// BroadcastConnection holds the settings of one broadcast connection.
pub struct BroadcastConnection {
pub mut:
	// driver selects how the connection publishes events: reverb sends
	// to a server speaking the Pusher HTTP API, log writes to the
	// application's log, and discard drops broadcasts.
	driver string
	// app_id is the Reverb application's ID, from REVERB_APP_ID.
	app_id string
	// key is the Reverb application's key, from REVERB_APP_KEY.
	key string
	// secret is the Reverb application's secret, from REVERB_APP_SECRET.
	// Keep it on the server.
	secret string
	// url is the Reverb server's origin, such as http://localhost:8080,
	// built from REVERB_SCHEME, REVERB_HOST and REVERB_PORT.
	url string
	// timeout limits each HTTP request to the broadcast server; zero is
	// ten seconds.
	timeout time.Duration
}

fn broadcasting_from_env(mut env Env) Broadcasting {
	host := env.string('REVERB_HOST', 'localhost').trim('[]')
	port := env.value('REVERB_PORT', 8080, parse_port)
	scheme := env.value('REVERB_SCHEME', 'http', parse_scheme)
	return Broadcasting{
		connection:       env.string('BROADCAST_CONNECTION', 'discard').to_lower()
		connections:      {
			'reverb':  BroadcastConnection{
				driver: 'reverb'
				app_id: env.string('REVERB_APP_ID', '')
				key:    env.string('REVERB_APP_KEY', '')
				secret: env.string('REVERB_APP_SECRET', '')
				url:    scheme + '://' + join_host_port(host, port)
			}
			'log':     BroadcastConnection{
				driver: 'log'
			}
			'discard': BroadcastConnection{
				driver: 'discard'
			}
		}
		queue_connection: env.string('BROADCAST_QUEUE_CONNECTION', '')
		queue:            env.string('BROADCAST_QUEUE', '')
	}
}

// join_host_port joins a host and a port as Go's net.JoinHostPort does,
// bracketing an IPv6 address.
fn join_host_port(host string, port int) string {
	if host.contains(':') {
		return '[${host}]:${port}'
	}
	return '${host}:${port}'
}

fn parse_scheme(value string) !string {
	scheme := value.to_lower()
	if scheme in ['http', 'https'] {
		return scheme
	}
	return error("isn't http or https")
}

// Reverb holds the settings of the Reverb server that the reverb:start
// command runs: the address it listens on and the applications it serves.
//
// reverb_from_env reads one application from the same REVERB_APP_ID,
// REVERB_APP_KEY and REVERB_APP_SECRET that the reverb broadcast
// connection publishes with, so the two agree without more settings. The
// server listens on REVERB_SERVER_HOST and REVERB_SERVER_PORT, which are
// apart from REVERB_HOST and REVERB_PORT, the address the application and
// browsers connect to.
pub struct Reverb {
pub mut:
	// host is the address the server listens on, from
	// REVERB_SERVER_HOST; 0.0.0.0 by default.
	host string = '0.0.0.0'
	// port is the TCP port the server listens on, from
	// REVERB_SERVER_PORT; 8080 by default.
	port int = 8080
	// path prefixes every route, such as /reverb, from
	// REVERB_SERVER_PATH. There's no prefix by default.
	path string
	// max_request_size limits the body of each HTTP API request in bytes,
	// from REVERB_MAX_REQUEST_SIZE. A larger request fails with a 413.
	// 10,000 by default.
	max_request_size i64 = 10_000
	// tls_certificate names the PEM file holding the certificate to serve
	// wss:// and https:// with, followed by any intermediate
	// certificates, from REVERB_SERVER_TLS_CERT. When it's empty, the
	// server speaks plain ws:// and http://. A relative path is under
	// App.base_path.
	tls_certificate string
	// tls_key names the PEM file holding the certificate's private key,
	// from REVERB_SERVER_TLS_KEY; tls_certificate's file when it's empty.
	tls_key string
	// apps lists the applications the server takes connections and events
	// for. reverb_from_env reads one when REVERB_APP_ID is set, and none
	// otherwise.
	apps []ReverbApp
}

// ReverbApp holds one application's credentials and the limits on its
// connections. new_reverb_app makes one with the defaults.
pub struct ReverbApp {
pub mut:
	// id is the ID the application publishes events with, from
	// REVERB_APP_ID.
	id string
	// key is the key browsers connect with, from REVERB_APP_KEY.
	key string
	// secret signs published events and channel authorizations, from
	// REVERB_APP_SECRET. Keep it on the server.
	secret string
	// allowed_origins lists the hosts browsers may connect from, from the
	// comma-separated REVERB_APP_ALLOWED_ORIGINS. The server matches each
	// against the host of a connection's Origin header. A * matches any
	// part of a host, as in *.example.com, and a lone *, the default,
	// allows every origin.
	allowed_origins []string
	// ping_interval is how long a connection may stay silent before the
	// server pings it, from REVERB_APP_PING_INTERVAL in seconds. The
	// server closes a connection that stays silent as long again. 60
	// seconds by default.
	ping_interval time.Duration
	// activity_timeout is how long browsers wait without hearing from the
	// server before they ping it, from REVERB_APP_ACTIVITY_TIMEOUT in
	// seconds; 30 seconds by default.
	activity_timeout time.Duration
	// max_message_size limits each message a browser sends in bytes, from
	// REVERB_APP_MAX_MESSAGE_SIZE; 10,000 by default.
	max_message_size int
	// max_connections limits how many connections the application may
	// hold open at once, from REVERB_APP_MAX_CONNECTIONS. Zero, the
	// default, sets no limit.
	max_connections int
	// max_channels_per_connection limits how many channels one connection
	// may subscribe to, from REVERB_APP_MAX_CHANNELS_PER_CONNECTION;
	// 1,000 by default.
	max_channels_per_connection int
	// client_events decides which browsers may send client events, such
	// as whispers, from REVERB_APP_ACCEPT_CLIENT_EVENTS_FROM: all, members
	// or none.
	client_events ClientEvents
	// rate_limit limits how many messages each connection may send. None,
	// the default, sets no limit; reverb_from_env sets it when
	// REVERB_APP_RATE_LIMITING_ENABLED is true.
	rate_limit ?ReverbRateLimit
}

// new_reverb_app returns an application with the given credentials and
// the default limits:
//
//	mut app := config.new_reverb_app('my-app', 'my-key', 'my-secret')
//	app.client_events = .from_none
pub fn new_reverb_app(id string, key string, secret string) ReverbApp {
	return ReverbApp{
		id:                          id
		key:                         key
		secret:                      secret
		allowed_origins:             ['*']
		ping_interval:               60 * time.second
		activity_timeout:            30 * time.second
		max_message_size:            10_000
		max_channels_per_connection: 1000
	}
}

// ClientEvents decides which browsers may send client events, the
// client- events that Echo's whisper sends to a channel's other
// subscribers.
pub enum ClientEvents {
	// from_members takes client events from connections subscribed to the
	// channel, and adds the sender's presence user_id to each.
	from_members
	// from_all takes client events from any connection, even one that
	// isn't subscribed to the channel.
	from_all
	// from_none takes no client events, and answers each with an error.
	from_none
}

// ReverbRateLimit holds how many messages a connection may send in each
// window.
pub struct ReverbRateLimit {
pub mut:
	// max_attempts is how many messages a connection may send in one
	// window, from REVERB_APP_RATE_LIMIT_MAX_ATTEMPTS; 60 by default.
	max_attempts int
	// decay is how long each window lasts from its first message, from
	// REVERB_APP_RATE_LIMIT_DECAY_SECONDS; 60 seconds by default.
	decay time.Duration
	// terminate closes a connection that goes over the limit, in place of
	// answering each extra message with an error, from
	// REVERB_APP_RATE_LIMIT_TERMINATE.
	terminate bool
}

fn reverb_from_env(mut env Env) Reverb {
	mut reverb := Reverb{
		host:             env.string('REVERB_SERVER_HOST', '0.0.0.0')
		port:             env.value('REVERB_SERVER_PORT', 8080, parse_port)
		path:             env.string('REVERB_SERVER_PATH', '')
		max_request_size: i64(env.value('REVERB_MAX_REQUEST_SIZE', 10_000, parse_count))
		tls_certificate:  env.string('REVERB_SERVER_TLS_CERT', '')
		tls_key:          env.string('REVERB_SERVER_TLS_KEY', '')
	}
	if _ := env.lookup('REVERB_APP_ID') {
		reverb.apps = [reverb_app_from_env(mut env)]
	}
	return reverb
}

fn reverb_app_from_env(mut env Env) ReverbApp {
	mut app := new_reverb_app(env.string('REVERB_APP_ID', ''), env.string('REVERB_APP_KEY',
		''), env.string('REVERB_APP_SECRET', ''))
	origins := env.list('REVERB_APP_ALLOWED_ORIGINS')
	if origins.len > 0 {
		app.allowed_origins = origins
	}
	app.ping_interval = env.value('REVERB_APP_PING_INTERVAL', 60, parse_seconds) * time.second
	app.activity_timeout = env.value('REVERB_APP_ACTIVITY_TIMEOUT', 30, parse_seconds) * time.second
	app.max_message_size = env.value('REVERB_APP_MAX_MESSAGE_SIZE', app.max_message_size,
		parse_count)
	app.max_connections = env.value('REVERB_APP_MAX_CONNECTIONS', 0, parse_count)
	app.max_channels_per_connection = env.value('REVERB_APP_MAX_CHANNELS_PER_CONNECTION',
		app.max_channels_per_connection, parse_count)
	app.client_events = env.value('REVERB_APP_ACCEPT_CLIENT_EVENTS_FROM', ClientEvents.from_members,
		parse_client_events)
	if env.bool('REVERB_APP_RATE_LIMITING_ENABLED', false) {
		app.rate_limit = ReverbRateLimit{
			max_attempts: env.value('REVERB_APP_RATE_LIMIT_MAX_ATTEMPTS', 60, parse_count)
			decay:        env.value('REVERB_APP_RATE_LIMIT_DECAY_SECONDS', 60, parse_seconds) * time.second
			terminate:    env.bool('REVERB_APP_RATE_LIMIT_TERMINATE', false)
		}
	}
	return app
}

// parse_seconds reads a length of time in seconds, which a zero would
// turn into an interval that's always over.
fn parse_seconds(value string) !int {
	n := value.int()
	if n < 1 || n.str() != value {
		return error("isn't a whole number of seconds from 1 up")
	}
	return n
}

fn parse_client_events(value string) !ClientEvents {
	return match value {
		'all' { ClientEvents.from_all }
		'members' { ClientEvents.from_members }
		'none' { ClientEvents.from_none }
		else { error("isn't all, members, or none") }
	}
}
