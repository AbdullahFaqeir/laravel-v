module social

import context
import x.json2
import laravel.config
import laravel.httpclient

// Driver says how a provider logs users in: one of Laravel's, or an
// OAuth2 provider the application adds.
interface Driver {
	flow(ctx context.Context, provider string) !Flow
}

// Flow is how one provider logs users in.
struct Flow {
	client        config.OAuthClient
	authorize_url string
	token_url     string
	// scopes are asked for on every login.
	scopes []string
	// profile returns the user's profile from the token endpoint's
	// response. user sets its provider and token.
	profile fn (ctx context.Context, issued &Tokens) !Profile = unsafe { nil }
}

// NotConfigured is the error of a provider without credentials. Its
// warning tells the developer what to set.
struct NotConfigured {
	Error
	warning string
}

fn (e NotConfigured) msg() string {
	return e.warning
}

// OAuth2 is an OAuth 2.0 provider that an application adds under a name of
// its own in laravel.Options.social_providers, or a package adds with
// Registrar.social_provider, such as GitLab:
//
//	'gitlab': social.OAuth2{
//		authorize_url: 'https://gitlab.com/oauth/authorize'
//		token_url:     'https://gitlab.com/oauth/token'
//		scopes:        ['openid', 'profile', 'email']
//		client_id:     env.string('GITLAB_CLIENT_ID', '')
//		client_secret: env.string('GITLAB_CLIENT_SECRET', '')
//		user:          social.user_info('https://gitlab.com/oauth/userinfo')
//	}
//
// Once the code is traded for tokens, Laravel calls user with the access
// token to read the user's Profile, then sets the profile's provider and
// token itself. The client's credentials go to token_url in the form, as
// client_id and client_secret. The login fails with a ProviderError when
// user fails or returns a profile without an id.
pub struct OAuth2 {
pub:
	// authorize_url is where the provider asks the user to approve your
	// application. It may hold query parameters of its own.
	authorize_url string
	// token_url is where Laravel trades the callback's code for tokens.
	token_url string
	// scopes are asked for on every login.
	scopes []string
	// client_id is the public OAuth client identifier. While it's empty,
	// redirect and user fail with not_configured.
	client_id string
	// client_secret is the private OAuth client secret.
	client_secret string
	// redirect_uri is the callback URL registered with the provider. A path
	// resolves against app.url. Empty, it's /auth/{provider}/callback.
	redirect_uri string
	// user reads the user's profile from the provider's API with the access
	// token in token, such as user_info does. It's required. Set
	// Profile.email_verified only from a field in which the provider says
	// it verified the address.
	user fn (ctx context.Context, token Token) !Profile = unsafe { nil }
}

// has_user reports whether p has its user function.
pub fn (p OAuth2) has_user() bool {
	return p.user != unsafe { nil }
}

fn (o OAuth2) flow(_ context.Context, provider string) !Flow {
	if o.client_id == '' {
		return NotConfigured{
			warning: 'set the client_id of the ${provider} social provider to log in with it'
		}
	}
	user_of := o.user
	return Flow{
		client:        config.OAuthClient{
			client_id:     o.client_id
			client_secret: o.client_secret
			redirect_uri:  o.redirect_uri
		}
		authorize_url: o.authorize_url
		token_url:     o.token_url
		scopes:        o.scopes.clone()
		profile:       fn [user_of, provider] (ctx context.Context, issued &Tokens) !Profile {
			found := user_of(ctx, issued.token()) or {
				return provider_error(provider, "couldn't fetch the ${label(provider)} profile: ${err.msg()}")
			}
			if found.id == '' {
				return provider_error(provider, 'the ${label(provider)} profile has no ID')
			}
			return found
		}
	}
}

// user_info returns an OAuth2.user function that reads the user's profile
// from url, a user info endpoint that answers with OpenID Connect's
// standard claims: sub is Profile.id, preferred_username its nickname,
// picture its avatar, and name, email and email_verified fill the fields
// of those names. Profile.raw holds every claim. The function fails when
// the endpoint fails or sends no sub.
pub fn user_info(url string) fn (ctx context.Context, token Token) !Profile {
	return fn [url] (ctx context.Context, token Token) !Profile {
		claims := get_json(ctx, url, {
			'Authorization': 'Bearer ' + token.access
			'Accept':        'application/json'
		})!.as_map()
		if text(claims, 'sub') == '' {
			return error('the user info has no sub')
		}
		mut verified := false
		if claim := claims['email_verified'] {
			if claim is bool {
				verified = claim
			} else if claim is string {
				verified = claim == 'true'
			}
		}
		return Profile{
			id:             text(claims, 'sub')
			name:           text(claims, 'name')
			nickname:       text(claims, 'preferred_username')
			email:          text(claims, 'email')
			email_verified: verified && text(claims, 'email') != ''
			avatar:         text(claims, 'picture')
			raw:            claims
		}
	}
}

// Drivers are the providers that an application and its packages add, by
// name, which laravel.new puts in the application's context.
@[heap]
pub struct Drivers {
pub:
	providers map[string]OAuth2
}

const drivers_key = 'laravel.social.drivers'

// with_drivers returns a copy of ctx with the providers an application
// adds. An application's contexts carry them already.
pub fn with_drivers(ctx context.Context, providers map[string]OAuth2) context.Context {
	return context.with_value(ctx, drivers_key, context.Any(&Drivers{
		providers: providers.clone()
	}))
}

// driver_of returns the driver of provider: one the application or a
// package added, or else Laravel's.
fn driver_of(ctx context.Context, provider string) ?Driver {
	if v := ctx.value(drivers_key) {
		if v is &Drivers {
			if added := v.providers[provider] {
				return Driver(added)
			}
		}
	}
	return match provider {
		google { Driver(GoogleDriver{}) }
		github { Driver(GitHubDriver{}) }
		microsoft { Driver(MicrosoftDriver{}) }
		else { none }
	}
}

// get_json gets url with header, and returns its JSON.
fn get_json(ctx context.Context, url string, header map[string]string) !json2.Any {
	status, body := send(ctx, httpclient.headers(header), 'GET', url)!
	if status < 200 || status > 299 {
		return error('HTTP ${status}: ${body}')
	}
	return json2.decode[json2.Any](body)!
}
