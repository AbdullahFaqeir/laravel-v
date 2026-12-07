# Social Login

- [Introduction](#introduction)
- [Configuration](#configuration)
- [Authentication](#authentication)
    - [Routing](#routing)
    - [Scopes and Parameters](#scopes-and-parameters)
    - [Failures](#failures)
- [Other Providers](#other-providers)
- [Testing](#testing)

<a name="introduction"></a>
## Introduction

`laravel.auth.social` lets users log in with Google, Microsoft and
GitHub, in the shape of Laravel Socialite: Google and Microsoft through
OpenID Connect, GitHub (and GitHub Enterprise Server) through OAuth, and
any other OAuth 2 provider you add.

<a name="configuration"></a>
## Configuration

Each provider reads its client from the environment:

```ini
GITHUB_CLIENT_ID=your-client-id
GITHUB_CLIENT_SECRET=your-client-secret
GITHUB_REDIRECT_URI=https://example.com/auth/github/callback
```

`GOOGLE_*` and `MICROSOFT_*` work the same way. `GITHUB_URL` points at a
GitHub Enterprise Server, and `MICROSOFT_TENANT` picks Microsoft's
tenant (`common` by default).

<a name="authentication"></a>
## Authentication

<a name="routing"></a>
### Routing

Two routes make a login: one sends the user to the provider, and one
receives them back:

```v
route.get('/auth/{provider}/redirect', fn (mut r web.Request) web.Response {
	return social.redirect(mut r, r.path_value('provider'))
})

route.get('/auth/{provider}/callback', fn (mut r web.Request) web.Response {
	profile := social.user(mut r, r.path_value('provider')) or { return web.fail(err) }
	user, _ := model.update_or_create[models.User](r, {
		'email': profile.email
	}, {
		'name': profile.name
	}) or { return web.fail(err) }
	auth.login(mut r, user, true) or { return web.fail(err) }
	return web.redirect('/dashboard')
})
```

The profile has the provider's `id`, `name`, `nickname`, `email`,
`email_verified`, `avatar`, the `token`, and the provider's `raw` answer.
A login keeps its state and PKCE verifier in the session, so its callback
works once.

<a name="scopes-and-parameters"></a>
### Scopes and Parameters

```v
return social.redirect_with(mut r, 'github', social.Options{
	scopes: ['repo']
	params: {
		'login': ['taylorotwell']
	}
})
```

<a name="failures"></a>
### Failures

A cancelled login is a 403 (`social.denied`), a callback that matches no
login a 403 (`social.invalid_state`), an unconfigured provider a 404 with
a warning naming the variables to set, and a provider that fails or can't
be trusted a reported 502 (`social.ProviderError`).

<a name="other-providers"></a>
## Other Providers

Add any OAuth 2 provider in `social_providers`:

```v
laravel.Options{
	social_providers: {
		'gitlab': social.OAuth2{
			authorize_url: 'https://gitlab.com/oauth/authorize'
			token_url:     'https://gitlab.com/oauth/token'
			scopes:        ['openid', 'profile', 'email']
			client_id:     os.getenv('GITLAB_CLIENT_ID')
			client_secret: os.getenv('GITLAB_CLIENT_SECRET')
			user:          social.user_info('https://gitlab.com/oauth/userinfo')
		}
	}
}
```

<a name="testing"></a>
## Testing

```v
client.fake_social('github', social.Profile{
	id:    '1'
	name:  'Taylor'
	email: 'taylor@example.com'
}).get('/auth/github/callback').assert_redirect('/dashboard')
```
