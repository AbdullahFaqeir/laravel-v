// Module social logs users in through Google, GitHub, Microsoft and the
// providers an application adds, with OAuth and OpenID Connect, after the
// Go port's auth/social.
//
// redirect starts the login by sending the user to the provider, and user
// checks the callback and returns the user's Profile. The application then
// finds or creates its own user from the profile and logs them in with
// auth.login.
//
// Both routes need a session, so register them with the web routes:
//
//	route.get('/auth/{provider}/redirect', fn (mut r web.Request) web.Response {
//		return social.redirect(mut r, r.path_value('provider'))
//	})
//	route.get('/auth/{provider}/callback', fn (mut r web.Request) web.Response {
//		profile := social.user(mut r, r.path_value('provider')) or { return web.fail(err) }
//		// Find or create the user by profile.provider and profile.id, then
//		// log them in with auth.login.
//	})
//
// An application adds other providers, such as GitLab or Okta, as OAuth2
// providers in laravel.Options.social_providers.
module social

import context
import crypto.rand
import crypto.sha256
import encoding.base64
import net.urllib
import time
import x.json2
import laravel.config
import laravel.httpclient
import laravel.inertia
import laravel.log
import laravel.session
import laravel.urls
import laravel.web

// The providers Laravel knows. A route parameter may name the provider
// straight away, since redirect and user answer any other name with 404.
pub const google = 'google'
pub const github = 'github'
pub const microsoft = 'microsoft'

// Profile is who the provider says the user is, with the tokens it issued.
pub struct Profile {
pub mut:
	// provider is the provider that logged the user in.
	provider string
	// id is the user's stable identifier at the provider. Match accounts by
	// provider and id, not by email address alone.
	id string
	// name is the user's full name, if the provider gave one.
	name string
	// nickname is the user's username, such as their GitHub login. Google
	// and Microsoft leave it empty.
	nickname string
	// email is the user's address as the provider reported it, verified or
	// not. Use verified_email to match existing accounts.
	email string
	// email_verified reports whether the provider verified that the user
	// owns email.
	email_verified bool
	// avatar is the URL of the user's picture. Microsoft leaves it empty.
	avatar string
	// token holds the OAuth tokens issued to call the provider's API as the
	// user.
	token Token
	// raw is everything the provider said: the ID token's claims for Google
	// and Microsoft, GitHub's /user response, or what an OAuth2 provider's
	// user function sets.
	raw map[string]json2.Any
}

// verified_email returns email when the provider verified it, and ''
// otherwise. Link existing accounts only by a verified address, so an
// unverified one can't claim another user's account.
pub fn (p &Profile) verified_email() string {
	return if p.email_verified { p.email } else { '' }
}

// Token holds the OAuth access and refresh tokens a provider issued. Its
// str redacts them, but its JSON doesn't, so encrypt it before keeping
// it.
pub struct Token {
pub mut:
	// access is the OAuth access token.
	access string
	// refresh is the OAuth refresh token, if the provider issued one.
	refresh string
	// expires_at is when access expires, or the zero time when the provider
	// didn't say.
	expires_at time.Time
	// scopes are the OAuth scopes the user granted.
	scopes []string
}

// str shows the token with its access and refresh tokens redacted.
pub fn (t Token) str() string {
	refresh := if t.refresh == '' { '""' } else { '[redacted]' }
	return '{access: [redacted] refresh: ${refresh} expires_at: ${t.expires_at} scopes: ${t.scopes}}'
}

// not_configured is the error of a provider whose client ID or secret
// isn't set: a 404 that doesn't show the configuration, while a warning
// in the log names what to set.
pub const not_configured = web.HttpError{
	status: 404
}

// denied is the 403 error user returns when the user cancelled at the
// provider.
pub const denied = web.HttpError{
	status:  403
	message: 'The login was cancelled.'
}

// invalid_state is the 403 error user returns when the callback's state
// doesn't match a login the session started, such as a replayed or
// expired callback URL.
pub const invalid_state = web.HttpError{
	status:  403
	message: 'The login has expired. Please try again.'
}

// ProviderError is what user returns when a provider fails, refuses the
// token exchange, or answers with what doesn't pass the checks. It answers
// with 502 Bad Gateway, and is reported with its reason.
pub struct ProviderError {
	Error
pub:
	// provider is the provider that failed.
	provider string
	// reason says how it failed, for the log.
	reason string
}

