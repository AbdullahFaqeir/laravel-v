# HTTP Client

- [Introduction](#introduction)
- [Making Requests](#making-requests)
    - [Request Data](#request-data)
    - [Headers and Authentication](#headers-and-authentication)
    - [Base URLs and URL Parameters](#base-urls-and-url-parameters)
    - [Timeouts](#timeouts)
    - [Retries](#retries)
    - [Error Handling](#error-handling)
    - [Typed JSON](#typed-json)
    - [Streamed Responses and Server-Sent Events](#streamed-responses-and-server-sent-events)
- [Reusable Clients](#reusable-clients)
- [The Transport](#the-transport)
- [Testing](#testing)

<a name="introduction"></a>
## Introduction

`laravel.httpclient` is a fluent API around an HTTP client of the
framework's own, for calling other services. It speaks HTTP/1.1 and
HTTP/2, follows redirects, decompresses gzip, goes through the proxies the
environment names, and logs and traces every attempt.

<a name="making-requests"></a>
## Making Requests

```v
res := httpclient.get(r, 'http://example.com')!
println(res.status)
println(res.text())
println(res.successful())
```

The response has `status`, `header`, `body` and `url` (after redirects),
and `text()`, `json[T]()`, `successful()`, `failed()`, `client_error()`
and `server_error()`.

<a name="request-data"></a>
## Request Data

```v
// JSON
httpclient.json({
	'name': 'Steve'
	'role': 'Network Administrator'
}).post(r, 'http://example.com/users')!

// A form
httpclient.form(httpclient.values({
	'name': 'Sara'
})).post(r, 'http://example.com/users')!

// Query parameters
httpclient.query(httpclient.values({
	'name': 'Taylor'
	'page': '1'
})).get(r, 'http://example.com/users')!

// Files, as multipart/form-data
httpclient.attach('report', httpclient.attach_file('q3.pdf')).form(httpclient.values({
	'quarter': 'Q3'
})).post(r, 'https://example.com/reports')!
```

`body` and `body_file` send a raw body; `attach_data` attaches bytes in
memory.

<a name="headers-and-authentication"></a>
## Headers and Authentication

```v
httpclient.header('X-First', 'foo').accept_json().get(r, url)!
httpclient.token('token').get(r, url)!                  // Authorization: Bearer token
httpclient.basic_auth('taylor@laravel.com', 'secret').get(r, url)!
```

<a name="base-urls-and-url-parameters"></a>
### Base URLs and URL Parameters

```v
github := httpclient.base_url('https://api.github.com').token(token)
repos := github.url_parameters('owner', 'laravel').get(r, '/users/{owner}/repos')!
```

`{name}` fills one escaped path segment; `{+name}` fills it as it is.

<a name="timeouts"></a>
## Timeouts

```v
httpclient.timeout(3 * time.second).get(r, url)!         // each attempt
httpclient.total_timeout(10 * time.second).get(r, url)!  // every retry together
httpclient.connect_timeout(time.second).get(r, url)!
```

A canceled request context, or a passed timeout, ends a request at once.

<a name="retries"></a>
## Retries

```v
httpclient.retry(3, 100 * time.millisecond).get(r, url)!
httpclient.retry(3, time.second, 2 * time.second, 4 * time.second).get(r, url)!
```

Retries honour `Retry-After`, and `retry_when` decides which failures
retry.

<a name="error-handling"></a>
## Error Handling

A response with an error status is not an error by itself, except
for the typed JSON verbs below, which need a successful response.
`ensure_successful()` makes one, on the client or the response:

```v
res := httpclient.ensure_successful().get(r, url) or {
	if err is httpclient.StatusError {
		// err.response.status, err.response.text()...
	}
	return web.fail(err)
}
```

Errors are a `ConnectionError` (with `timed_out()`), a `StatusError` or a
`DecodeError`. URLs in messages and logs lose their credentials and query
strings.

<a name="typed-json"></a>
## Typed JSON

```v
user := httpclient.token(token).get_json[GitHubUser](r, 'https://api.github.com/user')!
created := httpclient.json(NewPost{
	title: 'Hello'
}).post_json[Post](r, 'https://example.com/posts')!
```

<a name="streamed-responses-and-server-sent-events"></a>
## Streamed Responses and Server-Sent Events

`stream` returns the response once its headers arrive, with a body read as
it comes; `events` reads server-sent events from it:

```v
mut stream := httpclient.token(key).json(payload).stream(r, 'POST', url)!
mut events := httpclient.events(stream.body)
```

[`web.proxy`](responses.md#proxying-a-response) passes a stream on to the
visitor.

<a name="reusable-clients"></a>
## Reusable Clients

Every option returns a new client, so one can be kept as a template for
an API:

```v
fn stripe(ctx context.Context) httpclient.Client {
	return httpclient.base_url('https://api.stripe.com/v1').token(services.from(ctx).stripe_key).retry(2,
		200 * time.millisecond)
}
```

`before_sending` and `after_response` add hooks around each attempt, and
the `http` option changes the application's client:

```v
laravel.Options{
	http: fn (client httpclient.Client) httpclient.Client {
		return client.timeout(10 * time.second).header('User-Agent', 'example-app')
	}
}
```

<a name="the-transport"></a>
## The Transport

Requests go out over the module's own transport, which does what Go's
`http.Transport` does: HTTP/2 when the server chooses it (several
requests to a host as streams on one connection) and HTTP/1.1 otherwise,
gzip, idle connections kept for the next request (2 per host, 100 in
all, 90 seconds), and proxies from `http_proxy`, `https_proxy` and
`no_proxy`, including SOCKS5 and HTTPS proxies.

<a name="testing"></a>
## Testing

`httpclienttest.new` fakes the application's requests:

```v
fn test_the_weather_is_shown() {
	client := tests.new(laraveltest.Setup{})
	mut fake := httpclienttest.new(client.context())
	fake.respond('api.weather.test/*', httpclienttest.json({
		'temperature': 21
	})).prevent_stray_requests()

	client.get('/weather').assert_see('21')

	fake.assert_sent(fn (req &httpclienttest.Request) bool {
		return req.url.contains('city=Cairo')
	})
}
```

Answers are `status`, `text`, `json`, `sequence(...)` of answers in turn,
`failed_connection()` and `answer_func`. A request no pattern matches is
sent for real unless `prevent_stray_requests` is on.
