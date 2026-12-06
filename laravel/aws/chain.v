module aws

import context
import json2
import os
import time
import laravel.httpclient

// NoCredentials is the error of a chain that found no credentials, which
// says where each provider looked.
pub struct NoCredentials {
	Error
pub:
	tried []string
}

pub fn (e NoCredentials) msg() string {
	return 'aws: no credentials found: ' + e.tried.join('; ')
}

// default_chain returns a provider that finds credentials where the AWS
// SDKs do, in this order:
//
// 1. AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY and AWS_SESSION_TOKEN.
// 2. The profile AWS_PROFILE names, or the default one, in the shared
//    config and credentials files: its keys, a role it assumes through STS
//    with role_arn, its SSO login, or its credential_process.
// 3. A web identity token, from AWS_WEB_IDENTITY_TOKEN_FILE and
//    AWS_ROLE_ARN, as EKS gives pods.
// 4. The ECS container endpoint, from AWS_CONTAINER_CREDENTIALS_RELATIVE_URI
//    or AWS_CONTAINER_CREDENTIALS_FULL_URI.
// 5. The EC2 instance metadata service, unless AWS_EC2_METADATA_DISABLED is
//    true.
//
// It keeps the credentials it finds until five minutes before they
// expire, and fetches new ones once for every request that needs them.
pub fn default_chain() Provider {
	env := system_environment()
	return Provider(new_cache(Provider(&Chain{
		env: env
	}), env.now))
}

// Environment is where the chain looks for credentials.
struct Environment {
mut:
	getenv fn (name string) string = unsafe { nil }
	home   string
	// client calls STS and SSO.
	client httpclient.Client
	// local calls the ECS and EC2 metadata endpoints.
	local httpclient.Client
	// container_host is the ECS endpoint a relative URI is on.
	container_host string
	now            fn () time.Time = unsafe { nil }
}

fn system_environment() Environment {
	return Environment{
		getenv:         fn (name string) string {
			return os.getenv(name)
		}
		home:           os.home_dir()
		client:         httpclient.new().timeout(30 * time.second)
		local:          httpclient.new().timeout(5 * time.second).connect_timeout(time.second)
		container_host: 'http://169.254.170.2'
		now:            time.utc
	}
}

// NotLoaded means a provider has nothing to offer here, so the chain
// tries the next one. Every other error stops the chain, since a provider
// that was asked for and fails shouldn't hand over to another identity.
struct NotLoaded {
	Error
	reason string
	cause  ?IError
}

fn (e NotLoaded) msg() string {
	return 'aws: ' + e.reason
}

// required turns a provider having nothing to offer into a failure, for a
// provider that configuration asked for by name.
fn required(err IError) IError {
	if err is NotLoaded {
		return error(err.msg())
	}
	return err
}

type ProviderFn = fn (ctx context.Context) !Credentials

@[heap]
struct FnProvider {
	f ProviderFn = unsafe { nil }
}

fn (mut p FnProvider) retrieve(ctx context.Context) !Credentials {
	return p.f(ctx)
}

@[heap]
struct Chain {
	env Environment
}

fn (mut c Chain) retrieve(ctx context.Context) !Credentials {
	mut tried := []string{}
	env := c.env
	providers := [
		ProviderFn(fn [env] (ctx context.Context) !Credentials {
			return env.from_environment(ctx)
		}),
		fn [env] (ctx context.Context) !Credentials {
			return env.from_profile(ctx)
		},
		fn [env] (ctx context.Context) !Credentials {
			return env.from_web_identity(ctx)
		},
		fn [env] (ctx context.Context) !Credentials {
			return env.from_container(ctx)
		},
		fn [env] (ctx context.Context) !Credentials {
			return env.from_instance(ctx)
		},
	]
	for provider in providers {
		if credentials := provider(ctx) {
			return credentials
		} else {
			if err is NotLoaded {
				tried << err.reason
			} else {
				return err
			}
		}
	}
	return NoCredentials{
		tried: tried
	}
}

// region is the region from the environment, or empty.
fn (e Environment) region() string {
	r := e.getenv('AWS_REGION')
	return if r != '' { r } else { e.getenv('AWS_DEFAULT_REGION') }
}