pub fn (e ProviderError) msg() string {
	return 'social: ' + e.reason
}

// code is 502 Bad Gateway.
pub fn (e ProviderError) code() int {
	return 502
}

fn provider_error(provider string, reason string) IError {
	return ProviderError{
		provider: provider
		reason:   reason
	}
}

// Options add to the authorization redirect of redirect_with.
@[params]
pub struct Options {
pub:
	// scopes are OAuth scopes to ask for besides the provider's own, such
	// as repo for GitHub's repositories.
	scopes []string
	// params are more query parameters of the provider's authorization URL,
	// such as prompt or login_hint. redirect_with panics when one is a
	// parameter social login sets itself: client_id, redirect_uri,
	// response_type, scope, state, code_challenge or
	// code_challenge_method.
	params map[string][]string
}

// reserved are the parameters social login sets on the authorization URL.
const reserved = ['client_id', 'redirect_uri', 'response_type', 'scope', 'state', 'code_challenge',
	'code_challenge_method']

// redirect sends the user to the provider to log in, asking for the
// provider's own profile and email scopes. An Inertia visit gets a 409
// with X-Inertia-Location, so the browser visits the provider in full.
//
// It fails with not_configured when the provider's credentials aren't
// set, answers 404 for an unknown provider, and panics when r has no
// session.
pub fn redirect(mut r web.Request, provider string) web.Response {
	return redirect_with(mut r, provider)
}

// redirect_with starts a login like redirect, with the scopes and
// authorization parameters of opts:
//
//	return social.redirect_with(mut r, social.github, scopes: ['repo'])
//
// It panics when opts.params sets a parameter social login sets itself,
// or when r has no session.
pub fn redirect_with(mut r web.Request, provider string, opts Options) web.Response {
	for name, _ in opts.params {
		if name in reserved {
			panic('social: social login sets the ${name} parameter itself')
		}
	}
	d := driver_of(r, provider) or { return web.abort(404) }
	if _ := fake_of(r, provider) {
		return inertia.location('https://social.fake/${provider}/authorize')
	}
	f := flow_of(r, provider, d) or { return web.fail(err) }
	login := PendingLogin{
		state:        rand_text()
		verifier:     rand_text() + rand_text()
		callback_url: callback_url(r, provider, f.client)
	}
	authorize := f.authorization(login, opts) or {
		return web.fail(provider_error(provider, "${label(provider)}'s authorization URL is invalid: ${err.msg()}"))
	}
	mut s := r.session()
	session.put(mut s, session_key(provider), login)
	return inertia.location(authorize)
}

// authorization returns the URL at which the provider asks the user to
// approve the login, with the scopes and parameters of opts.
fn (f &Flow) authorization(login PendingLogin, opts Options) !string {
	mut authorize := urllib.parse(f.authorize_url)!
	mut scopes := f.scopes.clone()
	for scope in opts.scopes {
		if scope !in scopes {
			scopes << scope
		}
	}
	challenge := sha256.sum(login.verifier.bytes())
	// The authorization URL may carry parameters of its own, such as a
	// tenant, which the login's join.
	mut query := httpclient.parse_query(authorize.raw_query)
	for name, values in opts.params {
		query[name] = values.clone()
	}
	for name, value in {
		'client_id':             f.client.client_id
		'redirect_uri':          login.callback_url
		'response_type':         'code'
		'scope':                 scopes.join(' ')
		'state':                 login.state
		'code_challenge':        raw_url_encode(challenge)
		'code_challenge_method': 'S256'
	} {
		query[name] = [value]
	}
	authorize.raw_query = query.encode()
	return authorize.str()
}

// user checks the OAuth callback on r, trades its code for tokens, and
// returns the user's Profile. A login's state works once, so callbacks
// can't be replayed.
//
// It returns denied when the user cancelled at the provider,
// invalid_state when the callback matches no login the session started,
// not_configured when the provider's credentials aren't set, a
// ProviderError when the provider fails or can't be trusted, and a 404
// for an unknown provider. It panics when r has no session.
pub fn user(mut r web.Request, provider string) !Profile {
	d := driver_of(r, provider) or { return web.HttpError{
		status: 404
	} }
	if faked := fake_of(r, provider) {
		if err := faked.err {
			return err
		}
		return faked.profile
	}
	f := flow_of(r, provider, d)!
	login, code := callback(mut r, provider)!
	issued := exchange(r, provider, f, login, code)!
	mut profile := f.profile(r, issued)!
	profile.provider = provider
	profile.token = issued.token()
	return profile
}

