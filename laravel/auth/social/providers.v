module social

import context
import encoding.base64
import time
import x.json2
import laravel.config
import laravel.date
import laravel.foundation
import laravel.httpclient
import laravel.numeric

// open_id_scopes are what Google and Microsoft logins ask for.
const open_id_scopes = ['openid', 'email', 'profile']

// microsoft_consumers is the tenant of personal Microsoft accounts, whose
// addresses Microsoft verifies.
const microsoft_consumers = '9188040d-6c67-4c5b-b112-36a304b66dad'

// max_response bounds what a provider's response may hold.
const max_response = 1 << 20

// provider_timeout is how long a request to a provider may take.
const provider_timeout = 15 * time.second

fn social_config(ctx context.Context) config.Social {
	app := foundation.app_from(ctx) or { return config.Social{} }
	return app.config.social
}

struct GoogleDriver {}

fn (_ GoogleDriver) flow(ctx context.Context, provider string) !Flow {
	client := social_config(ctx).google or { return unconfigured(provider) }
	return Flow{
		client:        client
		authorize_url: 'https://accounts.google.com/o/oauth2/v2/auth'
		token_url:     'https://oauth2.googleapis.com/token'
		scopes:        open_id_scopes
		profile:       fn [client] (_ context.Context, issued &Tokens) !Profile {
			return google_profile(client, issued)
		}
	}
}

struct GitHubDriver {}

fn (_ GitHubDriver) flow(ctx context.Context, provider string) !Flow {
	app := foundation.app_from(ctx) or { return unconfigured(provider) }
	cfg := app.config.social
	client := cfg.github or { return unconfigured(provider) }
	// GitHub Enterprise Server serves its API under /api/v3.
	mut site := 'https://github.com'
	mut api := 'https://api.github.com'
	if cfg.github_url != '' {
		site = cfg.github_url.trim_right('/')
		api = site + '/api/v3'
	}
	app_name := app.config.app.name
	return Flow{
		client:        client
		authorize_url: site + '/login/oauth/authorize'
		token_url:     site + '/login/oauth/access_token'
		scopes:        ['read:user', 'user:email']
		profile:       fn [api, app_name] (ctx context.Context, issued &Tokens) !Profile {
			return github_profile(ctx, api, issued, app_name)
		}
	}
}

struct MicrosoftDriver {}

fn (_ MicrosoftDriver) flow(ctx context.Context, provider string) !Flow {
	cfg := social_config(ctx)
	client := cfg.microsoft or { return unconfigured(provider) }
	tenant := 'https://login.microsoftonline.com/' + path_escape(cfg.microsoft_tenant)
	return Flow{
		client:        client
		authorize_url: tenant + '/oauth2/v2.0/authorize'
		token_url:     tenant + '/oauth2/v2.0/token'
		scopes:        open_id_scopes
		profile:       fn [client] (_ context.Context, issued &Tokens) !Profile {
			return microsoft_profile(client, issued)
		}
	}
}

// unconfigured is the error of a provider of Laravel's whose variables
// aren't set.
fn unconfigured(provider string) IError {
	prefix := provider.to_upper()
	return NotConfigured{
		warning: 'set ${prefix}_CLIENT_ID and ${prefix}_CLIENT_SECRET to log in with ${label(provider)}'
	}
}

// label names a provider as people write it.
fn label(provider string) string {
	return match provider {
		google { 'Google' }
		github { 'GitHub' }
		microsoft { 'Microsoft' }
		else { provider }
	}
}

// path_escape escapes s for a URL path segment, as Go's url.PathEscape.
fn path_escape(s string) string {
	mut out := []u8{}
	for b in s.bytes() {
		if (b >= `a` && b <= `z`) || (b >= `A` && b <= `Z`) || (b >= `0` && b <= `9`)
			|| b in [`-`, `_`, `.`, `~`, `$`, `&`, `+`, `,`, `/`, `:`, `;`, `=`, `@`] {
			if b == `/` || b == `;` || b == `,` {
				out << '%${b:02X}'.bytes()
				continue
			}
			out << b
			continue
		}
		out << '%${b:02X}'.bytes()
	}
	return out.bytestr()
}

// Tokens is the token endpoint's response.
struct Tokens {
	access_token  string
	refresh_token string
	expires_in    i64
	scope         string
	id_token      string
	// issued is when the endpoint issued the tokens, on the application's
	// clock.
	issued time.Time
}

