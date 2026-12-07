# URL Generation

- [Introduction](#introduction)
- [The Basics](#the-basics)
    - [Generating URLs](#generating-urls)
    - [Accessing the Current URL](#accessing-the-current-url)
- [URLs for Named Routes](#urls-for-named-routes)
    - [Signed URLs](#signed-urls)
- [URLs in Views](#urls-in-views)

<a name="introduction"></a>
## Introduction

The `laravel.urls` module builds URLs to paths and named routes, and signs
URLs so a link in an email works without logging in.

<a name="the-basics"></a>
## The Basics

<a name="generating-urls"></a>
### Generating URLs

`urls.to` returns an absolute URL for a path:

```v
link := urls.to(r, '/posts/1') // https://example.com/posts/1
```

In a request, URLs start at the scheme and host the request arrived at.
Elsewhere (a job, a command, an email) they start at `APP_URL`. A value
that already has a scheme or a host is returned as it is.

<a name="accessing-the-current-url"></a>
### Accessing the Current URL

```v
current := r.url()            // without the query string
full := r.full_url()          // with it
page2 := r.full_url_with_query({
	'page': ['2']
})
previous := r.previous_url()
```

<a name="urls-for-named-routes"></a>
## URLs for Named Routes

`urls.route` builds the URL of a named route. Parameters are given by
name; values that aren't parameters become the query string:

```v
route.get('/post/{post}', posts.show).name('post.show')

link := urls.route(r, 'post.show', {
	'post': '1'
})! // https://example.com/post/1

link2 := urls.route(r, 'post.show', {
	'post':   '1'
	'search': 'rocket'
})! // https://example.com/post/1?search=rocket
```

A name that doesn't exist, or a missing parameter, is an error. Route URLs
drop a trailing slash, so the home page's URL is the root alone.
`urls.has(r, name)` reports whether a route exists, and
`urls.route_path` builds the path without the scheme and host.

<a name="signed-urls"></a>
### Signed URLs

A signed URL has a signature in its query string that shows it hasn't
been changed since it was made, such as an unsubscribe link in an email:

```v
link := urls.signed_route(r, 'unsubscribe', {
	'user': '1'
})!

// Expires in 30 minutes.
expiring := urls.temporary_signed_route(r, 'unsubscribe', 30 * time.minute, {
	'user': '1'
})!
```

Signatures are an HMAC-SHA256 of the URL with `APP_KEY`, as Laravel makes
them, and `APP_PREVIOUS_KEYS` still verify while a key rotates.
`temporary_signed_route_until` takes an expiry time, and
`temporary_signed_url` signs a path that is not a named route.

Protect a route with the `ValidateSignature` middleware, which answers
403 for a URL that isn't signed or has expired:

```v
route.get('/unsubscribe/{user}', unsubscribe).name('unsubscribe').middleware(middleware.ValidateSignature{})
```

Or check in the handler:

```v
if !r.has_valid_signature() {
	return web.abort(403)
}
```

`APP_SIGNED_URL_IGNORE` lists query parameters that verifying ignores,
such as `utm_source`, so analytics parameters added later don't break a
link. `urls.verify` checks a path and query yourself, failing with
`urls.InvalidSignature` or `urls.ExpiredSignature`.

<a name="urls-in-views"></a>
## URLs in Views

```html
<a href="{{ url('/about') }}">About</a>
<a href="{{ route('post.show', post) }}">{{ post.title }}</a>
<a href="{{ route('post.show', post=1, search='rocket') }}">Search</a>
```

`route` fills a route's parameters by position, by name, or from a value's
`id`.