// PendingLogin is a login waiting for its callback, kept in the session.
struct PendingLogin {
	state        string
	verifier     string
	callback_url string
}

// callback checks the callback's state against the session's pending
// login, forgets the login once its state matches, and returns it with
// the callback's code.
fn callback(mut r web.Request, provider string) !(PendingLogin, string) {
	mut s := r.session()
	key := session_key(provider)
	login := session.value[PendingLogin](mut s, key) or { return invalid_state }
	if !same(r.query_value('state'), login.state) {
		return invalid_state
	}
	s.forget(key)

	mut reason := r.query_value('error')
	if reason != '' {
		if reason == 'access_denied' {
			return denied
		}
		description := r.query_value('error_description')
		if description != '' {
			reason += ': ' + description
		}
		return provider_error(provider, '${label(provider)} returned ${reason} to the callback')
	}
	code := r.query_value('code')
	if code == '' {
		return invalid_state
	}
	return login, code
}

// same compares two strings in time that doesn't depend on where they
// differ, as Go's subtle.ConstantTimeCompare.
fn same(a string, b string) bool {
	if a.len != b.len {
		return false
	}
	mut diff := u8(0)
	for i in 0 .. a.len {
		diff |= a[i] ^ b[i]
	}
	return diff == 0
}

// flow_of returns how provider logs users in, or not_configured with a
// warning that says what to set.
fn flow_of(r &web.Request, provider string, d Driver) !Flow {
	return d.flow(r, provider) or {
		if err is NotConfigured {
			log.from(r).in_package('laravel/auth/social').warn(r, err.warning)
			return not_configured
		}
		return err
	}
}

fn callback_url(r &web.Request, provider string, client config.OAuthClient) string {
	if client.redirect_uri != '' {
		return urls.to(r, client.redirect_uri)
	}
	return urls.to(r, '/auth/${provider}/callback')
}

fn session_key(provider string) string {
	return '_social.' + provider
}

// rand_text returns 26 random characters of RFC 4648's base32 alphabet,
// 128 bits, as Go's rand.Text.
fn rand_text() string {
	alphabet := 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567'
	src := rand.bytes(26) or { panic('social: no randomness: ${err.msg()}') }
	mut out := []u8{len: 26}
	for i, b in src {
		out[i] = alphabet[b % 32]
	}
	return out.bytestr()
}

// raw_url_encode writes data in base64's URL alphabet without padding.
fn raw_url_encode(data []u8) string {
	return base64.url_encode(data).trim_right('=')
}

// FakeLogin is how a faked login ends.
struct FakeLogin {
	profile Profile
	err     ?IError
}

@[heap]
struct Fakes {
	logins map[string]FakeLogin
}

const fakes_key = 'laravel.social.fakes'

// fake returns a copy of ctx in which social login for provider is
// short-circuited, for tests: redirect goes to
// https://social.fake/{provider}/authorize, and user returns a copy of
// profile with its provider set, without a session or credentials.
// laraveltest's fake_social uses it:
//
//	google := client.fake_social(social.google, social.Profile{id: 'google-123', email: 'taylor@laravel.com', email_verified: true})
pub fn fake(ctx context.Context, provider string, profile Profile) context.Context {
	return with_fake(ctx, provider, FakeLogin{
		profile: Profile{
			...profile
			provider: provider
		}
	})
}

// fake_denied returns a copy of ctx in which social login for provider is
// short-circuited like fake, and user returns denied, as if the user
// cancelled at the provider.
pub fn fake_denied(ctx context.Context, provider string) context.Context {
	return with_fake(ctx, provider, FakeLogin{
		err: denied
	})
}

fn with_fake(ctx context.Context, provider string, outcome FakeLogin) context.Context {
	// A copy leaves the contexts that hold fakes already as they are.
	mut logins := map[string]FakeLogin{}
	if v := ctx.value(fakes_key) {
		if v is &Fakes {
			for other, faked in v.logins {
				logins[other] = faked
			}
		}
	}
	logins[provider] = outcome
	return context.with_value(ctx, fakes_key, context.Any(&Fakes{
		logins: logins
	}))
}

fn fake_of(ctx context.Context, provider string) ?FakeLogin {
	if v := ctx.value(fakes_key) {
		if v is &Fakes {
			return v.logins[provider] or { return none }
		}
	}
	return none
}
