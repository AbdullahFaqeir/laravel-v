// Social login in an application, as the Go port's auth/social tests check
// it: Google, Microsoft and GitHub logins against fakes of their
// endpoints, callbacks that don't match their login, providers that can't
// be trusted, Inertia visits, fakes, tokens on the application's clock,
// and the OAuth2 providers that applications and packages add.
module laraveltest

import context
import crypto.sha256
import encoding.base64
import net.urllib
import sync
import time
import x.json2
import laravel
import laravel.auth.social
import laravel.config
import laravel.httpclient
import laravel.httpclienttest
import laravel.routing
import laravel.web

// Logins keeps what the callback route got from social.user.
@[heap]
struct Logins {
mut:
	mu      &sync.Mutex = sync.new_mutex()
	profile social.Profile
	err     string
}

const logins = &Logins{}

fn (mut l Logins) set(profile social.Profile, err string) {
	l.mu.lock()
	l.profile = profile
	l.err = err
	l.mu.unlock()
}

fn last_profile() social.Profile {
	mut l := logins
	l.mu.lock()
	defer {
		l.mu.unlock()
	}
	return l.profile
}

fn last_error() string {
	mut l := logins
	l.mu.lock()
	defer {
		l.mu.unlock()
	}
	return l.err
}

fn social_routes(mut route routing.Router, _ &config.Config) {
	route.get('/auth/{provider}/redirect', fn (mut r web.Request) web.Response {
		provider := r.path_value('provider')
		if r.has_query('repos') {
			return social.redirect_with(mut r, provider,
				scopes: ['user:email', 'repo']
				params: {
					'allow_signup': ['false']
				}
			)
		}
		return social.redirect(mut r, provider)
	})
	route.get('/auth/{provider}/callback', fn (mut r web.Request) web.Response {
		mut l := logins
		profile := social.user(mut r, r.path_value('provider')) or {
			l.set(social.Profile{}, err.msg())
			return web.fail(err)
		}
		l.set(profile, '')
		return web.text('logged in')
	})
}

fn social_env(tenant string) map[string]string {
	return {
		'APP_ENV':                 'testing'
		'APP_URL':                 'http://example.com'
		'GOOGLE_CLIENT_ID':        'google-client'
		'GOOGLE_CLIENT_SECRET':    'google-secret'
		'GITHUB_CLIENT_ID':        'github-client'
		'GITHUB_CLIENT_SECRET':    'github-secret'
		'GITHUB_REDIRECT_URI':     '/auth/github/callback'
		'MICROSOFT_CLIENT_ID':     'microsoft-client'
		'MICROSOFT_CLIENT_SECRET': 'microsoft-secret'
		'MICROSOFT_TENANT':        tenant
	}
}

// social_client returns a client of an application with every provider
// configured, whose requests to the providers go to provider.
fn social_client(tenant string, mut provider FakeProvider) &Client {
	client := new(laravel.Options{
		root:   '/nonexistent-laravel-root'
		env:    social_env(tenant)
		routes: laravel.Routes{
			web: social_routes
		}
	})
	provider.serve(client.context())
	return client
}

// FakeProvider answers the token endpoints and GitHub's API, and checks
// the token exchange against the login the redirect started.
@[heap]
struct FakeProvider {
mut:
	mu        &sync.Mutex = sync.new_mutex()
	challenge string
	claims    map[string]json2.Any
	user      map[string]json2.Any
	emails    string = 'null'
	exchanged map[string]string
	token_url string
}

fn (mut p FakeProvider) serve(ctx context.Context) {
	mut fake := httpclienttest.new(ctx)
	fake.respond('*', httpclienttest.answer_func(fn [mut p] (req &httpclienttest.Request) httpclienttest.Answer {
		return p.answer(req)
	}))
}

