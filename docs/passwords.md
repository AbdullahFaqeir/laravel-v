# Resetting Passwords

- [Introduction](#introduction)
- [Routing](#routing)
    - [Requesting the Password Reset Link](#requesting-the-password-reset-link)
    - [Resetting the Password](#resetting-the-password)
- [Customization](#customization)

<a name="introduction"></a>
## Introduction

Most web applications provide a way for users to reset their forgotten
passwords. `laravel.auth` mails a reset link and checks it, so you only
write the pages. The starter has them in `handlers/accounts/passwords.v`.

The user type is a `mail.Recipient`: it has a `mail_address()` method,
as the starter's `models.User` does.

<a name="routing"></a>
## Routing

Four routes make the flow. The reset route must be named
`password.reset` and take a `{token}`; the application doesn't start
without it:

```v
guests.get('/forgot-password', accounts.show_forgot_password).name('password.request')
guests.post('/forgot-password', accounts.send_reset_link).name('password.email')
guests.get('/reset-password/{token}', accounts.show_reset_password).name('password.reset')
guests.post('/reset-password', accounts.reset_password).name('password.store')
```

<a name="requesting-the-password-reset-link"></a>
### Requesting the Password Reset Link

```v
pub fn send_reset_link(mut r web.Request) web.Response {
	form := r.validate[ForgotPasswordForm]() or { return web.fail(err) }
	auth.send_reset_link[models.User](mut r, form.email) or { return web.fail(err) }
	return web.back().with('status', 'A reset link will be sent if the account exists.')
}
```

The link works once, for an hour. The cache keeps a keyed hash of its
token, never the token, and asking again within a minute sends nothing.
The email is queued, and its view is `laravel::auth.reset-password`.

<a name="resetting-the-password"></a>
### Resetting the Password

The link brings the token in its path and the email in its query string:

```v
pub fn reset_password(mut r web.Request) web.Response {
	form := r.validate[ResetPasswordForm]() or { return web.fail(err) }
	auth.reset_password[models.User](mut r, form.email, form.token, form.password) or {
		return web.fail(err)
	}
	return web.redirect_route('login', {}).with('status', 'Your password has been reset.')
}
```

`reset_password` hashes the new password, saves it, and ends the user's
other sessions. A wrong or expired token fails as a validation error.

<a name="customization"></a>
## Customization

`validate_reset_token` checks a link without using it, such as before
showing the form, and `send_reset_link_with` sends an email of your own
with the link:

```v
auth.send_reset_link_with[models.User](mut r, form.email, fn (ctx context.Context, user models.User, link string) ! {
	mail.to(user).queue(ctx, ResetLink{
		link: link
	})!
})!
```

Replace Laravel's email view with your own file at
`resources/views/vendor/laravel/auth/reset-password.html`.