fn (e Environment) from_environment(_ context.Context) !Credentials {
	id, secret := e.getenv('AWS_ACCESS_KEY_ID'), e.getenv('AWS_SECRET_ACCESS_KEY')
	if id == '' && secret == '' {
		return NotLoaded{
			reason: "AWS_ACCESS_KEY_ID isn't set"
		}
	}
	if id == '' || secret == '' {
		return error('aws: set both AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY, or neither')
	}
	return Credentials{
		access_key_id:     id
		secret_access_key: secret
		session_token:     e.getenv('AWS_SESSION_TOKEN')
	}
}

fn (e Environment) from_web_identity(ctx context.Context) !Credentials {
	token_file, role := e.getenv('AWS_WEB_IDENTITY_TOKEN_FILE'), e.getenv('AWS_ROLE_ARN')
	if token_file == '' && role == '' {
		return NotLoaded{
			reason: "AWS_WEB_IDENTITY_TOKEN_FILE isn't set"
		}
	}
	if token_file == '' || role == '' {
		return error('aws: set both AWS_WEB_IDENTITY_TOKEN_FILE and AWS_ROLE_ARN, or neither')
	}
	return e.assume_role_with_web_identity(ctx, e.region(), role, e.getenv('AWS_ROLE_SESSION_NAME'),
		token_file)
}

// from_container asks the endpoint that ECS, or EKS Pod Identity, gives
// the container.
fn (e Environment) from_container(ctx context.Context) !Credentials {
	mut link := ''
	relative := e.getenv('AWS_CONTAINER_CREDENTIALS_RELATIVE_URI')
	full := e.getenv('AWS_CONTAINER_CREDENTIALS_FULL_URI')
	if relative != '' {
		link = e.container_host + relative
	} else if full != '' {
		check_container_uri(full)!
		link = full
	} else {
		return NotLoaded{
			reason: "AWS_CONTAINER_CREDENTIALS_RELATIVE_URI and AWS_CONTAINER_CREDENTIALS_FULL_URI aren't set"
		}
	}
	mut token := e.getenv('AWS_CONTAINER_AUTHORIZATION_TOKEN')
	file := e.getenv('AWS_CONTAINER_AUTHORIZATION_TOKEN_FILE')
	if file != '' {
		contents := os.read_file(file) or {
			return error('aws: reading AWS_CONTAINER_AUTHORIZATION_TOKEN_FILE: ${err.msg()}')
		}
		token = contents.trim_space()
	}
	mut client := e.local
	if token != '' {
		client = client.header('Authorization', token)
	}
	body := send(client, ctx, 'GET', link) or {
		return error('aws: the container credentials endpoint: ${err.msg()}')
	}
	answer := json2.decode[MetadataCredentials](body.bytestr()) or {
		return error('aws: the container credentials endpoint: ${err.msg()}')
	}
	return answer.credentials()
}

// check_container_uri allows HTTPS, and HTTP only to this machine or to
// the addresses ECS and EKS serve credentials from, so a full URI can't
// send the token in the clear to another host.
fn check_container_uri(raw string) ! {
	scheme := raw.all_before('://')
	if !raw.contains('://') || raw.all_after('://').all_before('/') == '' {
		return error("aws: AWS_CONTAINER_CREDENTIALS_FULL_URI is ${quote(raw)}, which isn't a URL")
	}
	if scheme == 'https' {
		return
	}
	authority := raw.all_after('://').all_before('/').all_after_last('@')
	host := if authority.starts_with('[') {
		authority[1..authority.index(']') or { authority.len }]
	} else {
		authority.all_before(':')
	}
	allowed := host == 'localhost' || host.starts_with('127.') || host == '::1'
		|| host == '169.254.170.2' || host == '169.254.170.23' || host == 'fd00:ec2::23'
	if scheme != 'http' || !allowed {
		return error('aws: AWS_CONTAINER_CREDENTIALS_FULL_URI is ${quote(raw)}, but over HTTP it must be on this machine or an ECS or EKS address')
	}
}