fn (mut p FakeProvider) answer(req &httpclienttest.Request) httpclienttest.Answer {
	p.mu.lock()
	defer {
		p.mu.unlock()
	}
	path := (urllib.parse(req.url) or { panic(err) }).path
	if req.method == 'POST' {
		p.token_url = req.url
		p.exchanged = req.data()
		verifier := sha256.sum((p.exchanged['code_verifier'] or { '' }).bytes())
		if (p.exchanged['code'] or { '' }) != 'the-code'
			|| base64.url_encode(verifier).trim_right('=') != p.challenge {
			return httpclienttest.text('{"error":"invalid_grant","error_description":"Bad code or verifier."}').with_status(400)
		}
		return httpclienttest.text(json2.encode({
			'access_token':  json2.Any('access-123')
			'refresh_token': json2.Any('refresh-456')
			'expires_in':    json2.Any(3600)
			'scope':         json2.Any('openid email')
			'id_token':      json2.Any(id_token(p.claims))
		}))
	}
	if path == '/user' {
		return httpclienttest.text(json2.encode(p.user))
	}
	if path == '/user/emails' {
		return httpclienttest.text(p.emails)
	}
	return httpclienttest.status(404)
}

fn (mut p FakeProvider) set_challenge(challenge string) {
	p.mu.lock()
	p.challenge = challenge
	p.mu.unlock()
}

fn id_token(claims map[string]json2.Any) string {
	return 'eyJhbGciOiJSUzI1NiJ9.' + base64.url_encode(json2.encode(claims).bytes()).trim_right('=') +
		'.signature'
}

// query_of returns the query of url.
fn query_of(url string) urllib.Values {
	return (urllib.parse(url) or { panic(err) }).query()
}

// log_in follows the redirect's login through the callback and returns
// the callback's response.
fn log_in(client &Client, mut provider FakeProvider, redirect string, callback string) TestResponse {
	location := client.get(redirect).assert_status(302).header('Location')
	query := query_of(location)
	provider.set_challenge(query.get('code_challenge') or { '' })
	return client.get(callback + '?' + encode_query({
		'state': query.get('state') or { '' }
		'code':  'the-code'
	}))
}

fn encode_query(values map[string]string) string {
	mut v := httpclient.Values{}
	for key, value in values {
		v[key] = [value]
	}
	return v.encode()
}

fn test_google_logins_return_the_id_tokens_profile() {
	mut provider := &FakeProvider{
		claims: {
			'iss':            json2.Any('https://accounts.google.com')
			'aud':            json2.Any('google-client')
			'sub':            json2.Any('google-123')
			'name':           json2.Any('Taylor Otwell')
			'email':          json2.Any('taylor@laravel.com')
			'email_verified': json2.Any(true)
			'picture':        json2.Any('https://example.com/taylor.png')
			'hd':             json2.Any('laravel.com')
		}
	}
	client := social_client('common', mut provider)

	location := client.get('/auth/google/redirect').assert_status(302).header('Location')
	authorize := urllib.parse(location) or { panic(err) }
	query := authorize.query()
	assert authorize.host == 'accounts.google.com', location
	assert query.get('client_id') or { '' } == 'google-client'
	assert query.get('redirect_uri') or { '' } == 'http://example.com/auth/google/callback'
	assert query.get('scope') or { '' } == 'openid email profile'
	assert query.get('response_type') or { '' } == 'code'
	assert query.get('code_challenge_method') or { '' } == 'S256'
	assert (query.get('state') or { '' }).len >= 20

	res := log_in(client, mut provider, '/auth/google/redirect', '/auth/google/callback')
	res.assert_ok()
	profile := last_profile()
	assert profile.provider == social.google
	assert profile.id == 'google-123'
	assert profile.name == 'Taylor Otwell'
	assert profile.verified_email() == 'taylor@laravel.com'
	assert profile.avatar == 'https://example.com/taylor.png'
	assert profile.raw['hd'] or { json2.Any('') } == json2.Any('laravel.com')
	assert profile.token.access == 'access-123'
	assert profile.token.refresh == 'refresh-456'
	assert profile.token.expires_at.year != 0
	assert profile.token.scopes == ['openid', 'email']
	assert provider.exchanged['client_secret'] or { '' } == 'google-secret'
	assert provider.exchanged['redirect_uri'] or { '' } == 'http://example.com/auth/google/callback'
	assert !profile.token.str().contains('access-123'), profile.token.str()
	assert !profile.token.str().contains('refresh-456'), profile.token.str()

	client.get('/auth/google/callback?' + res.request.raw_query).assert_forbidden().assert_see('The login has expired. Please try again.')
}

