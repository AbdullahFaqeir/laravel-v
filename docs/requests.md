# HTTP Requests

- [Introduction](#introduction)
- [Interacting With the Request](#interacting-with-the-request)
    - [Request Path, Host and Method](#request-path-host-and-method)
    - [Request Headers](#request-headers)
    - [Request IP Address](#request-ip-address)
    - [Content Negotiation](#content-negotiation)
- [Input](#input)
    - [Retrieving Input](#retrieving-input)
    - [Binding Input Into Structs](#binding-input-into-structs)
    - [Query Strings](#query-strings)
    - [JSON Bodies](#json-bodies)
    - [Input Trimming and Normalization](#input-trimming-and-normalization)
    - [Old Input](#old-input)
    - [Cookies](#cookies)
- [Files](#files)
    - [Retrieving Uploaded Files](#retrieving-uploaded-files)
    - [Storing Uploaded Files](#storing-uploaded-files)
- [Request Limits](#request-limits)
- [The Request as a Context](#the-request-as-a-context)

<a name="introduction"></a>
## Introduction

`web.Request` is the HTTP request your application is handling: its
method, path, headers, cookies, input and uploaded files. Every handler and
middleware receives it as `mut r web.Request`.

<a name="interacting-with-the-request"></a>
## Interacting With the Request

<a name="request-path-host-and-method"></a>
### Request Path, Host and Method

```v
method := r.method            // GET
path := r.path                // /café/menu, decoded
raw := r.raw_path             // /caf%C3%A9/menu, as the client sent it
query := r.raw_query          // page=2&sort=new
url := r.url()                // https://example.com/caf%C3%A9/menu
full := r.full_url()          // https://example.com/caf%C3%A9/menu?page=2&sort=new
host := r.host()              // example.com:8443
name := r.hostname()          // example.com
secure := r.is_secure()
```

`path_is` checks the path against patterns with `*` wildcards, and
`route_is` checks the name of the route that matched:

```v
if r.path_is('admin/*') {
	// ...
}
if r.route_is('admin.*') {
	// ...
}
```

`full_url_with_query` and `full_url_without_query` add or remove query
parameters from the current URL, and `previous_url()` is the page the
visitor came from.

<a name="request-headers"></a>
### Request Headers

```v
value := r.header_value('X-Header-Name')
token := r.bearer_token()   // from Authorization: Bearer ...
agent := r.user_agent()
```

<a name="request-ip-address"></a>
### Request IP Address

`r.ip` is the visitor's address. Behind a load balancer, list your
proxies so it's read from `X-Forwarded-For` (see
[Trusted Proxies](middleware.md#trusted-proxies)).

<a name="content-negotiation"></a>
### Content Negotiation

```v
if r.expects_json() {
	// an XHR or a request that accepts JSON, or an API route
}
if r.accepts('text/html', 'application/json') {
	// ...
}
preferred := r.prefers('text/html', 'application/json')
```

`wants_json`, `is_json`, `is_ajax` and `is_prefetch` answer the other
usual questions.

<a name="input"></a>
## Input

<a name="retrieving-input"></a>
### Retrieving Input

`input` reads a top-level field from the body (a form or JSON), then from
the query string, and `query_value` reads the query string alone:

```v
name := r.input('name')
page := r.query_value('page')
if r.has_query('preview') {
	// ...
}
```

`form()` returns the body's fields as strings, and `fields()` returns them
with their JSON types, so a handler can tell a missing field from one of
another type.

<a name="binding-input-into-structs"></a>
### Binding Input Into Structs

Most handlers bind the input into a struct of the fields they expect.
`validate` binds and validates in one step, answering with the errors when
the input isn't valid (see [Validation](validation.md)):

```v
struct StorePost {
	title     string
	body      string
	published bool
	tags      []string
}

pub fn store(mut r web.Request) web.Response {
	form := r.validate[StorePost]() or { return web.fail(err) }
	// form.title, form.tags...
	return web.redirect('/posts')
}
```

`bind[T]` binds without validating. The body may be JSON, a URL-encoded
form or a multipart form; nested fields use brackets in forms
(`user[name]`, `tags[]`) and objects in JSON. Field names follow the
`@[json: 'name']` attribute, and a field marked `@[json: '-']` or `@[skip]`
never receives input. A value that can't be read as its field's type is a
validation error naming the field.

<a name="query-strings"></a>
### Query Strings

`query[T]` binds the query string. A field keeps its default value when
the query sends it blank or invalid, which suits filters:

```v
struct IssueFilters {
	state string = 'open'
	page  int    = 1
	label string
}

filters := r.query[IssueFilters]() or { return web.fail(err) }
```

<a name="json-bodies"></a>
### JSON Bodies

`json[T]` reads a JSON body into a value; integers past 2^53 stay exact.

```v
event := r.json[WebhookEvent]() or { return web.fail(err) }
```

<a name="input-trimming-and-normalization"></a>
### Input Trimming and Normalization

The global `TrimStrings` and `ConvertEmptyStrings` middleware trim every
string of the input (but passwords) and turn empty strings into null.
Fields may also carry transforms as attributes:

```v
struct SignUp {
	email string @[laravel.validation.Lowercase]
}
```

<a name="old-input"></a>
### Old Input

`with_input()` flashes the request's input to the session, without
password fields, so the next page's form can show what was typed. A
failed `validate` does it for you. Views read it with `old('email')`.

```v
return web.back().with_input()
```

<a name="cookies"></a>
### Cookies

Cookies are encrypted by the `EncryptCookies` middleware, so a request
sees their plain values:

```v
theme := r.cookie_value('theme')
if c := r.cookie('theme') {
	println(c.value)
}
```

See [Responses](responses.md#attaching-cookies-to-responses) to set them.

<a name="files"></a>
<a name="retrieving-uploaded-files"></a>
## Files

### Retrieving Uploaded Files

Uploaded files bind into fields of type `?&web.Upload`, or
`[]&web.Upload` for several:

```v
struct UpdateAvatar {
	avatar ?&web.Upload
}

fn (f &UpdateAvatar) rules() validation.Rules {
	return validation.rules_for(f, rule.field_named('avatar', rule.required, rule.image,
		rule.max(2048)))
}
```

An upload's `content_type()` and `extension()` are read from its bytes,
never from what the client claimed; `name()` is the file name the client
sent, `size()` its size and `open()` a reader of its contents.

<a name="storing-uploaded-files"></a>
### Storing Uploaded Files

`store` writes an upload to a [storage disk](filesystem.md), named 40
random characters and its extension, and returns its path; `store_as`
names it:

```v
form := r.validate[UpdateAvatar]() or { return web.fail(err) }
avatar := form.avatar or { return web.abort(422) }
path := avatar.store(r, storage.use('public'), 'avatars') or { return web.fail(err) }
```

Uploads live in temporary files that are removed once the response has
been sent.

<a name="request-limits"></a>
## Request Limits

A request may send a 2 MiB body, a 16 MiB multipart body, 1,000 fields
(`SERVER_MAX_INPUT_VARS`) and 20 files (`SERVER_MAX_FILE_UPLOADS`). Going
over answers `413 Content Too Large`. Raise them per route with
`.limits(web.Limits{...})`; see [Routing](routing.md#timeouts-and-request-limits).

<a name="the-request-as-a-context"></a>
## The Request as a Context

A request is a `context.Context`, so you pass it wherever a function takes
a context: queries, the cache, logging, dispatching jobs. Its context ends
when the client leaves or the route's timeout passes, which interrupts a
running query:

```v
posts := model.query[Post]().latest('id').limit(10).get(r) or { return web.fail(err) }
```

`r.id` is the request's ID, sent back in `X-Request-Id` and written on
every log line logged with the request.
