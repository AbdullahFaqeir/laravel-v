module redis

import net.urllib
import time

// Options are how a client reaches its server, read from a connection's
// URL as go-redis's ParseURL reads it.
pub struct Options {
pub:
	// network is tcp or unix.
	network string = 'tcp'
	// addr is host:port, or a socket's path.
	addr     string
	host     string
	port     int
	username string
	password string
	db       int
	tls      bool
	// client_name names the connections in CLIENT LIST.
	client_name   string
	dial_timeout  time.Duration = 5 * time.second
	read_timeout  time.Duration = 3 * time.second
	write_timeout time.Duration = 3 * time.second
}

// parse_url reads a Redis URL: redis://[user:password@]host[:port][/db],
// rediss:// for TLS, or unix://[user:password@]/path, with the options db,
// client_name and the timeouts in the query, as go-redis does.
pub fn parse_url(raw string) !Options {
	u := urllib.parse(raw) or { return error('redis: ${err.msg()}') }
	match u.scheme {
		'redis', 'rediss' { return parse_tcp(u) }
		'unix' { return parse_unix(u) }
		else { return error('redis: invalid URL scheme: ${u.scheme}') }
	}
}

fn credentials(u urllib.URL) (string, string) {
	user := u.user or { return '', '' }
	if !user.password_set {
		// A user without a password is the password, as go-redis reads
		// redis://secret@host.
		return '', user.username
	}
	return user.username, user.password
}

fn parse_tcp(u urllib.URL) !Options {
	mut host := u.hostname()
	mut port := u.port()
	if host == '' {
		host = 'localhost'
	}
	if port == '' {
		port = '6379'
	}
	username, password := credentials(u)
	mut db := 0
	path := u.path.trim('/')
	if path != '' {
		db = parse_db(path)!
	}
	mut opts := Options{
		network:  'tcp'
		addr:     if host.contains(':') { '[${host}]:${port}' } else { '${host}:${port}' }
		host:     host
		port:     port.int()
		username: username
		password: password
		db:       db
		tls:      u.scheme == 'rediss'
	}
	return with_query(opts, u.query())
}

fn parse_unix(u urllib.URL) !Options {
	// V's urllib keeps unix:///path's slashes, which Go's reads as an
	// empty host and /path.
	path := if u.path == '' { '' } else { '/' + u.path.trim_left('/') }
	if path == '' {
		return error('redis: empty unix socket path')
	}
	username, password := credentials(u)
	opts := Options{
		network:  'unix'
		addr:     path
		username: username
		password: password
	}
	return with_query(opts, u.query())
}

fn parse_db(text string) !int {
	if text == '' || !text.bytes().all(it.is_digit()) {
		return error('redis: invalid database number: ${go_quote(text)}')
	}
	return text.int()
}

fn with_query(opts Options, q urllib.Values) !Options {
	mut o := opts
	for key, values in q.to_map() {
		value := if values.len > 0 { values[0] } else { '' }
		match key {
			'db' {
				o = Options{
					...o
					db: parse_db(value)!
				}
			}
			'client_name' {
				o = Options{
					...o
					client_name: value
				}
			}
			'dial_timeout' {
				o = Options{
					...o
					dial_timeout: parse_duration(key, value)!
				}
			}
			'read_timeout' {
				o = Options{
					...o
					read_timeout: parse_duration(key, value)!
				}
			}
			'write_timeout' {
				o = Options{
					...o
					write_timeout: parse_duration(key, value)!
				}
			}
			'protocol', 'max_retries', 'min_retry_backoff', 'max_retry_backoff', 'pool_fifo',
			'pool_size', 'pool_timeout', 'min_idle_conns', 'max_idle_conns', 'max_active_conns',
			'conn_max_idle_time', 'conn_max_lifetime', 'skip_verify' {}
			else {
				return error('redis: unexpected option: ${key}')
			}
		}
	}
	return o
}

// parse_duration reads a duration as go-redis does: a number of seconds,
// or a Go duration such as 500ms.
fn parse_duration(name string, value string) !time.Duration {
	if value == '' {
		return 0
	}
	if value.bytes().all(it.is_digit()) {
		return value.i64() * time.second
	}
	units := {
		'ns': i64(1)
		'us': 1000
		'ms': 1000_000
		's':  1000_000_000
		'm':  60 * i64(1000_000_000)
		'h':  3600 * i64(1000_000_000)
	}
	for unit in ['ns', 'us', 'ms', 's', 'm', 'h'] {
		if value.ends_with(unit) {
			number := value[..value.len - unit.len]
			if number != '' && number.bytes().all(it.is_digit() || it == `.`) {
				return time.Duration(i64(number.f64() * f64(units[unit])))
			}
		}
	}
	return error('redis: invalid ${name} duration: ${go_quote(value)}')
}

// go_quote quotes s as Go's %q does for the strings these messages show.
fn go_quote(s string) string {
	mut out := []u8{cap: s.len + 2}
	out << `"`
	for c in s.bytes() {
		match c {
			`"`, `\\` {
				out << `\\`
				out << c
			}
			`\n` {
				out << `\\`
				out << `n`
			}
			`\t` {
				out << `\\`
				out << `t`
			}
			else {
				out << c
			}
		}
	}
	out << `"`
	return out.bytestr()
}