fn google_claims() map[string]json2.Any {
	return {
		'iss': json2.Any('https://accounts.google.com')
		'aud': json2.Any('google-client')
		'sub': json2.Any('google-123')
	}
}

struct CallbackCase {
	name     string
	callback fn (state string) string = unsafe { nil }
	status   int
	message  string
}

fn test_callbacks_that_dont_match_the_login_fail() {
	cases := [
		CallbackCase{'another state', fn (_ string) string {
			return '?state=forged&code=the-code'
		}, 403, 'The login has expired. Please try again.'},
		CallbackCase{'no code', fn (state string) string {
			return '?state=' + state
		}, 403, 'The login has expired. Please try again.'},
		CallbackCase{'a cancelled login', fn (state string) string {
			return '?state=' + state + '&error=access_denied'
		}, 403, 'The login was cancelled.'},
		CallbackCase{'a provider error', fn (state string) string {
			return '?state=' + state + '&error=server_error'
		}, 502, ''},
	]
	for c in cases {
		mut provider := &FakeProvider{
			claims: google_claims()
		}
		client := social_client('common', mut provider)
		state := query_of(client.get('/auth/google/redirect').header('Location')).get('state') or {
			''
		}
		res := client.get('/auth/google/callback' + c.callback(state)).assert_status(c.status)
		if c.message != '' {
			res.assert_see(c.message)
		}
	}

	// A callback without a redirect.
	mut provider := &FakeProvider{
		claims: google_claims()
	}
	mut client := social_client('common', mut provider)
	client.get('/auth/google/callback?state=&code=the-code').assert_forbidden()

	// An unsolicited error without a matching state.
	provider = &FakeProvider{
		claims: google_claims()
	}
	client = social_client('common', mut provider)
	client.get('/auth/google/callback?error=server_error&error_description=forged').assert_forbidden().assert_see('The login has expired. Please try again.')
	assert last_error() == 'The login has expired. Please try again.'

	// A replayed cancelled callback.
	provider = &FakeProvider{
		claims: google_claims()
	}
	client = social_client('common', mut provider)
	state := query_of(client.get('/auth/google/redirect').header('Location')).get('state') or {
		''
	}
	cancelled := '/auth/google/callback?state=${state}&error=access_denied'
	client.get(cancelled).assert_forbidden().assert_see('The login was cancelled.')
	client.get(cancelled).assert_forbidden().assert_see('The login has expired. Please try again.')

	// A forged state leaves the pending login intact.
	provider = &FakeProvider{
		claims: google_claims()
	}
	client = social_client('common', mut provider)
	query := query_of(client.get('/auth/google/redirect').header('Location'))
	provider.set_challenge(query.get('code_challenge') or { '' })
	client.get('/auth/google/callback?state=forged&code=the-code').assert_forbidden()
	client.get('/auth/google/callback?' + encode_query({
		'state': query.get('state') or { '' }
		'code':  'the-code'
	})).assert_ok()
}

struct TrustCase {
	name     string
	provider string
	claims   map[string]json2.Any
	reason   string
}