// from_instance asks the EC2 instance metadata service for the instance
// role's credentials.
fn (e Environment) from_instance(ctx context.Context) !Credentials {
	session := e.metadata(ctx)!
	roles := session.read(ctx, 'iam/security-credentials/') or {
		return NotLoaded{
			reason: 'the EC2 instance has no IAM role'
		}
	}
	role := roles.bytestr().trim_space().all_before('\n')
	if role == '' {
		return NotLoaded{
			reason: 'the EC2 instance has no IAM role'
		}
	}
	answer := session.read(ctx, 'iam/security-credentials/' + escape(role, false)) or {
		return error('aws: the EC2 instance metadata service: ${err.msg()}')
	}
	given := json2.decode[MetadataCredentials](answer.bytestr()) or {
		return error('aws: the EC2 instance metadata service: ${err.msg()}')
	}
	return given.credentials()
}

fn (e Environment) metadata_disabled() bool {
	return e.getenv('AWS_EC2_METADATA_DISABLED').to_lower() == 'true'
}

// Metadata is a session with the EC2 instance metadata service.
struct Metadata {
	client   httpclient.Client
	endpoint string
	token    string
}

fn (m Metadata) read(ctx context.Context, path string) ![]u8 {
	return send(m.client.header('X-Aws-Ec2-Metadata-Token', m.token), ctx, 'GET', m.endpoint +
		'/latest/meta-data/' + path)
}

// metadata starts a session with the EC2 instance metadata service, as
// IMDSv2 needs. It fails with NotLoaded when the service is turned off or
// doesn't answer.
fn (e Environment) metadata(ctx context.Context) !Metadata {
	if e.metadata_disabled() {
		return NotLoaded{
			reason: 'AWS_EC2_METADATA_DISABLED is true'
		}
	}
	configured := e.getenv('AWS_EC2_METADATA_SERVICE_ENDPOINT')
	endpoint := (if configured != '' { configured } else { 'http://169.254.169.254' }).trim_right('/')
	token := send(e.local.header('X-Aws-Ec2-Metadata-Token-Ttl-Seconds', '21600'), ctx,
		'PUT', endpoint + '/latest/api/token') or {
		return NotLoaded{
			reason: "the EC2 instance metadata service didn't answer: ${err.msg()}"
			cause:  err
		}
	}
	return Metadata{
		client:   e.local
		endpoint: endpoint
		token:    token.bytestr()
	}
}

// MetadataCredentials are what the ECS and EC2 metadata endpoints answer.
struct MetadataCredentials {
	code              string @[json: 'Code']
	message           string @[json: 'Message']
	access_key_id     string @[json: 'AccessKeyId']
	secret_access_key string @[json: 'SecretAccessKey']
	token             string @[json: 'Token']
	expiration        string @[json: 'Expiration']
}

fn (m MetadataCredentials) credentials() !Credentials {
	if m.code != '' && m.code != 'Success' {
		return error('aws: the metadata service answered ${m.code}: ${m.message}')
	}
	if m.access_key_id == '' || m.secret_access_key == '' {
		return error('aws: the metadata service answered without keys')
	}
	mut expires := time.Time{}
	if m.expiration != '' {
		expires = parse_rfc3339(m.expiration) or {
			return error("aws: the metadata service's expiration ${quote(m.expiration)}: ${err.msg()}")
		}
	}
	return Credentials{
		access_key_id:     m.access_key_id
		secret_access_key: m.secret_access_key
		session_token:     m.token
		expires:           expires
	}
}

// parse_rfc3339 reads an RFC 3339 time as an instant in UTC.
fn parse_rfc3339(value string) !time.Time {
	t := time.parse_rfc3339(value)!
	return time.unix_nanosecond(t.unix(), t.nanosecond)
}

// HttpError is an answer other than 200.
struct HttpError {
	Error
	status int
	body   string
	// full is the whole body, for an error that names its cause.
	full string
}

fn (e HttpError) msg() string {
	text := e.body.trim_space()
	return 'answered ${e.status}: ' + if text != '' { text } else { httpclient.status_text(e.status) }
}

// send sends a request and returns its body, or an HttpError for an
// answer other than 200.
fn send(client httpclient.Client, ctx context.Context, method string, url string) ![]u8 {
	res := client.send(ctx, method, url)!
	body := if res.body.len > 1 << 20 { res.body[..1 << 20] } else { res.body }
	if res.status != 200 {
		return HttpError{
			status: res.status
			body:   body[..if body.len < 512 { body.len } else { 512 }].bytestr()
			full:   body.bytestr()
		}
	}
	return body
}

fn quote(s string) string {
	return '"' + s.replace('\\', '\\\\').replace('"', '\\"') + '"'
}
