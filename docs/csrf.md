# CSRF Protection

- [Introduction](#introduction)
- [Preventing CSRF Requests](#preventing-csrf-requests)
    - [Excluding URIs](#excluding-uris)
    - [Same-Origin Requests](#same-origin-requests)
- [X-CSRF-TOKEN](#x-csrf-token)
- [X-XSRF-TOKEN](#x-xsrf-token)
- [Form Method Spoofing](#form-method-spoofing)

<a name="introduction"></a>
## Introduction

Cross-site request forgeries are a type of malicious exploit whereby
unauthorized commands are performed on behalf of an authenticated user.
Laravel for V protects the routes of `routes/web.v` against them with
the `ValidateCSRFToken` middleware of the `web` group.

<a name="preventing-csrf-requests"></a>
## Preventing CSRF Requests

The application keeps a CSRF token in each visitor's session. A request
that changes state (`POST`, `PUT`, `PATCH` or `DELETE`) passes when:

- the browser marks it as coming from the same origin with
  `Sec-Fetch-Site: same-origin`, as every modern browser does; or
- it carries the session's token in the `_token` field, the
  `X-CSRF-TOKEN` header or the `X-XSRF-TOKEN` header.

A request that does neither is refused with `419 CSRF token mismatch`.

In a view, `csrf_field()` writes the hidden field, and `csrf_token()` the
token itself:

```html
<form method="POST" action="/profile">
    {{ csrf_field() }}
    ...
</form>
```

In a handler, the token is the session's:

```v
mut s := r.session()
token := s.token()
```

<a name="excluding-uris"></a>
### Excluding URIs

Routes that are called from other sites, such as webhooks, are best
registered as [bare routes](routing.md#routes-without-middleware-groups),
which run no session. To exclude paths from the check instead, replace the
middleware with one that lists them:

```v
middleware: fn (mut m laravel.Middleware, _ &config.Config) {
	m.replace(middleware.ValidateCSRFToken{
		except: ['stripe/*', 'webhooks/*']
	})
}
```

<a name="same-origin-requests"></a>
### Same-Origin Requests

`origin_only: true` trusts only `Sec-Fetch-Site`, refusing other requests
with a 403, and sets no `XSRF-TOKEN` cookie. `allow_same_site: true` also
lets requests from another subdomain of the same site through.

<a name="x-csrf-token"></a>
## X-CSRF-TOKEN

Besides the form field, the middleware reads the `X-CSRF-TOKEN` header.
Store the token in a `meta` tag:

```html
<meta name="csrf-token" content="{{ csrf_token() }}">
```

and send it with your JavaScript's requests.

<a name="x-xsrf-token"></a>
## X-XSRF-TOKEN

The middleware sets an encrypted `XSRF-TOKEN` cookie with each response.
Libraries like Axios, and Inertia's client, send its value in the
`X-XSRF-TOKEN` header automatically on same-origin requests.

<a name="form-method-spoofing"></a>
## Form Method Spoofing

HTML forms can't send `PUT`, `PATCH` or `DELETE` requests. A `POST` form
with a hidden `_method` field reaches the route of that method, through the
`SpoofMethods` middleware (which also reads `X-HTTP-Method-Override`):

```html
<form action="/example" method="POST">
    <input type="hidden" name="_method" value="PUT">
    {{ csrf_field() }}
</form>
```