fn test_providers_that_cant_be_trusted_fail_the_login() {
	cases := [
		TrustCase{'another audience', social.google, {
			'iss': json2.Any('https://accounts.google.com')
			'aud': json2.Any('someone-else')
			'sub': json2.Any('1')
		}, 'unexpected aud: "someone-else"'},
		TrustCase{'another issuer', social.google, {
			'iss': json2.Any('https://evil.example')
			'aud': json2.Any('google-client')
			'sub': json2.Any('1')
		}, 'unexpected iss'},
		TrustCase{"another tenant's issuer", social.microsoft, {
			'iss': json2.Any('https://login.microsoftonline.com/other/v2.0')
			'aud': json2.Any('microsoft-client')
			'tid': json2.Any('tenant-1')
			'oid': json2.Any('1')
		}, 'unexpected iss'},
		TrustCase{'no subject', social.google, {
			'iss': json2.Any('https://accounts.google.com')
			'aud': json2.Any([json2.Any('other'), json2.Any('google-client')])
		}, 'has no sub'},
	]
	for c in cases {
		mut provider := &FakeProvider{
			claims: c.claims
		}
		client := social_client('common', mut provider)
		log_in(client, mut provider, '/auth/${c.provider}/redirect', '/auth/${c.provider}/callback').assert_status(502)
		assert last_error().contains(c.reason), '${c.name}: the login failed with ${last_error()}'
	}

	// A refused exchange.
	mut provider := &FakeProvider{}
	client := social_client('common', mut provider)
	state := query_of(client.get('/auth/google/redirect').header('Location')).get('state') or {
		''
	}
	provider.set_challenge('not-the-challenge')
	client.get('/auth/google/callback?' + encode_query({
		'state': state
		'code':  'the-code'
	})).assert_status(502)
	assert last_error().contains('HTTP 400 and invalid_grant: Bad code or verifier.'), last_error()
}

struct EdovCase {
	name     string
	tenant   string
	edov     ?json2.Any
	verified bool
}

fn test_microsoft_verifies_work_addresses_only_with_their_claim() {
	cases := [
		EdovCase{'a personal account', '9188040d-6c67-4c5b-b112-36a304b66dad', none, true},
		EdovCase{'a work account without the claim', 'tenant-1', none, false},
		EdovCase{'a work account with the claim', 'tenant-1', json2.Any('1'), true},
		EdovCase{'a work account whose claim is false', 'tenant-1', json2.Any(false), false},
	]
	for c in cases {
		mut claims := {
			'iss':   json2.Any('https://login.microsoftonline.com/${c.tenant}/v2.0')
			'aud':   json2.Any('microsoft-client')
			'tid':   json2.Any(c.tenant)
			'oid':   json2.Any('microsoft-123')
			'name':  json2.Any('Taylor')
			'email': json2.Any('taylor@laravel.com')
		}
		if edov := c.edov {
			claims['xms_edov'] = edov
		}
		mut provider := &FakeProvider{
			claims: claims
		}
		client := social_client('organizations', mut provider)
		log_in(client, mut provider, '/auth/microsoft/redirect', '/auth/microsoft/callback').assert_ok()
		profile := last_profile()
		assert profile.id == 'microsoft-123', c.name
		assert profile.email == 'taylor@laravel.com', c.name
		assert profile.email_verified == c.verified, c.name
		assert provider.token_url == 'https://login.microsoftonline.com/organizations/oauth2/v2.0/token'
	}
}

fn test_github_logins_read_the_primary_address_from_the_emails_api() {
	mut provider := &FakeProvider{
		user:   {
			'id':         json2.Any(1234567)
			'login':      json2.Any('taylorotwell')
			'name':       json2.Any('Taylor Otwell')
			'email':      json2.Any('public@laravel.com')
			'avatar_url': json2.Any('https://example.com/t.png')
			'company':    json2.Any('Laravel')
		}
		emails: '[{"email":"old@laravel.com","primary":false,"verified":true},{"email":"taylor@laravel.com","primary":true,"verified":true}]'
	}
	client := social_client('common', mut provider)

	location := client.get('/auth/github/redirect?repos').header('Location')
	authorize := urllib.parse(location) or { panic(err) }
	query := authorize.query()
	assert authorize.host == 'github.com', location
	assert query.get('scope') or { '' } == 'read:user user:email repo'
	assert query.get('allow_signup') or { '' } == 'false'

	log_in(client, mut provider, '/auth/github/redirect', '/auth/github/callback').assert_ok()
	mut profile := last_profile()
	assert profile.id == '1234567'
	assert profile.nickname == 'taylorotwell'
	assert profile.verified_email() == 'taylor@laravel.com'
	assert profile.raw['company'] or { json2.Any('') } == json2.Any('Laravel')

	provider.emails = 'null'
	log_in(client, mut provider, '/auth/github/redirect', '/auth/github/callback').assert_ok()
	profile = last_profile()
	assert profile.email == 'public@laravel.com'
	assert profile.verified_email() == ''
}

