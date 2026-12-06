module aws

import context
import crypto.sha1
import json2
import os
import time
import laravel.jsontext

// Profiles are the shared config and credentials files' profiles and SSO
// sessions, by name.
@[heap]
struct Profiles {
mut:
	profiles map[string]map[string]string
	sessions map[string]map[string]string
}

// load_profiles reads the config file, then the credentials file, whose
// settings win where both have one.
fn (e Environment) load_profiles() !Profiles {
	mut p := &Profiles{}
	read_ini(e.path('AWS_CONFIG_FILE', 'config'), fn [mut p] (header string, key string, value string) {
		fields := header.fields()
		if header == 'default' {
			p.set_profile('default', key, value)
		} else if fields.len == 2 && fields[0] == 'profile' {
			p.set_profile(fields[1], key, value)
		} else if fields.len == 2 && fields[0] == 'sso-session' {
			p.set_session(fields[1], key, value)
		}
	})!
	read_ini(e.path('AWS_SHARED_CREDENTIALS_FILE', 'credentials'), fn [mut p] (header string, key string, value string) {
		p.set_profile(header, key, value)
	})!
	return *p
}

fn (mut p Profiles) set_profile(name string, key string, value string) {
	mut section := (p.profiles[name] or { map[string]string{} }).clone()
	if key != '' {
		section[key] = value
	}
	p.profiles[name] = section
}

fn (mut p Profiles) set_session(name string, key string, value string) {
	mut section := (p.sessions[name] or { map[string]string{} }).clone()
	if key != '' {
		section[key] = value
	}
	p.sessions[name] = section
}

// path returns the file variable names, or the one in ~/.aws.
fn (e Environment) path(variable string, name string) string {
	mut path := e.getenv(variable)
	if path.starts_with('~/') {
		path = os.join_path(e.home, path[2..])
	}
	return if path != '' { path } else { os.join_path(e.home, '.aws', name) }
}

// read_ini calls set for each setting of each section, and once with an
// empty key for a section's header. Indented lines, which hold a service's
// nested settings, are skipped.
fn read_ini(path string, set fn (header string, key string, value string)) ! {
	if !os.exists(path) {
		return
	}
	data := os.read_file(path) or { return error('aws: reading ${path}: ${err.msg()}') }
	mut current := ''
	mut in_section := false
	for raw in data.split_into_lines() {
		if raw.starts_with(' ') || raw.starts_with('\t') {
			continue
		}
		line := raw.trim_space()
		if line == '' || line[0] == `#` || line[0] == `;` {
			continue
		}
		if line.starts_with('[') {
			current = line[1..].all_before(']').trim_space()
			in_section = true
			set(current, '', '')
			continue
		}
		eq := line.index('=') or { continue }
		if !in_section {
			continue
		}
		mut value := line[eq + 1..]
		for comment in [' #', ' ;', '\t#', '\t;'] {
			if i := value.index(comment) {
				value = value[..i]
			}
		}
		set(current, line[..eq].trim_space().to_lower(), value.trim_space())
	}
}

fn (e Environment) from_profile(ctx context.Context) !Credentials {
	mut name := e.getenv('AWS_PROFILE')
	explicit := name != ''
	if name == '' {
		name = 'default'
	}
	p := e.load_profiles()!
	if name !in p.profiles {
		if explicit {
			return error("aws: AWS_PROFILE is set to ${name}, which isn't a profile in ${e.path('AWS_CONFIG_FILE',
				'config')} or ${e.path('AWS_SHARED_CREDENTIALS_FILE', 'credentials')}")
		}
		return NotLoaded{
			reason: 'the shared config and credentials files have no default profile'
		}
	}
	return e.profile_credentials(ctx, p, name, []string{}, explicit)
}

