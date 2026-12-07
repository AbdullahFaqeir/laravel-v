# Routing

- [Basic Routing](#basic-routing)
    - [The Default Route Files](#the-default-route-files)
    - [Available Router Methods](#available-router-methods)
    - [Redirect Routes](#redirect-routes)
    - [View Routes](#view-routes)
    - [Listing Your Routes](#listing-your-routes)
- [Route Parameters](#route-parameters)
    - [Required Parameters](#required-parameters)
    - [Optional Parameters](#optional-parameters)
    - [Wildcard Parameters](#wildcard-parameters)
    - [Parameter Constraints](#parameter-constraints)
- [Named Routes](#named-routes)
- [Route Groups](#route-groups)
    - [Middleware](#middleware)
    - [Prefixes](#prefixes)
    - [Name Prefixes](#name-prefixes)
    - [Subdomain Routing](#subdomain-routing)
- [Resource Routes](#resource-routes)
- [Route Model Binding](#route-model-binding)
- [Fallback Routes](#fallback-routes)
- [Timeouts and Request Limits](#timeouts-and-request-limits)
- [Routes Without Middleware Groups](#routes-without-middleware-groups)

<a name="basic-routing"></a>
## Basic Routing

The most basic routes take a URI and a handler, a function from a request
to a response:

```v
route.get('/greeting', fn (mut r web.Request) web.Response {
	return web.text('Hello World')
})
```

<a name="the-default-route-files"></a>
### The Default Route Files

Routes are registered by route files: functions that receive a
`routing.Router` and the configuration. The starter's are in `routes/`,
and `bootstrap/app.v` lists them:

```v
module routes

import laravel.config
import laravel.routing
import handlers.users

pub fn web_routes(mut route routing.Router, _ &config.Config) {
	route.get('/user', users.index)
}
```

```v
laravel.Options{
	routes: laravel.Routes{
		web:    routes.web_routes
		api:    routes.api_routes
		health: '/up'
	}
}
```

Routes in the `web` file run the `web` middleware group, which provides
features like session state and CSRF protection. Routes in the `api` file
are stateless, run the `api` group, and are prefixed with `/api`; change
the prefix with `api_prefix`. An API route always answers errors as JSON.

`health` names a path, such as `/up`, that answers `GET` with a 200 before
any middleware runs, for load balancers and uptime monitors.

> [!NOTE]
> The route files are named `web_routes` and `api_routes` rather than
> `web` and `api`, since a function named `web` would clash with the
> `laravel.web` import in the same file.

<a name="available-router-methods"></a>
### Available Router Methods

The router allows you to register routes that respond to any HTTP verb:

```v
route.get(uri, handler)
route.post(uri, handler)
route.put(uri, handler)
route.patch(uri, handler)
route.delete(uri, handler)
route.options(uri, handler)
```

A `GET` route also answers `HEAD`. `match` answers several verbs, and
`any` all of them:

```v
route.match(['GET', 'POST'], '/search', search)
route.any('/webhook', webhook)
```

A path with routes for other verbs answers `405 Method Not Allowed` with
an `Allow` header. HTML forms can't send `PUT`, `PATCH` or `DELETE`, so a
form's hidden `_method` field is read as the method (see
[CSRF Protection](csrf.md)).

<a name="redirect-routes"></a>
### Redirect Routes

```v
route.redirect('/here', '/there')
route.permanent_redirect('/posts/{post}', '/articles/{post}')
```

The destination may use the path's parameters.

<a name="view-routes"></a>
### View Routes

A route that only shows a view or an Inertia page needs no handler:

```v
route.view('/about', 'about', web.nothing)
route.view('/welcome', 'welcome', WelcomePage{
	name: 'Taylor'
})
route.inertia('/pricing', 'Pricing')
```

<a name="listing-your-routes"></a>
### Listing Your Routes

```sh
v run . route:list
v run . route:list -v                     # with each route's middleware
v run . route:list --path=api --method=GET
v run . route:list --json
```

<a name="route-parameters"></a>
## Route Parameters

<a name="required-parameters"></a>
### Required Parameters

Capture a segment of the URI with a parameter in braces, and read it with
`path_value`, or `path_int` for a number:

```v
route.get('/user/{id}', fn (mut r web.Request) web.Response {
	id := r.path_int('id') or { return web.fail(err) }
	return web.text('User ${id}')
})

route.get('/posts/{post}/comments/{comment}', fn (mut r web.Request) web.Response {
	return web.text('${r.path_value('post')} / ${r.path_value('comment')}')
})
```

`path_int` fails with a 404 for text that isn't a number. Parameters are
decoded, so `/user/caf%C3%A9` reads `café`.

The router picks the most specific route: a literal segment beats a
parameter, which beats a wildcard, so `/users/create` reaches its own route
before `/users/{user}`. Two routes that could match the same request stop
the application when it starts.

<a name="optional-parameters"></a>
### Optional Parameters

A parameter followed by `?` may be left out; only the last parameters of a
path may be optional:

```v
route.get('/archive/{year?}/{month?}', fn (mut r web.Request) web.Response {
	year := r.path_value('year') // '' when the URI was /archive
	return web.text(year)
})
```

<a name="wildcard-parameters"></a>
### Wildcard Parameters

A parameter ending in `...` matches the rest of the path, slashes
included, and must come last:

```v
route.get('/files/{path...}', fn (mut r web.Request) web.Response {
	return web.text(r.path_value('path')) // docs/2026/report.pdf
})
```

<a name="parameter-constraints"></a>
### Parameter Constraints

`where` restricts a parameter's values; a request that doesn't fit is a
404 before the route's middleware run. The `routing` module has the
common constraints:

```v
route.get('/user/{id}', show_user).where('id', routing.number)
route.get('/user/{name}', show_by_name).where('name', routing.alpha)
route.get('/orders/{order}', show_order).where('order', routing.uuid)
route.get('/category/{category}', show_category).where('category', routing.in_list('movie',
	'song', 'painting'))
route.get('/search/{query}', search).where('query', routing.matches('[a-z0-9-]+'))
```

The constraints are `number`, `alpha`, `alpha_numeric`, `uuid`, `ulid`,
`in_list` and `matches` (a whole-text regular expression), or any
`fn (value string) bool` of your own. A router's `where` applies to every
route it registers.

<a name="named-routes"></a>
## Named Routes

Named routes allow the convenient generation of URLs and redirects:

```v
route.get('/user/profile', show_profile).name('profile')
```

Generate a URL with `urls.route`, or redirect to one with
`web.redirect_route`. Parameters are given by name, and values that
aren't parameters become the query string:

```v
link := urls.route(r, 'profile', {})!

// /user/1/profile?photos=yes
link2 := urls.route(r, 'users.profile', {
	'id':     '1'
	'photos': 'yes'
})!

return web.redirect_route('profile', {})
```

In a request, URLs start at the scheme and host the request arrived at;
elsewhere, at `APP_URL`. A wrong name or a missing parameter is an error,
and a `redirect_route` that can't be built answers 500. Views build URLs
with the `route(...)` helper (see [Views](views.md)).

Check which route answered a request with `route_is`, which takes
wildcards:

```v
if r.route_is('admin.*') {
	// ...
}
```

<a name="route-groups"></a>
## Route Groups

Route groups share attributes, such as middleware or a prefix, across a
number of routes. Each method of a router returns a new router with the
attribute added, so routers nest naturally:

```v
mut admin := route.prefix('/admin').name('admin.').middleware(web.Middleware(auth.Authenticate{}))
admin.get('/users', admin_users).name('users') // GET /admin/users, named admin.users
```

`group` registers routes through a function, to indent them under their
shared settings:

```v
route.prefix('/admin').group(fn (mut route routing.Router) {
	route.get('/users', admin_users)
	route.get('/settings', admin_settings)
})
```

<a name="middleware"></a>
### Middleware

```v
mut users := route.middleware(web.Middleware(auth.Authenticate{}))
users.get('/dashboard', dashboard.show)

// A route's own middleware run after its router's.
users.post('/logout', accounts.logout).middleware(middleware.throttle_per_minute(6))

// Skip middleware of a type, wherever it was attached.
route.post('/webhooks/stripe', stripe_webhook).without(middleware.ValidateCSRFToken{})
```

<a name="prefixes"></a>
### Prefixes

```v
mut admin := route.prefix('/admin')
admin.get('/users', admin_users) // matches /admin/users
```

<a name="name-prefixes"></a>
### Name Prefixes

```v
mut admin := route.name('admin.')
admin.get('/users', admin_users).name('users') // named admin.users
```

<a name="subdomain-routing"></a>
### Subdomain Routing

`domain` restricts routes to a host pattern. A label in braces is a
parameter, read with `path_value`; more specific domains are tried first:

```v
mut accounts := route.domain('{account}.example.com')
accounts.get('/user/{id}', fn (mut r web.Request) web.Response {
	return web.text('${r.path_value('account')}: ${r.path_value('id')}')
})
```

<a name="resource-routes"></a>
## Resource Routes

`resource` registers the conventional routes of a resource, for each
handler you give, named `<name>.<action>`:

```v
route.resource('photos', routing.Resource{
	index:   photos.index   // GET /photos              photos.index
	create:  photos.create  // GET /photos/create       photos.create
	store:   photos.store   // POST /photos             photos.store
	show:    photos.show    // GET /photos/{photo}      photos.show
	edit:    photos.edit    // GET /photos/{photo}/edit photos.edit
	update:  photos.update  // PUT/PATCH /photos/{photo} photos.update
	destroy: photos.destroy // DELETE /photos/{photo}   photos.destroy
})
```

The member's parameter is the singular of the name (`blog-posts` has
`{blog_post}`), or the one `parameter` names. `singleton` does the same
for a resource there is one of, such as `/profile`, with
`routing.Singleton`.

<a name="route-model-binding"></a>
## Route Model Binding

`model.from_route` finds the model a route parameter names, and answers 404
when there is none:

```v
route.get('/posts/{post}', fn (mut r web.Request) web.Response {
	post := model.from_route[models.Post](r, 'post') or { return web.fail(err) }
	return web.json(post)
})
```

By default it looks the parameter up by `id`. Name another column in the
route, `/posts/{post:slug}`, or with a `route_key_name` method on the
model. Nested routes find only their parent's children:

```v
post := model.from_route[models.Post](r, 'post') or { return web.fail(err) }
comment := model.related[models.Comment, models.Post](post, 'comments').from_route(r,
	'comment') or { return web.fail(err) }
```

See [Models](models.md#route-model-binding).

<a name="fallback-routes"></a>
## Fallback Routes

`fallback` answers requests under its router's prefix that no route and
no public file answers. A path under the API prefix that no route answers
gets a JSON 404 from the API's own fallback, after any of yours:

```v
route.fallback(fn (mut r web.Request) web.Response {
	return web.abort(404)
})
```

<a name="timeouts-and-request-limits"></a>
## Timeouts and Request Limits

A route has 30 seconds to answer, its middleware included; past that it
answers `503 Service Unavailable` and the request's context ends. Change
it for a router or a route, or remove it with zero:

```v
route.post('/reports', generate_report).timeout(2 * time.minute)
route.get('/exports/{id}', download_export).timeout(0)
```

Requests are limited in how large a body, how many fields and how many
uploads they may send; going over is a `413`. Raise a limit for one route,
or remove it with `web.no_limit`:

```v
route.post('/videos', store_video).limits(web.Limits{
	uploads: 512 * 1024 * 1024
})
```

`raw_body()` leaves a route's body unparsed for the handler, and
`handle('POST /path', handler)` mounts a handler that reads the body
itself.

<a name="routes-without-middleware-groups"></a>
## Routes Without Middleware Groups

Routes that should run neither the web nor the api group, such as
webhooks that use no session and no CSRF token, go in a `bare` route
file. The global middleware still runs:

```v
laravel.Routes{
	web:  routes.web_routes
	bare: fn (mut route routing.Router, _ &config.Config) {
		route.post('/webhooks/stripe', webhooks.stripe)
	}
}
```

`static(dir)` serves a directory's files for `GET` requests no route
answers, before the fallback.