fn plain_social_client() &Client {
	return new(laravel.Options{
		root:   '/nonexistent-laravel-root'
		env:    {
			'APP_ENV': 'testing'
			'APP_URL': 'http://example.com'
		}
		routes: laravel.Routes{
			web: social_routes
		}
	})
}

fn test_only_configured_providers_log_users_in() {
	client := plain_social_client()

	client.get('/auth/google/redirect').assert_not_found().assert_dont_see('GOOGLE')
	client.get('/auth/google/callback').assert_not_found()
	client.get('/auth/twitter/redirect').assert_not_found()
}

fn test_inertia_visits_leave_for_the_provider_with_a_full_page_load() {
	mut provider := &FakeProvider{}
	client := social_client('common', mut provider)

	res := client.with_header('X-Inertia', 'true').get('/auth/google/redirect').assert_status(409)
	assert res.header('X-Inertia-Location').starts_with('https://accounts.google.com/o/oauth2/v2/auth?'), res.header('X-Inertia-Location')
}

fn test_fakes_skip_the_provider() {
	client := plain_social_client()
	google := client.fake_social(social.google, social.Profile{
		id:             'google-123'
		email:          'taylor@laravel.com'
		email_verified: true
	})

	google.get('/auth/google/redirect').assert_redirect('https://social.fake/google/authorize')
	google.get('/auth/google/callback').assert_ok()
	profile := last_profile()
	assert profile.provider == social.google
	assert profile.verified_email() == 'taylor@laravel.com'

	both := google.fake_social_denied(social.microsoft)
	both.get('/auth/microsoft/callback').assert_forbidden().assert_see('The login was cancelled.')
	both.get('/auth/google/callback').assert_ok()
	google.get('/auth/microsoft/callback').assert_not_found()
}

fn test_tokens_expire_by_the_applications_clock() {
	mut provider := &FakeProvider{
		claims: google_claims()
	}
	client := social_client('common', mut provider)
	at := time.new(year: 2030, month: 1, day: 1, hour: 9)
	client.travel_to(at)

	log_in(client, mut provider, '/auth/google/redirect', '/auth/google/callback').assert_ok()
	assert last_profile().token.expires_at.unix() == at.add(time.hour).unix()
}

// OAuthServer is a provider whose token endpoint checks the client and
// the PKCE verifier, and whose user info and API endpoints send the
// user's profile to the access token it issued.
@[heap]
struct OAuthServer {
mut:
	mu        &sync.Mutex = sync.new_mutex()
	profile   string = 'null'
	challenge string
	exchanged map[string]string
	bearer    string
}

const oauth_url = 'https://oauth.test'

fn (mut s OAuthServer) serve(ctx context.Context) {
	mut fake := httpclienttest.new(ctx)
	fake.respond('*', httpclienttest.answer_func(fn [mut s] (req &httpclienttest.Request) httpclienttest.Answer {
		return s.answer(req)
	}))
}