// profile_credentials returns the named profile's credentials. A profile
// another names as its source_profile uses its own keys when it has them,
// even when it also assumes a role. visited holds the profiles that led
// here, to catch a cycle.
fn (e Environment) profile_credentials(ctx context.Context, p Profiles, name string, visited []string, required_here bool) !Credentials {
	if name in visited {
		mut cycle := visited.clone()
		cycle << name
		return error('aws: the profiles ${cycle.join(', ')} name each other as their source_profile')
	}
	is_source := visited.len > 0
	mut path := visited.clone()
	path << name
	if name !in p.profiles {
		return error("aws: the ${path[path.len - 2]} profile names ${name} as its source_profile, but there's no such profile")
	}
	profile := p.profiles[name].clone()
	key_id := profile['aws_access_key_id'] or { '' }
	secret := profile['aws_secret_access_key'] or { '' }
	keys := Credentials{
		access_key_id:     key_id
		secret_access_key: secret
		session_token:     profile['aws_session_token'] or { '' }
	}
	has_static := key_id != ''
	if has_static && secret == '' {
		return error('aws: the ${name} profile has an aws_access_key_id but no aws_secret_access_key')
	}
	if is_source && has_static {
		return keys
	}
	if (profile['role_arn'] or { '' }) != '' {
		return e.from_role(ctx, p, name, profile, path)
	}
	if (profile['sso_session'] or { '' }) != '' || (profile['sso_start_url'] or { '' }) != '' {
		return e.from_sso(ctx, p, name, profile)
	}
	process := profile['credential_process'] or { '' }
	if process != '' {
		return e.from_process(ctx, name, process)
	}
	if has_static {
		return keys
	}
	if required_here {
		return error('aws: the ${name} profile has no credentials')
	}
	return NotLoaded{
		reason: 'the default profile has no credentials'
	}
}

// from_role assumes the profile's role_arn through STS, with the
// credentials its source_profile or credential_source gives, or with its
// web_identity_token_file.
fn (e Environment) from_role(ctx context.Context, p Profiles, name string, profile map[string]string, visited []string) !Credentials {
	role := profile['role_arn'] or { '' }
	session := profile['role_session_name'] or { '' }
	profile_region := profile['region'] or { '' }
	region := if profile_region != '' { profile_region } else { e.region() }
	credential_source := profile['credential_source'] or { '' }
	source_profile := profile['source_profile'] or { '' }
	mut source := ProviderFn(unsafe { nil })
	if source_profile != '' {
		source = fn [e, p, source_profile, visited] (ctx context.Context) !Credentials {
			return e.profile_credentials(ctx, p, source_profile, visited, true)
		}
	} else if credential_source == 'Environment' {
		source = fn [e] (ctx context.Context) !Credentials {
			return e.from_environment(ctx)
		}
	} else if credential_source == 'Ec2InstanceMetadata' {
		source = fn [e] (ctx context.Context) !Credentials {
			return e.from_instance(ctx)
		}
	} else if credential_source == 'EcsContainer' {
		source = fn [e] (ctx context.Context) !Credentials {
			return e.from_container(ctx)
		}
	} else if credential_source != '' {
		return error("aws: the ${name} profile's credential_source is ${credential_source}: use Environment, Ec2InstanceMetadata, or EcsContainer")
	} else if token_file := profile['web_identity_token_file'] {
		if token_file != '' {
			return e.assume_role_with_web_identity(ctx, region, role, session, token_file)
		}
	}
	if source == unsafe { nil } {
		return error('aws: the ${name} profile has a role_arn but no source_profile, credential_source, or web_identity_token_file')
	}
	if (profile['mfa_serial'] or { '' }) != '' {
		return error("aws: the ${name} profile needs an MFA code, which a server can't enter")
	}
	mut duration := time.hour
	seconds := profile['duration_seconds'] or { '' }
	if seconds != '' {
		parsed := seconds.parse_int(10, 32) or {
			return error("aws: the ${name} profile's duration_seconds is ${quote(seconds)}, which isn't a number")
		}
		duration = time.Duration(parsed * i64(time.second))
	}
	return e.assume_role(ctx, Provider(&FnProvider{
		f: source
	}), region, role, session, profile['external_id'] or { '' }, duration)
}