fn (t &Tokens) token() Token {
	mut scopes := []string{}
	for part in t.scope.split_any(' ,') {
		if part != '' {
			scopes << part
		}
	}
	return Token{
		access:     t.access_token
		refresh:    t.refresh_token
		expires_at: if t.expires_in > 0 {
			t.issued.add(time.Duration(t.expires_in) * time.second)
		} else {
			time.Time{}
		}
		scopes:     scopes
	}
}

// exchange trades the callback's code for the provider's tokens.
fn exchange(ctx context.Context, provider string, f Flow, login PendingLogin, code string) !&Tokens {
	form := httpclient.Values({
		'grant_type':    ['authorization_code']
		'code':          [code]
		'redirect_uri':  [login.callback_url]
		'code_verifier': [login.verifier]
		'client_id':     [f.client.client_id]
		'client_secret': [f.client.client_secret]
	})
	status, body := send(ctx, httpclient.form(form).accept('application/json'), 'POST',
		f.token_url) or {
		return provider_error(provider, "couldn't reach ${label(provider)}'s token endpoint: ${err.msg()}")
	}
	parsed := json2.decode[json2.Any](body) or { json2.Any(json2.null) }
	if parsed is map[string]json2.Any {
		mut refused := text(parsed, 'error')
		if refused != '' {
			description := text(parsed, 'error_description')
			if description != '' {
				refused += ': ' + description
			}
			return provider_error(provider, '${label(provider)} refused the token exchange with HTTP ${status} and ${refused}')
		}
	}
	if status < 200 || status > 299 {
		return provider_error(provider, '${label(provider)} refused the token exchange with HTTP ${status}: ${body}')
	}
	invalid := provider_error(provider, "${label(provider)}'s token response is invalid: ${body}")
	if parsed !is map[string]json2.Any {
		return invalid
	}
	fields := parsed.as_map()
	access := text(fields, 'access_token')
	if access == '' {
		return invalid
	}
	return &Tokens{
		access_token:  access
		refresh_token: text(fields, 'refresh_token')
		expires_in:    integer(fields, 'expires_in')
		scope:         text(fields, 'scope')
		id_token:      text(fields, 'id_token')
		issued:        date.now(ctx)
	}
}

// send sends a request and returns its status and up to max_response
// bytes of its body.
fn send(ctx context.Context, request httpclient.Client, method string, url string) !(int, string) {
	res := request.timeout(provider_timeout).send(ctx, method, url)!
	mut body := res.body.clone()
	if body.len > max_response {
		body = body[..max_response].clone()
	}
	return res.status, body.bytestr()
}

fn google_profile(client config.OAuthClient, issued &Tokens) !Profile {
	claims := id_token_claims(google, issued)!
	issuer := text(claims, 'iss')
	if issuer != 'https://accounts.google.com' && issuer != 'accounts.google.com' {
		return untrusted(google, 'iss', issuer)
	}
	check_audience(google, claims, client.client_id)!
	id := required(google, claims, 'sub')!
	mut verified := false
	if claim := claims['email_verified'] {
		if claim is bool {
			verified = claim
		}
	}
	return Profile{
		id:             id
		name:           text(claims, 'name')
		email:          text(claims, 'email')
		email_verified: verified && text(claims, 'email') != ''
		avatar:         text(claims, 'picture')
		raw:            claims
	}
}

fn microsoft_profile(client config.OAuthClient, issued &Tokens) !Profile {
	claims := id_token_claims(microsoft, issued)!
	check_audience(microsoft, claims, client.client_id)!
	tenant := required(microsoft, claims, 'tid')!
	issuer := text(claims, 'iss')
	if issuer != 'https://login.microsoftonline.com/${tenant}/v2.0' {
		return untrusted(microsoft, 'iss', issuer)
	}
	id := required(microsoft, claims, 'oid')!

	// Work and school accounts verify their address only with the
	// xms_edov optional claim.
	mut verified := tenant == microsoft_consumers
	if edov := claims['xms_edov'] {
		if edov is bool {
			verified = verified || edov
		} else if edov is string {
			verified = verified || edov == '1' || edov == 'true'
		}
	}
	return Profile{
		id:             id
		name:           text(claims, 'name')
		email:          text(claims, 'email')
		email_verified: verified && text(claims, 'email') != ''
		raw:            claims
	}
}