fn (mut s OAuthServer) answer(req &httpclienttest.Request) httpclienttest.Answer {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	path := (urllib.parse(req.url) or { panic(err) }).path
	if req.method == 'POST' && path in ['/oauth/token', '/login/oauth/access_token'] {
		s.exchanged = req.data()
		verifier := sha256.sum((s.exchanged['code_verifier'] or { '' }).bytes())
		if (s.exchanged['client_id'] or { '' }) != 'gitlab-client'
			|| (s.exchanged['client_secret'] or { '' }) != 'gitlab-secret' {
			return httpclienttest.text('{"error":"invalid_client"}').with_status(401)
		}
		if (s.exchanged['code'] or { '' }) != 'the-code'
			|| base64.url_encode(verifier).trim_right('=') != s.challenge {
			return httpclienttest.text('{"error":"invalid_grant"}').with_status(400)
		}
		return httpclienttest.text('{"access_token":"access-123","token_type":"Bearer","expires_in":7200,"scope":"read_user openid"}')
	}
	if req.method == 'GET' && path in ['/oauth/userinfo', '/api/v3/user'] {
		s.bearer = req.header.get('Authorization')
		if s.bearer != 'Bearer access-123' {
			return httpclienttest.status(401)
		}
		return httpclienttest.text(s.profile)
	}
	if req.method == 'GET' && path == '/api/v3/user/emails' {
		return httpclienttest.text('[{"email":"taylor@laravel.com","primary":true,"verified":true}]')
	}
	return httpclienttest.status(404)
}

fn (mut s OAuthServer) set_challenge(challenge string) {
	s.mu.lock()
	s.challenge = challenge
	s.mu.unlock()
}

// gitlab is a provider that logs users in through the server, reading
// their profile from its user info endpoint.
fn gitlab() social.OAuth2 {
	return social.OAuth2{
		authorize_url: oauth_url + '/oauth/authorize?tenant=acme'
		token_url:     oauth_url + '/oauth/token'
		scopes:        ['read_user', 'openid']
		client_id:     'gitlab-client'
		client_secret: 'gitlab-secret'
		user:          social.user_info(oauth_url + '/oauth/userinfo')
	}
}

// log_in_at follows a login with a provider through the server, and
// returns the authorization URL and the callback's response.
fn (mut s OAuthServer) log_in_at(client &Client, provider string) (urllib.URL, TestResponse) {
	location := client.get('/auth/${provider}/redirect').assert_status(302).header('Location')
	authorize := urllib.parse(location) or { panic(err) }
	query := authorize.query()
	s.set_challenge(query.get('code_challenge') or { '' })
	return authorize, client.get('/auth/${provider}/callback?' + encode_query({
		'state': query.get('state') or { '' }
		'code':  'the-code'
	}))
}

fn with_providers(providers map[string]social.OAuth2, mut server OAuthServer) &Client {
	client := new(laravel.Options{
		root:             '/nonexistent-laravel-root'
		env:              {
			'APP_ENV': 'testing'
			'APP_URL': 'http://example.com'
		}
		routes:           laravel.Routes{
			web: social_routes
		}
		social_providers: providers
	})
	server.serve(client.context())
	return client
}

fn test_oauth2_providers_log_users_in_through_their_endpoints() {
	mut server := &OAuthServer{
		profile: '{"sub":"4242","name":"Taylor Otwell","preferred_username":"taylor","email":"taylor@laravel.com","email_verified":true,"picture":"https://example.com/t.png","groups":["laravel"]}'
	}
	client := with_providers({
		'gitlab': gitlab()
	}, mut server)

	authorize, res := server.log_in_at(client, 'gitlab')
	query := authorize.query()
	assert authorize.host == 'oauth.test'
	assert authorize.path == '/oauth/authorize'
	assert query.get('tenant') or { '' } == 'acme'
	assert query.get('client_id') or { '' } == 'gitlab-client'
	assert query.get('scope') or { '' } == 'read_user openid'
	assert query.get('redirect_uri') or { '' } == 'http://example.com/auth/gitlab/callback'
	assert query.get('response_type') or { '' } == 'code'
	assert query.get('code_challenge_method') or { '' } == 'S256'
	assert (query.get('state') or { '' }).len >= 20

	res.assert_ok()
	profile := last_profile()
	assert profile.provider == 'gitlab'
	assert profile.id == '4242'
	assert profile.name == 'Taylor Otwell'
	assert profile.nickname == 'taylor'
	assert profile.verified_email() == 'taylor@laravel.com'
	assert profile.avatar == 'https://example.com/t.png'
	assert profile.token.access == 'access-123'
	assert profile.token.expires_at.year != 0
	assert json2.encode(profile.raw['groups'] or { json2.Any('') }) == '["laravel"]'
	assert server.exchanged['redirect_uri'] or { '' } == 'http://example.com/auth/gitlab/callback'
	assert server.bearer == 'Bearer access-123'

	client.get('/auth/gitlab/callback?' + res.request.raw_query).assert_forbidden().assert_see('The login has expired. Please try again.')
	client.get('/auth/gitlab/callback?state=forged&code=the-code').assert_forbidden()
}