// SsoRoleCredentials are the credentials the SSO portal answers with.
struct SsoRoleCredentials {
	access_key_id     string @[json: 'accessKeyId']
	secret_access_key string @[json: 'secretAccessKey']
	session_token     string @[json: 'sessionToken']
	expiration        i64
}

struct SsoAnswer {
	role_credentials SsoRoleCredentials @[json: 'roleCredentials']
}

// from_sso trades the token that `aws sso login` cached for the profile's
// role.
fn (e Environment) from_sso(ctx context.Context, p Profiles, name string, profile map[string]string) !Credentials {
	mut region := profile['sso_region'] or { '' }
	mut cache_key := profile['sso_start_url'] or { '' }
	session_name := profile['sso_session'] or { '' }
	if session_name != '' {
		if session_name !in p.sessions {
			return error("aws: the ${name} profile's sso_session is ${session_name}, but there's no [sso-session ${session_name}] section")
		}
		session := p.sessions[session_name].clone()
		region = session['sso_region'] or { '' }
		cache_key = session_name
	}
	account := profile['sso_account_id'] or { '' }
	role := profile['sso_role_name'] or { '' }
	if region == '' || account == '' || role == '' {
		return error("aws: the ${name} profile's SSO login needs sso_region, sso_account_id, and sso_role_name")
	}
	access_token := e.sso_token(ctx, name, region, cache_key)!
	configured := e.getenv('AWS_ENDPOINT_URL_SSO')
	endpoint := (if configured != '' {
		configured
	} else {
		'https://portal.sso.${region}.amazonaws.com'
	}).trim_right('/')
	query := 'account_id=' + escape_query(account) + '&role_name=' + escape_query(role)
	body := send(e.client.header('X-Amz-Sso_bearer_token', access_token), ctx, 'GET', endpoint +
		'/federation/credentials?' + query) or {
		return error("aws: the ${name} profile's SSO role ${role}: ${err.msg()}")
	}
	answer := json2.decode[SsoAnswer](body.bytestr()) or {
		return error("aws: the ${name} profile's SSO role ${role}: ${err.msg()}")
	}
	given := answer.role_credentials
	return Credentials{
		access_key_id:     given.access_key_id
		secret_access_key: given.secret_access_key
		session_token:     given.session_token
		expires:           time.unix_milli(given.expiration)
	}
}

fn escape_query(s string) string {
	return escape(s, false)
}

struct SsoToken {
	access_token            string @[json: 'accessToken']
	expires_at              string @[json: 'expiresAt']
	refresh_token           string @[json: 'refreshToken']
	client_id               string @[json: 'clientId']
	client_secret           string @[json: 'clientSecret']
	registration_expires_at string @[json: 'registrationExpiresAt']
}

// sso_token returns the access token that `aws sso login` cached. Within
// the refresh window of its expiry, it refreshes the token through SSO
// OIDC with the cached refresh token, as the AWS SDKs do, and updates the
// cache. A token that can't be refreshed works until it expires.
fn (e Environment) sso_token(ctx context.Context, name string, region string, cache_key string) !string {
	path := os.join_path(e.home, '.aws', 'sso', 'cache', sha1.sum(cache_key.bytes()).hex() + '.json')
	cached := os.read_file(path) or {
		return error('aws: the ${name} profile has no SSO login: run aws sso login --profile ${name}')
	}
	token := json2.decode[SsoToken](cached) or {
		return error("aws: reading the ${name} profile's SSO login: ${err.msg()}")
	}
	now := e.now()
	expires := cache_time(token.expires_at)
	if !is_zero(expires) && now.add(refresh_window) < expires {
		return token.access_token
	}
	refreshed := e.refresh_sso_token(ctx, region, token.client_id, token.client_secret, token.refresh_token,
		cache_time(token.registration_expires_at)) or {
		if !is_zero(expires) && now < expires {
			return token.access_token
		}
		return error("aws: the ${name} profile's SSO login has expired, and ${err.msg()}: run aws sso login --profile ${name}")
	}
	// The cache keeps fields this doesn't read, such as startUrl, for the
	// AWS CLI.
	if fields := json2.decode[map[string]json2.Any](cached) {
		mut updated := fields.clone()
		updated['accessToken'] = json2.Any(refreshed.access_token)
		later := time.unix(now.add(time.Duration(refreshed.expires_in * i64(time.second))).unix())
		updated['expiresAt'] = json2.Any('${later.year:04}-${later.month:02}-${later.day:02}T${later.hour:02}:${later.minute:02}:${later.second:02}Z')
		if refreshed.refresh_token != '' {
			updated['refreshToken'] = json2.Any(refreshed.refresh_token)
		}
		os.write_file(path, jsontext.encode(updated) or { '' }) or {}
	}
	return refreshed.access_token
}

