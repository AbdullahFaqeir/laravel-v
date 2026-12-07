# HTTP Responses

- [Creating Responses](#creating-responses)
    - [Strings, HTML and JSON](#strings-html-and-json)
    - [Attaching Headers to Responses](#attaching-headers-to-responses)
    - [Attaching Cookies to Responses](#attaching-cookies-to-responses)
- [Redirects](#redirects)
    - [Redirecting to Named Routes](#redirecting-to-named-routes)
    - [Redirecting With Flashed Session Data](#redirecting-with-flashed-session-data)
- [Other Response Types](#other-response-types)
    - [View Responses](#view-responses)
    - [File Responses](#file-responses)
    - [File Downloads](#file-downloads)
    - [Streamed Responses](#streamed-responses)
    - [Streamed JSON Responses](#streamed-json-responses)
    - [Event Streams](#event-streams)
    - [Proxying a Response](#proxying-a-response)
- [Work After the Response](#work-after-the-response)

<a name="creating-responses"></a>
## Creating Responses

<a name="strings-html-and-json"></a>
### Strings, HTML and JSON

Every handler returns a `web.Response`. The `web` module makes the common
ones:

```v
return web.text('Hello World')                   // text/plain
return web.html('<h1>Hello</h1>')                // text/html
return web.json({'name': 'Abigail', 'state': 'CA'})
return web.created(post)                         // JSON with a 201
return web.no_content()                          // 204
```

`web.json` writes any value as Go's `json.Marshal` does: a struct's fields
in order (following `@[json: 'name']`), a map's keys sorted, times in RFC
3339, and `<`, `>` and `&` escaped. Optional fields that are `none` are
left out. A value it can't write, such as `NaN`, makes the response a
server error.

<a name="attaching-headers-to-responses"></a>
### Attaching Headers to Responses

Responses are values: each method returns a new one, so they chain:

```v
return web.text('Hello World')
	.with_status(200)
	.with_header('Content-Type', 'text/plain; charset=utf-8')
	.with_header('X-Header-One', 'Header Value')
```

<a name="attaching-cookies-to-responses"></a>
### Attaching Cookies to Responses

```v
return web.text('Saved').with_cookie(cookie.new('theme', 'dark', 30 * 24 * time.hour))
return web.text('Saved').with_cookie(cookie.forever('locale', 'fr'))
return web.text('Bye').without_cookie('theme')
```

`cookie.new` takes a lifetime, `cookie.session` lasts until the browser
closes, and `cookie.forever` lasts the 400 days browsers allow. Cookies
are HttpOnly, take the session cookie's path, domain, `Secure` and
`SameSite`, and are encrypted by `EncryptCookies` unless its `except`
lists them. A cookie too large for browsers fails the response in debug
and testing.

<a name="redirects"></a>
## Redirects

```v
return web.redirect('/home/dashboard')
return web.back() // to the previous page
```

`with_query` and `with_fragment` add to a redirect's location:

```v
return web.redirect('/posts/42').with_query({
	'tab': ['comments']
}).with_fragment('latest')
```

<a name="redirecting-to-named-routes"></a>
### Redirecting to Named Routes

```v
return web.redirect_route('login', {})
return web.redirect_route('profile', {
	'id': '1'
})
```

A wrong name or parameter makes the response a 500, since a broken link is
the application's fault.

<a name="redirecting-with-flashed-session-data"></a>
### Redirecting With Flashed Session Data

`with` flashes a value to the session for the next request:

```v
return web.redirect('/dashboard').with('status', 'Profile updated!')
```

The next page reads it from the session (`session('status')` in a view;
see [Session](session.md)).

<a name="other-response-types"></a>
## Other Response Types

<a name="view-responses"></a>
### View Responses

```v
return web.view('hello', HelloPage{
	name: 'Taylor'
})
```

See [Views](views.md), and [Inertia](inertia.md) for `inertia.render`.

<a name="file-responses"></a>
### File Responses

`web.file` shows a file in the browser, such as an image or a PDF, without
holding it in memory. It answers range and conditional requests as Go's
`http.ServeContent` does, and takes the type from the extension or the
first bytes:

```v
return web.file('/srv/reports/q3.pdf')
return web.disk_file(storage.from(r), 'reports/q3.pdf') // from a storage disk
return web.content('greeting.txt', 'Hello')             // from memory
```

<a name="file-downloads"></a>
### File Downloads

```v
return web.download('/srv/invoices/42.pdf', 'Invoice 42.pdf')
return web.disk_download(storage.from(r), 'invoices/42.pdf', 'Invoice 42.pdf')
```

`web.attachment(name, reader)` sends whatever a reader reads as a
download, and `stream_download` a body you write as it is sent:

```v
return web.stream_download('users.csv', fn (mut w web.StreamWriter) ! {
	w.write_string('name\nTaylor\n')!
})
```

<a name="streamed-responses"></a>
### Streamed Responses

`web.stream` writes the body after the handler returns, each write sent
to the client at once:

```v
return web.stream(fn [steps] (mut w web.StreamWriter) ! {
	for step in steps {
		w.write_string(step + '\n')!
	}
})
```

A write fails with `web.ClientGone` once the client leaves; returning that
error stops the stream cleanly. Any other error is reported and cuts the
connection.

<a name="streamed-json-responses"></a>
### Streamed JSON Responses

`stream_json` sends a JSON array an item at a time, so a large result
needn't fit in memory:

```v
ctx := r.ctx // the request's context, which the stream keeps
return web.stream_json[User](fn [ctx] (send fn (User) !) ! {
	mut pages := model.query[User]().chunk_by_id(ctx, 500)
	for {
		users := pages.next()!
		if users.len == 0 {
			break
		}
		for user in users {
			send(user)!
		}
	}
})
```

`web.JsonStream` puts the array under a key of an object.

<a name="event-streams"></a>
### Event Streams

`web.events` answers a browser's `EventSource` with server-sent events.
While it is quiet it sends a comment every 15 seconds, and it ends with a
`</stream>` event:

```v
return web.events(fn [tasks] (yield fn (web.Event) bool) {
	for task in tasks {
		if !yield(web.event('task-added', task)) {
			return
		}
	}
})
```

An event's data is text, JSON (`web.event_data`), or a view rendered with
the request's helpers (`web.partial`). `stream_events` takes a producer
that may fail.

<a name="proxying-a-response"></a>
### Proxying a Response

`web.proxy` passes a streamed [HTTP client](http-client.md) response on,
without the headers of one connection or its `Set-Cookie`:

```v
mut upstream := httpclient.stream(r, 'GET', 'https://files.example.com/report.pdf') or {
	return web.fail(err)
}
return web.proxy(upstream)
```

<a name="work-after-the-response"></a>
## Work After the Response

`r.on_finish` runs cleanups in order once the response has been sent, and
`laravel.background` runs work on a thread of its own after it (see
[Background Work](background.md)):

```v
r.on_finish(fn () {
	os.rm('/tmp/upload.part') or {}
})
```

`res.then(fn)` defers work until the response is finished, with the
request in hand; an error from it turns the response into an error
response.