fn github_profile(ctx context.Context, api string, issued &Tokens, app_name string) !Profile {
	header := {
		'Authorization': 'Bearer ' + issued.access_token
		'Accept':        'application/vnd.github+json'
		'User-Agent':    if app_name != '' { app_name } else { 'Laravel' }
	}
	found := get_json(ctx, api + '/user', header) or {
		return provider_error(github, "couldn't fetch the GitHub profile: ${err.msg()}")
	}
	raw := found.as_map()
	mut id := ''
	if value := raw['id'] {
		id = number_text(value)
	}
	if id == '' {
		return provider_error(github, "GitHub's profile has no id")
	}
	mut profile := Profile{
		id:       id
		name:     text(raw, 'name')
		nickname: text(raw, 'login')
		email:    text(raw, 'email')
		avatar:   text(raw, 'avatar_url')
		raw:      raw
	}

	// Only the emails API says whether GitHub verified an address. Without
	// it, the profile's public address stays unverified.
	if emails := get_json(ctx, api + '/user/emails', header) {
		if emails is []json2.Any {
			for email in emails {
				if email is map[string]json2.Any {
					if primary := email['primary'] {
						if primary is bool && primary {
							profile.email = text(email, 'email')
							mut verified := false
							if v := email['verified'] {
								if v is bool {
									verified = v
								}
							}
							profile.email_verified = verified
							break
						}
					}
				}
			}
		}
	}
	return profile
}

// number_text writes a JSON number as Go's strconv.FormatFloat(v, 'f', -1,
// 64) does, or returns a string as it is.
fn number_text(value json2.Any) string {
	return match value {
		string { value }
		i64 { value.str() }
		int { value.str() }
		u64 { value.str() }
		f64 { numeric.format_float(value, `f`, 64) }
		f32 { numeric.format_float(f64(value), `f`, 64) }
		else { '' }
	}
}

// id_token_claims decodes the ID token's claims. The token came straight
// from the token endpoint over TLS, so OpenID Connect Core 3.1.3.7 waives
// the check of its signature.
fn id_token_claims(provider string, issued &Tokens) !map[string]json2.Any {
	invalid := provider_error(provider, "${label(provider)}'s token response has no valid ID token")
	parts := issued.id_token.split('.')
	if parts.len != 3 || !is_raw_url_base64(parts[1]) {
		return invalid
	}
	payload := base64.url_decode(parts[1])
	claims := json2.decode[json2.Any](payload.bytestr()) or { return invalid }
	if claims !is map[string]json2.Any {
		return invalid
	}
	return claims.as_map()
}

// is_raw_url_base64 reports whether s is base64 in the URL alphabet
// without padding, as Go's RawURLEncoding decodes it.
fn is_raw_url_base64(s string) bool {
	if s.len % 4 == 1 {
		return false
	}
	for c in s.bytes() {
		if !((c >= `A` && c <= `Z`) || (c >= `a` && c <= `z`) || (c >= `0` && c <= `9`)
			|| c == `-` || c == `_`) {
			return false
		}
	}
	return true
}

fn check_audience(provider string, claims map[string]json2.Any, client_id string) ! {
	audience := claims['aud'] or { json2.Any(json2.null) }
	if audience is string {
		if audience == client_id {
			return
		}
	} else if audience is []json2.Any {
		for a in audience {
			if a is string && a == client_id {
				return
			}
		}
	}
	return untrusted(provider, 'aud', go_sprint(audience))
}

// go_sprint writes a JSON value as Go's fmt.Sprint writes what
// encoding/json decoded.
fn go_sprint(value json2.Any) string {
	return match value {
		string { value }
		[]json2.Any { '[' + value.map(go_sprint(it)).join(' ') + ']' }
		json2.Null { '<nil>' }
		bool { value.str() }
		else { number_text(value) }
	}
}

fn untrusted(provider string, claim string, value string) IError {
	return provider_error(provider, "${label(provider)}'s ID token has an unexpected ${claim}: ${go_quote(value)}")
}

// go_quote quotes s as Go's %q does for printable text.
fn go_quote(s string) string {
	return '"' + s.replace('\\', '\\\\').replace('"', '\\"').replace('\n', '\\n').replace('\t',
		'\\t') + '"'
}

fn required(provider string, claims map[string]json2.Any, name string) !string {
	value := text(claims, name)
	if value == '' {
		return provider_error(provider, "${label(provider)}'s ID token has no ${name}")
	}
	return value
}

fn text(values map[string]json2.Any, name string) string {
	if value := values[name] {
		if value is string {
			return value
		}
	}
	return ''
}

fn integer(values map[string]json2.Any, name string) i64 {
	if value := values[name] {
		match value {
			i64 { return value }
			int { return value }
			u64 { return i64(value) }
			f64 { return i64(value) }
			else {}
		}
	}
	return 0
}
