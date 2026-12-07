# Email Verification

- [Introduction](#introduction)
    - [Database Preparation](#database-preparation)
- [Routing](#routing)
    - [The Email Verification Notice](#the-email-verification-notice)
    - [The Email Verification Handler](#the-email-verification-handler)
    - [Resending the Verification Email](#resending-the-verification-email)
    - [Protecting Routes](#protecting-routes)
- [Customization](#customization)

<a name="introduction"></a>
## Introduction

Many web applications require users to verify their email addresses
before using the application. `laravel.auth` mails a signed verification
link, checks it, and marks the address verified.

<a name="database-preparation"></a>
### Database Preparation

The user's table needs an `email_verified_at` column, which the
starter's users migration has:

```v
table.timestamp('email_verified_at').nullable()
```

and the model a matching field:

```v
email_verified_at ?time.Time
```

<a name="routing"></a>
## Routing

The verification route must be named `verification.verify` and take
`{id}` and `{hash}`; the application doesn't start without them. The
starter's routes:

```v
mut users := route.middleware(web.Middleware(auth.Authenticate{}))
users.get('/verify-email', accounts.show_verify_email).name('verification.notice')
mut limited := users.middleware(web.Middleware(middleware.throttle_per_minute(6)))
limited.get('/verify-email/{id}/{hash}', accounts.verify_email).name('verification.verify')
limited.post('/email/verification-notification', accounts.resend_verification).name('verification.send')
```

<a name="the-email-verification-notice"></a>
### The Email Verification Notice

Send the link when a user registers:

```v
auth.send_verification_link(r, user) or { return web.fail(err) }
```

and show a page asking them to click it at `verification.notice`.

<a name="the-email-verification-handler"></a>
### The Email Verification Handler

```v
pub fn verify_email(mut r web.Request) web.Response {
	auth.verify_email[models.User](mut r) or { return web.fail(err) }
	return auth.redirect_intended_route('dashboard', {})
}
```

`verify_email` checks the signed link against the logged-in user and sets
`email_verified_at`. Another user's link is `auth.InvalidVerificationLink`,
a 403.

<a name="resending-the-verification-email"></a>
### Resending the Verification Email

```v
pub fn resend_verification(mut r web.Request) web.Response {
	user := auth.user[models.User](r) or { return web.fail(auth.Unauthenticated{}) }
	auth.send_verification_link(r, user) or { return web.fail(err) }
	return web.back().with('status', 'verification-link-sent')
}
```

<a name="protecting-routes"></a>
### Protecting Routes

`auth.RequireVerifiedEmail` lets only verified users through, sending
the others to `verification.notice`:

```v
mut verified := users.middleware(web.Middleware(auth.RequireVerifiedEmail{}))
verified.get('/dashboard', dashboard.show).name('dashboard')
```

<a name="customization"></a>
## Customization

`send_verification_link_with` sends an email of your own with the link,
and `verification_link` builds the link alone. Replace Laravel's email
view with `resources/views/vendor/laravel/auth/verify-email.html`. A
custom `auth.Users` marks an address verified with a
`mark_email_as_verified` method.