struct SsoRefresh {
	access_token  string @[json: 'accessToken']
	expires_in    i64    @[json: 'expiresIn']
	refresh_token string @[json: 'refreshToken']
}

// refresh_sso_token trades a refresh token for a new access token, with
// the client that `aws sso login` registered.
fn (e Environment) refresh_sso_token(ctx context.Context, region string, client_id string, client_secret string, refresh_token string, registration_expires time.Time) !SsoRefresh {
	if refresh_token == '' || client_id == '' || client_secret == '' {
		return error('its cache has no refresh token')
	}
	if !is_zero(registration_expires) && !(e.now() < registration_expires) {
		return error('its client registration has expired')
	}
	body := jsontext.encode({
		'clientId':     client_id
		'clientSecret': client_secret
		'grantType':    'refresh_token'
		'refreshToken': refresh_token
	})!
	configured := e.getenv('AWS_ENDPOINT_URL_SSO_OIDC')
	endpoint := (if configured != '' {
		configured
	} else {
		'https://oidc.${region}.amazonaws.com'
	}).trim_right('/')
	answer := send(e.client.body(body.bytes(), 'application/json'), ctx, 'POST', endpoint + '/token') or {
		return error('refreshing it ${err.msg()}')
	}
	refreshed := json2.decode[SsoRefresh](answer.bytestr()) or {
		return error('refreshing it ${err.msg()}')
	}
	if refreshed.access_token == '' {
		return error('refreshing it answered no access token')
	}
	return refreshed
}

// cache_time reads a time from the SSO cache, which older versions of the
// AWS CLI wrote as 2026-11-12T16:00:00UTC. It returns the zero time for
// one it can't read, which counts as expired.
fn cache_time(value string) time.Time {
	if t := parse_rfc3339(value) {
		return t
	}
	if value.ends_with('UTC') {
		if t := parse_rfc3339(value[..value.len - 3] + 'Z') {
			return t
		}
	}
	return time.Time{}
}

struct ProcessCredentials {
	version           int    @[json: 'Version']
	access_key_id     string @[json: 'AccessKeyId']
	secret_access_key string @[json: 'SecretAccessKey']
	session_token     string @[json: 'SessionToken']
	expiration        string @[json: 'Expiration']
}

// from_process runs a profile's credential_process with the shell, and
// reads the credentials it prints.
fn (e Environment) from_process(_ context.Context, name string, command string) !Credentials {
	shell := $if windows { ['cmd.exe', '/C', command] } $else { ['sh', '-c', command] }
	result := os.exec(shell)
	if result.exit_code != 0 {
		return error("aws: the ${name} profile's credential_process failed: exit status ${result.exit_code}: ${result.output.trim_space()}")
	}
	printed := json2.decode[ProcessCredentials](result.output) or { ProcessCredentials{} }
	if printed.version != 1 || printed.access_key_id == '' {
		return error("aws: the ${name} profile's credential_process didn't print version 1 credentials as JSON")
	}
	mut expires := time.Time{}
	if printed.expiration != '' {
		expires = parse_rfc3339(printed.expiration) or {
			return error("aws: the ${name} profile's credential_process printed the expiration ${quote(printed.expiration)}: ${err.msg()}")
		}
	}
	return Credentials{
		access_key_id:     printed.access_key_id
		secret_access_key: printed.secret_access_key
		session_token:     printed.session_token
		expires:           expires
	}
}
