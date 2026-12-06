module broadcast

import context
import crypto.hmac
import crypto.md5
import crypto.sha256
import net.urllib
import time
import laravel.httpclient
import laravel.log

// Connection publishes broadcast messages to a backend such as Reverb,
// Log, Discard, or a test's fake.
pub interface Connection {
mut:
	publish(ctx context.Context, message Message) !
}

// Reverb publishes broadcasts to a Laravel Reverb server
// (https://reverb.laravel.com), or any server that speaks the Pusher HTTP
// API, and signs the grants of subscriptions to private and presence
// channels.
pub struct Reverb {
pub:
	// app_id is the application's ID, of ASCII letters, digits,
	// underscores and hyphens.
	app_id string
	// key is the public application key that browsers share.
	key string
	// secret signs API requests and channel grants. Keep it on the server.
	secret string
	// url is the server's HTTP or HTTPS origin without a path, such as
	// 'http://localhost:8080'.
	url string
	// timeout limits each HTTP request to the server; zero is ten seconds.
	timeout time.Duration
	// client sends the HTTP requests; none sends them through the client
	// of the application ctx carries, which httpclienttest fakes answer.
	client ?httpclient.Client
}

// validate checks that the connection's app_id, key, secret and url are
// set and well formed.
pub fn (r Reverb) validate() ! {
	mut id_ok := r.app_id != ''
	for b in r.app_id.bytes() {
		if !is_alphanumeric(b) && b != `_` && b != `-` {
			id_ok = false
		}
	}
	if !id_ok {
		return error('broadcast: Reverb needs an application ID of ASCII letters, digits, underscores, or hyphens: set REVERB_APP_ID')
	}
	if r.key == '' || r.secret == '' {
		return error("broadcast: Reverb needs the application's key and secret: set REVERB_APP_KEY and REVERB_APP_SECRET")
	}
	origin := urllib.parse(r.url) or { urllib.URL{} }
	has_user := if user := origin.user { user.username != '' || user.password_set } else { false }
	if origin.scheme !in ['http', 'https'] || origin.host == '' || has_user
		|| origin.path.trim('/') != '' || origin.raw_query != '' || origin.fragment != ''
		|| origin.opaque != '' {
		return error("broadcast: Reverb's URL must be an HTTP or HTTPS origin, such as http://localhost:8080: check REVERB_SCHEME, REVERB_HOST, and REVERB_PORT")
	}
}

// publish sends message to the Reverb server, in batches of up to 100
// channels. When a later batch fails, the earlier ones are published.
pub fn (r Reverb) publish(ctx context.Context, message Message) ! {
	r.validate()!
	path := '/apps/' + r.app_id + '/events'
	endpoint := r.url.trim_right('/') + path
	mut start := 0
	for start < message.channels.len {
		end := if start + 100 < message.channels.len { start + 100 } else { message.channels.len }
		body := event_body(message, message.channels[start..end])
		r.post(ctx, endpoint + '?' + r.signed_query(path, body, time.now().unix()), body)!
		start = end
	}
}

// event_body is the body of a request to publish an event, as the Pusher
// HTTP API reads it.
fn event_body(message Message, channels []Channel) string {
	mut out := '{"name":' + quote(message.name) + ',"channels":['
	out += channels.map(quote(it.str())).join(',')
	out += '],"data":' + quote(message.data)
	if message.socket != '' {
		out += ',"socket_id":' + quote(message.socket)
	}
	return out + '}'
}

fn (r Reverb) post(ctx context.Context, endpoint string, body string) ! {
	timeout := if r.timeout > 0 { r.timeout } else { 10 * time.second }
	client := r.client or {
		if _ := httpclient.client_of(ctx) {
			httpclient.timeout(timeout)
		} else {
			httpclient.new().timeout(timeout)
		}
	}
	res := client.timeout(timeout).body(body.bytes(), 'application/json').post(ctx, endpoint) or {
		// The URL carries the request's signature, and httpclient's
		// errors leave out its query string.
		return error('broadcast: publishing to Reverb failed: ${err.msg()}')
	}
	if res.status < 200 || res.status > 299 {
		mut reason := 'broadcast: Reverb refused the broadcast with HTTP ${res.status}'
		mut answer := res.body.bytestr()
		if answer.len > 1024 {
			answer = answer[..1024]
		}
		answer = answer.trim_space()
		if answer != '' {
			reason += ': ' + answer
		}
		return RejectedError{
			status:  res.status
			message: reason
		}
	}
}

// RejectedError reports that the broadcast server refused a publish with
// a status other than 2xx, such as a 401 for a wrong REVERB_APP_SECRET.
pub struct RejectedError {
	Error
pub:
	// status is the server's HTTP status.
	status int
	// message says why, with up to 1 KiB of the server's answer.
	message string
}

pub fn (e RejectedError) msg() string {
	return e.message
}

// permanent tells whether retrying the publish can't succeed: true for a
// 4xx other than 408, 409 and 429. Queued broadcasts stop retrying then.
pub fn (e RejectedError) permanent() bool {
	return httpclient.permanent_status(e.status)
}

// signed_query returns the query string that authenticates a request to
// path with body, as the Pusher HTTP API describes.
fn (r Reverb) signed_query(path string, body string, timestamp i64) string {
	query := 'auth_key=' + urllib.query_escape(r.key) + '&auth_timestamp=${timestamp}' +
		'&auth_version=1.0' + '&body_md5=' + md5.hexhash(body)
	return query + '&auth_signature=' + r.sign('POST\n' + path + '\n' + query)
}

// grant signs a socket's subscription to the channel named, with a
// presence channel's member data.
fn (r Reverb) grant(socket string, channel string, channel_data string) !Grant {
	r.validate()!
	mut signed := socket + ':' + channel
	if channel_data != '' {
		signed += ':' + channel_data
	}
	return Grant{
		auth:         r.key + ':' + r.sign(signed)
		channel_data: channel_data
	}
}

fn (r Reverb) sign(message string) string {
	return hmac.new(r.secret.bytes(), message.bytes(), sha256.sum, sha256.block_size).hex()
}

// Log is a Connection that logs each broadcast at info, without sending
// it anywhere: its event name, channels, payload and the socket left out.
// It helps during local development.
pub struct Log {
pub:
	// logger takes the broadcasts; nil is the default logger.
	logger &log.Logger = unsafe { nil }
}

// publish logs message at info.
pub fn (l Log) publish(ctx context.Context, message Message) ! {
	logger := if isnil(l.logger) { log.default_logger() } else { l.logger }
	mut attrs := [log.attr('event', message.name),
		log.attr('channels', message.channels.map(it.str()).join(', ')),
		log.attr('payload', message.data)]
	if message.socket != '' {
		attrs << log.attr('socket_id', message.socket)
	}
	logger.info(ctx, 'broadcasting event', ...attrs)
}

// Discard is a Connection that drops every broadcast without publishing
// or logging it.
pub struct Discard {}

// publish drops the message.
pub fn (d Discard) publish(_ context.Context, _ Message) ! {
}
