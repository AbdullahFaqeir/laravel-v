# Handlers

- [Introduction](#introduction)
- [Writing Handlers](#writing-handlers)
    - [Basic Handlers](#basic-handlers)
    - [Handler Modules](#handler-modules)
- [Handler Middleware](#handler-middleware)
- [Resource Handlers](#resource-handlers)
- [Dependency Injection](#dependency-injection)
- [Handling Failures](#handling-failures)

<a name="introduction"></a>
## Introduction

Instead of defining all of your request handling logic as closures in
your route files, you may organize it in handlers: plain functions,
grouped into a module per area of your application, as Laravel groups
them into controllers. The starter keeps them in `handlers/`, such as
`handlers/accounts` for logging in, registering and resetting passwords.

<a name="writing-handlers"></a>
## Writing Handlers

<a name="basic-handlers"></a>
### Basic Handlers

A handler is a public function from a request to a response:

```v
module users

import laravel.model
import laravel.web
import models

pub fn show(mut r web.Request) web.Response {
	user := model.from_route[models.User](r, 'user') or { return web.fail(err) }
	return web.view('users.profile', user)
}
```

Register it on a route by its name:

```v
import handlers.users

pub fn web_routes(mut route routing.Router, _ &config.Config) {
	route.get('/user/{user}', users.show)
}
```

The type of a handler is `web.Handler`, `fn (mut r web.Request)
web.Response`.

<a name="handler-modules"></a>
### Handler Modules

Each module of handlers is a directory of `handlers/`. The starter's:

```text
handlers/
├── accounts/     login.v, register.v, passwords.v, verification.v, confirm.v
├── dashboard/    dashboard.v
├── settings/     settings.v
└── welcome/      welcome.v
```

A module may keep private helpers and form structs beside its handlers:

```v
module accounts

struct LoginForm {
	email    string
	password string
	remember bool
}

fn (f &LoginForm) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.email, rule.required, rule.email),
		rule.field(&f.password, rule.required))
}

pub fn login(mut r web.Request) web.Response {
	form := r.validate[LoginForm]() or { return web.fail(err) }
	auth.attempt(mut r, form.email, form.password, form.remember) or { return web.fail(err) }
	return auth.redirect_intended_route('dashboard', {})
}
```

<a name="handler-middleware"></a>
## Handler Middleware

Middleware are attached to the routes, in your route files:

```v
mut users := route.middleware(web.Middleware(auth.Authenticate{}))
users.get('/profile', profile.show)
```

See [Middleware](middleware.md).

<a name="resource-handlers"></a>
## Resource Handlers

If you think of each model in your application as a resource, it is
typical to perform the same set of actions against each one. A module of
handlers named after the conventional actions registers in one call:

```v
route.resource('photos', routing.Resource{
	index:   photos.index
	create:  photos.create
	store:   photos.store
	show:    photos.show
	edit:    photos.edit
	update:  photos.update
	destroy: photos.destroy
})
```

| Verb | URI | Action | Route Name |
| --- | --- | --- | --- |
| GET | `/photos` | index | photos.index |
| GET | `/photos/create` | create | photos.create |
| POST | `/photos` | store | photos.store |
| GET | `/photos/{photo}` | show | photos.show |
| GET | `/photos/{photo}/edit` | edit | photos.edit |
| PUT/PATCH | `/photos/{photo}` | update | photos.update |
| DELETE | `/photos/{photo}` | destroy | photos.destroy |

Leave out the actions you don't need. `route.singleton` registers the
routes of a resource there is one of, such as `/profile`.

<a name="dependency-injection"></a>
## Dependency Injection

Handlers receive their dependencies from the request, which carries the
application: the database, the cache, the configuration, and the services
your application shares:

```v
pub fn store(mut r web.Request) web.Response {
	mut checkout := container.inject[billing.Checkout](r)
	checkout.pay(2_000) or { return web.fail(err) }
	return web.redirect('/orders')
}
```

See [Service Container](container.md).

<a name="handling-failures"></a>
## Handling Failures

Most framework functions return a result, so a handler handles failure
with `or`. `web.fail(err)` turns any error into a response: an error with
an HTTP status, such as a missing model's 404 or a validation error's
422, keeps it, and any other error is a 500 that is logged and reported.

```v
pub fn update(mut r web.Request) web.Response {
	mut post := model.from_route[models.Post](r, 'post') or { return web.fail(err) } // 404
	form := r.validate[UpdatePost]() or { return web.fail(err) } // 422, or back with errors
	model.update(r, mut post, {
		'title': form.title
	}) or { return web.fail(err) } // 500
	return web.redirect_route('posts.show', {
		'post': post.id.str()
	})
}
```

`web.abort(404)` and `web.abort_with(403, 'Not your post.')` stop with a
status of your choosing. See [Error Handling](errors.md).
