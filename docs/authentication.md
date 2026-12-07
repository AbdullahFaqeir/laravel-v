# Authentication

- [Introduction](#introduction)
    - [Starter Kits](#starter-kits)
- [Authentication Quickstart](#authentication-quickstart)
    - [The Session Guard](#the-session-guard)
    - [Retrieving the Authenticated User](#retrieving-the-authenticated-user)
    - [Protecting Routes](#protecting-routes)
    - [Login Throttling](#login-throttling)
- [Manually Authenticating Users](#manually-authenticating-users)
    - [Remembering Users](#remembering-users)
    - [Other Authentication Methods](#other-authentication-methods)
- [Logging Out](#logging-out)
    - [Invalidating Sessions on Other Devices](#invalidating-sessions-on-other-devices)
- [Password Confirmation](#password-confirmation)
- [API Tokens and Request Guards](#api-tokens-and-request-guards)
- [Custom User Providers](#custom-user-providers)
- [Users Outside Requests](#users-outside-requests)
- [Testing](#testing)

<a name="introduction"></a>
## Introduction

Many web applications let their users log in. `laravel.auth` keeps the
logged-in user's ID in the session with a remember-me cookie, checks
passwords hashed with bcrypt, and provides the middleware, password reset
and email verification flows a login needs.

<a name="starter-kits"></a>
### Starter Kits

The starter application has accounts, as Laravel's React starter kit
does: login, logout, registration, password reset, email verification,
password confirmation and settings pages, in `handlers/accounts` and
`handlers/settings`, with feature tests for each flow. Start from there.

<a name="authentication-quickstart"></a>
## Authentication Quickstart

<a name="the-session-guard"></a>
### The Session Guard

`auth.Session[User]` finds the logged-in user from the session. Add it to
the web middleware group, after `StartSession`:

```v
middleware: fn (mut m laravel.Middleware, _ &config.Config) {
	m.web << auth.Session[models.User]{}
}
```

The user type is a model with `email`, `password` and `remember_token`
columns. `username: 'username'` logs users in by another column.

<a name="retrieving-the-authenticated-user"></a>
### Retrieving the Authenticated User

```v
pub fn show(mut r web.Request) web.Response {
	user := auth.user[models.User](r) or { return web.text('Hello, guest') }
	return web.text('Hello, ${user.name}')
}
```

`auth.check(r)` reports whether someone is logged in, and `auth.id(r)`
returns their ID.

<a name="protecting-routes"></a>
### Protecting Routes

```v
mut users := route.middleware(web.Middleware(auth.Authenticate{}))
users.get('/dashboard', dashboard.show)

mut guests := route.middleware(web.Middleware(auth.RedirectIfAuthenticated{}))
guests.get('/login', accounts.show_login).name('login')
```

`Authenticate` answers a guest with a 401: a browser goes to the route
named `login`, which remembers the page it wanted, and a JSON client gets
`{"message": "Unauthenticated."}`. `RedirectIfAuthenticated` sends a
logged-in user to the `dashboard` route.

<a name="login-throttling"></a>
### Login Throttling

Limit failed logins with [rate limiting](rate-limiting.md); the starter
lets an email fail five times a minute from one address.

<a name="manually-authenticating-users"></a>
## Manually Authenticating Users

`auth.attempt` checks an email and password, and logs the user in:

```v
pub fn login(mut r web.Request) web.Response {
	form := r.validate[LoginForm]() or { return web.fail(err) }
	auth.attempt(mut r, form.email, form.password, form.remember) or { return web.fail(err) }
	return auth.redirect_intended_route('dashboard', {})
}
```

Wrong credentials fail as a validation error on `email`: "These
credentials do not match our records." Logging in gives the session a new
ID, and a password hashed with outdated settings is hashed again.
`redirect_intended` sends the user to the page they wanted before
logging in, or a fallback.

`auth.validate[User](r, login, password)` checks credentials without
logging in, and `auth.login(mut r, user, remember)` logs in a user you
already have, as after registration.

<a name="remembering-users"></a>
### Remembering Users

With `remember` true, a remember-me cookie keeps the user logged in after
their session ends.

<a name="other-authentication-methods"></a>
### Other Authentication Methods

`auth.check_password(r, password)` checks the logged-in user's password,
and the `auth.current_password` validation rule checks a form field
against it. `auth.update_password(mut r, password)` changes it.

<a name="logging-out"></a>
## Logging Out

```v
pub fn logout(mut r web.Request) web.Response {
	auth.logout(mut r) or { return web.fail(err) }
	return web.redirect('/')
}
```

`logout` ends the session and gives it a new CSRF token.

<a name="invalidating-sessions-on-other-devices"></a>
### Invalidating Sessions on Other Devices

`update_password` and `reset_password` end the user's other sessions, on
the session stores that know a session's user (`database`, `redis`).

<a name="password-confirmation"></a>
## Password Confirmation

`auth.RequirePassword` asks users to confirm their password before a
sensitive action. A request that hasn't confirmed in the last
`AUTH_PASSWORD_TIMEOUT` seconds (three hours) goes to the
`password.confirm` route and comes back after; a JSON request gets a 423:

```v
mut confirmed := users.middleware(web.Middleware(auth.RequirePassword{}))
confirmed.get('/settings/security', security.show)
```

The confirmation page's handler calls `auth.confirm_password(mut r,
password)`.

<a name="api-tokens-and-request-guards"></a>
## API Tokens and Request Guards

`auth.via` is a request guard that finds the user itself, such as by an
API token:

```v
tokens := auth.via[models.User](fn (r &web.Request) !(models.User, bool) {
	token := r.bearer_token()
	if token == '' {
		return models.User{}, false
	}
	user := model.query[models.User]().where_eq('api_token', token).first(r) or {
		return models.User{}, false
	}
	return user, true
})

m.api << tokens
```

<a name="custom-user-providers"></a>
## Custom User Providers

`auth.ModelUsers` finds users with model queries. Replace it for a user
type with your own `auth.Users[U]`, such as one that leaves out suspended
accounts:

```v
laravel.Options{
	users: [laravel.users[models.User](ActiveUsers{})]
}
```

A provider implements `find`, `find_for_login`, `update_password` and
`update_remember_token`; it may keep a `ModelUsers` field for the ones it
doesn't change.

<a name="users-outside-requests"></a>
## Users Outside Requests

A job or a command acts for a user with `auth.with_user`:

```v
as_user := auth.with_user(ctx, user)
// auth.user, auth.can and auth.authorize now see the user in as_user.
```

<a name="testing"></a>
## Testing

```v
fn test_the_dashboard_needs_a_login() {
	client := tests.new(laraveltest.Setup{})
	client.get('/dashboard').assert_redirect('/login')

	user := client.create(factories.user())
	client.acting_as(user).get('/dashboard').assert_ok()
}
```

`with_token(token)` sends a bearer token, and `assert_authenticated`,
`assert_authenticated_as` and `assert_guest` check who is logged in.