// DiscordUser is the profile of the user function of
// test_oauth2_providers_read_the_profile_with_their_user_function.
struct DiscordUser {
	id       string
	username string
	email    string
	verified bool
}

@[heap]
struct GivenToken {
mut:
	token social.Token
}

fn test_oauth2_providers_read_the_profile_with_their_user_function() {
	mut server := &OAuthServer{
		profile: '{"id":"80351110224678912","username":"taylor","verified":true,"email":"taylor@laravel.com"}'
	}
	mut given := &GivenToken{}
	discord := social.OAuth2{
		...gitlab()
		user: fn [mut given] (ctx context.Context, token social.Token) !social.Profile {
			given.token = token
			res := httpclient.token(token.access).ensure_successful().get(ctx, oauth_url +
				'/oauth/userinfo')!
			user := res.json[DiscordUser]()!
			return social.Profile{
				provider:       'someone-else'
				id:             user.id
				nickname:       user.username
				email:          user.email
				email_verified: user.verified
			}
		}
	}
	client := with_providers({
		'discord': discord
	}, mut server)

	_, res := server.log_in_at(client, 'discord')
	res.assert_ok()
	profile := last_profile()
	assert profile.provider == 'discord'
	assert profile.id == '80351110224678912'
	assert profile.nickname == 'taylor'
	assert profile.verified_email() == 'taylor@laravel.com'
	assert profile.token.access == 'access-123'
	assert given.token.access == 'access-123'
}

struct FailingCase {
	name    string
	profile string
	user    ?fn (ctx context.Context, token social.Token) !social.Profile
	reason  string
}

fn test_oauth2_providers_that_fail_fail_the_login() {
	cases := [
		FailingCase{'an error', 'null', fn (_ context.Context, _ social.Token) !social.Profile {
			return error('rate limited')
		}, 'rate limited'},
		FailingCase{'no ID', 'null', fn (_ context.Context, _ social.Token) !social.Profile {
			return social.Profile{
				email: 'taylor@laravel.com'
			}
		}, 'has no ID'},
		FailingCase{'user info without a sub', '{"name":"No Subject"}', none, 'no sub'},
	]
	for c in cases {
		mut server := &OAuthServer{
			profile: c.profile
		}
		mut provider := gitlab()
		if user := c.user {
			provider = social.OAuth2{
				...provider
				user: user
			}
		}
		client := with_providers({
			'gitlab': provider
		}, mut server)
		_, res := server.log_in_at(client, 'gitlab')
		res.assert_status(502)
		assert last_error().contains(c.reason), '${c.name}: the login failed with ${last_error()}'
	}

	// A refused exchange.
	mut server := &OAuthServer{}
	client := with_providers({
		'gitlab': social.OAuth2{
			...gitlab()
			client_secret: 'wrong'
		}
	}, mut server)
	_, res := server.log_in_at(client, 'gitlab')
	res.assert_status(502)
	assert last_error().contains('invalid_client'), last_error()
}

fn test_github_enterprise_logs_users_in_through_its_server() {
	mut server := &OAuthServer{
		profile: '{"id":7,"login":"taylor","name":"Taylor Otwell"}'
	}
	client := new(laravel.Options{
		root:   '/nonexistent-laravel-root'
		env:    {
			'APP_ENV':              'testing'
			'APP_URL':              'http://example.com'
			'GITHUB_CLIENT_ID':     'gitlab-client'
			'GITHUB_CLIENT_SECRET': 'gitlab-secret'
			'GITHUB_URL':           oauth_url
		}
		routes: laravel.Routes{
			web: social_routes
		}
	})
	server.serve(client.context())

	authorize, res := server.log_in_at(client, 'github')
	assert authorize.host == 'oauth.test'
	assert authorize.path == '/login/oauth/authorize'
	res.assert_ok()
	profile := last_profile()
	assert profile.id == '7'
	assert profile.nickname == 'taylor'
	assert profile.verified_email() == 'taylor@laravel.com'
}

fn test_only_registered_providers_are_found() {
	unconfigured := social.OAuth2{
		authorize_url: 'https://gitlab.example.com/oauth/authorize'
		user:          social.user_info('https://gitlab.example.com/oauth/userinfo')
	}
	mut server := &OAuthServer{}
	client := with_providers({
		'gitlab': unconfigured
	}, mut server)

	client.get('/auth/gitlab/redirect').assert_not_found()
	client.get('/auth/gitlab/callback').assert_not_found()
	client.get('/auth/okta/redirect').assert_not_found()

	faked := client.fake_social('gitlab', social.Profile{ id: '4242' })
	faked.get('/auth/gitlab/redirect').assert_redirect('https://social.fake/gitlab/authorize')
	faked.get('/auth/gitlab/callback').assert_ok()
	assert last_profile().provider == 'gitlab'
	assert last_profile().id == '4242'
	client.fake_social('okta', social.Profile{ id: '1' }).get('/auth/okta/callback').assert_not_found()
}

// social_package is a package that adds a social provider.
fn social_package(name string, provider social.OAuth2) laravel.ServiceProvider {
	return laravel.ServiceProvider{
		name:     'social-${name}-${provider.client_id}'
		register: fn [name, provider] (mut app laravel.Registrar) {
			app.social_provider(name, provider)
		}
	}
}

fn test_packages_add_providers_that_the_application_may_replace() {
	mut server := &OAuthServer{
		profile: '{"sub":"4242"}'
	}
	unused := social.OAuth2{
		authorize_url: 'https://unused.example/authorize'
		client_id:     'unused'
		user:          social.user_info('https://unused.example/userinfo')
	}
	client := new(laravel.Options{
		root:             '/nonexistent-laravel-root'
		env:              {
			'APP_ENV': 'testing'
			'APP_URL': 'http://example.com'
		}
		routes:           laravel.Routes{
			web: social_routes
		}
		providers:        [social_package('gitlab', gitlab()), social_package('okta', unused)]
		social_providers: {
			'okta': gitlab()
		}
	})
	server.serve(client.context())

	for provider in ['gitlab', 'okta'] {
		_, res := server.log_in_at(client, provider)
		res.assert_ok()
		assert last_profile().provider == provider
		assert last_profile().id == '4242'
	}
}

fn test_providers_need_a_user_function_and_a_name_of_their_own() {
	provider := social.OAuth2{
		authorize_url: 'https://gitlab.com/oauth/authorize'
		user:          social.user_info('https://gitlab.com/oauth/userinfo')
	}
	cases := {
		"the social provider name \"github\" is Laravel's":             [
			social_package('github', provider),
		]
		'the social provider gitlab is already taken by another package': [
			social_package('gitlab', provider),
			laravel.ServiceProvider{
				...social_package('gitlab', provider)
				name: 'another'
			},
		]
		'the social provider gitlab has no user function':               [
			social_package('gitlab', social.OAuth2{}),
		]
	}
	for want, providers in cases {
		try_new(laravel.Options{
			root:      '/nonexistent-laravel-root'
			env:       {
				'APP_ENV': 'testing'
			}
			providers: providers
		}, Setup{}) or {
			assert err.msg().contains(want), err.msg()
			continue
		}
		assert false, 'the application started without "${want}"'
	}
	try_new(laravel.Options{
		root:             '/nonexistent-laravel-root'
		env:              {
			'APP_ENV': 'testing'
		}
		social_providers: {
			'gitlab': social.OAuth2{}
		}
	}, Setup{}) or {
		assert err.msg().contains('Options.social_providers["gitlab"] has no user function'), err.msg()
		return
	}
	assert false, 'the application started with a provider without a user function'
}
