// The Go port's internal/aws cache, chain and region tests.
module aws

import context
import crypto.sha1
import json2
import os
import sync
import time
import laravel.httpclient
import laravel.httptest

// Gate is a provider that counts its fetches and holds each until the test
// releases it with credentials or an error.
@[heap]
struct Gate {
mut:
	mu      &sync.Mutex = sync.new_mutex()
	calls   int
	started chan bool = chan bool{cap: 16}
	results chan GateResult
}

struct GateResult {
	credentials Credentials
	err         string
}

fn new_gate() &Gate {
	return &Gate{
		results: chan GateResult{}
	}
}

fn (mut g Gate) retrieve(ctx context.Context) !Credentials {
	g.mu.lock()
	g.calls++
	g.mu.unlock()
	g.started <- true
	mut cx := ctx
	done := cx.done()
	select {
		r := <-g.results {
			if r.err != '' {
				return error(r.err)
			}
			return r.credentials
		}
		_ := <-done {
			return cx.err()
		}
	}
	return error('gate')
}

fn (mut g Gate) count() int {
	g.mu.lock()
	defer {
		g.mu.unlock()
	}
	return g.calls
}

@[heap]
struct Clock {
mut:
	mu  &sync.Mutex = sync.new_mutex()
	now time.Time
}

fn (mut c Clock) get() time.Time {
	c.mu.lock()
	defer {
		c.mu.unlock()
	}
	return c.now
}

fn (mut c Clock) advance(d time.Duration) {
	c.mu.lock()
	c.now = c.now.add(d)
	c.mu.unlock()
}

@[heap]
struct Got {
mut:
	mu   &sync.Mutex = sync.new_mutex()
	list []Credentials
}

fn test_the_cache_fetches_once_for_callers_at_the_same_time() {
	mut g := new_gate()
	mut c := new_cache(Provider(g), time.utc)
	mut got := &Got{}
	mut wg := sync.new_waitgroup()
	for _ in 0 .. 10 {
		wg.add(1)
		spawn fn [mut c, mut got, mut wg] () {
			credentials := c.retrieve(context.background()) or { Credentials{} }
			got.mu.lock()
			got.list << credentials
			got.mu.unlock()
			wg.done()
		}()
	}
	_ := <-g.started
	g.results <- GateResult{
		credentials: Credentials{
			access_key_id: 'shared'
		}
	}
	wg.wait()

	assert g.count() == 1
	assert got.list.len == 10 && got.list.all(it.access_key_id == 'shared')
	later := c.retrieve(context.background())!
	assert later.access_key_id == 'shared' && g.count() == 1
}

// A caller that stops waiting gets its context's error, while the fetch
// goes on for the callers that still wait.
fn test_a_fetch_outlives_a_canceled_caller() {
	mut g := new_gate()
	mut c := new_cache(Provider(g), time.utc)
	mut background := context.background()
	ctx, cancel := context.with_cancel(mut background)
	canceled := chan string{cap: 1}
	spawn fn [mut c, ctx, canceled] () {
		c.retrieve(ctx) or {
			canceled <- err.msg()
			return
		}
		canceled <- ''
	}()
	_ := <-g.started
	cancel()
	failed := <-canceled
	assert failed != ''

	waiting := chan Credentials{cap: 1}
	spawn fn [mut c, waiting] () {
		credentials := c.retrieve(context.background()) or { Credentials{} }
		waiting <- credentials
	}()
	g.results <- GateResult{
		credentials: Credentials{
			access_key_id: 'fetched'
		}
	}

	credentials := <-waiting
	assert credentials.access_key_id == 'fetched'
	assert g.count() == 1
}

fn test_the_cache_tries_again_after_a_failed_fetch() {
	mut g := new_gate()
	mut c := new_cache(Provider(g), time.utc)
	spawn fn [mut g] () {
		_ := <-g.started
		g.results <- GateResult{
			err: 'unreachable'
		}
		_ := <-g.started
		g.results <- GateResult{
			credentials: Credentials{
				access_key_id: 'second'
			}
		}
	}()

	c.retrieve(context.background()) or { assert err.msg() == 'unreachable' }
	second := c.retrieve(context.background())!
	assert second.access_key_id == 'second'
}

// Credentials that expire within five minutes keep signing while new ones
// are fetched, and expired ones wait for the fetch.
fn test_the_cache_refreshes_before_credentials_expire() {
	start := time.new(year: 2030, month: 1, day: 1)
	mut now := &Clock{
		now: start
	}
	mut g := new_gate()
	mut c := new_cache(Provider(g), fn [mut now] () time.Time {
		return now.get()
	})
	spawn fn [mut g, start] () {
		_ := <-g.started
		g.results <- GateResult{
			credentials: Credentials{
				access_key_id: 'first'
				expires:       start.add(10 * time.minute)
			}
		}
	}()
	first := c.retrieve(context.background())!
	assert first.access_key_id == 'first'

	now.advance(4 * time.minute)
	still := c.retrieve(context.background())!
	assert still.access_key_id == 'first' && g.count() == 1

	now.advance(2 * time.minute)
	old := c.retrieve(context.background())!
	assert old.access_key_id == 'first'
	_ := <-g.started

	now.advance(5 * time.minute)
	expired := chan Credentials{cap: 1}
	spawn fn [mut c, expired] () {
		credentials := c.retrieve(context.background()) or { Credentials{} }
		expired <- credentials
	}()
	g.results <- GateResult{
		credentials: Credentials{
			access_key_id: 'second'
			expires:       start.add(time.hour)
		}
	}

	refreshed := <-expired
	assert refreshed.access_key_id == 'second'
	assert g.count() == 2
}

// env_for is an environment with only vars set, a home directory
// of its own, and the instance metadata service turned off unless vars
// turn it on.
fn env_for(vars map[string]string) Environment {
	mut all := {
		'AWS_EC2_METADATA_DISABLED': 'true'
		'AWS_REGION':                'eu-west-1'
	}
	for k, v in vars {
		all[k] = v
	}
	home := os.join_path(os.temp_dir(), 'aws_home_${os.getpid()}_${time.now().unix_nano()}')
	os.mkdir_all(home) or { panic(err) }
	return Environment{
		getenv: fn [all] (name string) string {
			return all[name] or { '' }
		}
		home:   home
		client: httpclient.new()
		local:  httpclient.new()
		now:    time.utc
	}
}

fn write_file(dir string, name string, contents string) string {
	path := os.join_path(dir, name)
	os.mkdir_all(os.dir(path)) or { panic(err) }
	os.write_file(path, contents) or { panic(err) }
	return path
}

const sts_answer = '<AssumeRoleResponse xmlns="https://sts.amazonaws.com/doc/2011-06-15/">
  <AssumeRoleResult>
    <Credentials>
      <AccessKeyId>ASIAROLE</AccessKeyId>
      <SecretAccessKey>role-secret</SecretAccessKey>
      <SessionToken>role-token</SessionToken>
      <Expiration>2030-01-01T00:00:00Z</Expiration>
    </Credentials>
  </AssumeRoleResult>
</AssumeRoleResponse>'

@[heap]
struct Last {
mut:
	mu     &sync.Mutex = sync.new_mutex()
	form   httpclient.Values
	header map[string][]string
}

fn (mut l Last) get(name string) string {
	l.mu.lock()
	defer {
		l.mu.unlock()
	}
	return l.form.get(name)
}

fn (mut l Last) auth() string {
	l.mu.lock()
	defer {
		l.mu.unlock()
	}
	return (l.header['Authorization'] or { [''] })[0]
}

// fake_sts answers every request with sts_answer, and keeps the last one.
fn fake_sts() (&httptest.Server, &Last) {
	mut last := &Last{}
	server := httptest.new_server(fn [mut last] (mut w httptest.ResponseWriter, r &httptest.Request) {
		form := httpclient.parse_query(r.body.bytestr())
		last.mu.lock()
		last.form = form
		last.header = r.header.clone()
		last.mu.unlock()
		w.write_string(sts_answer.replace('AssumeRole', form.get('Action')))
	}) or { panic(err) }
	return server, last
}

const role_credentials = Credentials{
	access_key_id:     'ASIAROLE'
	secret_access_key: 'role-secret'
	session_token:     'role-token'
	expires:           time.unix(1893456000)
}

fn retrieve(env Environment) !Credentials {
	mut c := Chain{
		env: env
	}
	return c.retrieve(context.background())
}

fn same(a Credentials, b Credentials) bool {
	return a.access_key_id == b.access_key_id && a.secret_access_key == b.secret_access_key
		&& a.session_token == b.session_token && a.expires.unix() == b.expires.unix()
}

fn test_the_chain_reads_the_environment() {
	env := env_for({
		'AWS_ACCESS_KEY_ID':     'AKIDENV'
		'AWS_SECRET_ACCESS_KEY': 'env-secret'
		'AWS_SESSION_TOKEN':     'env-token'
	})
	write_file(env.home, '.aws/credentials', '[default]\naws_access_key_id = AKIDFILE\naws_secret_access_key = file-secret\n')

	got := retrieve(env)!
	assert same(got, Credentials{
		access_key_id:     'AKIDENV'
		secret_access_key: 'env-secret'
		session_token:     'env-token'
	})
}

fn test_the_chain_reads_the_profile_aws_profile_names() {
	env := env_for({
		'AWS_PROFILE': 'deploy'
	})
	write_file(env.home, '.aws/config', '[default]\nregion = us-east-1\n\n[profile deploy]\nregion = eu-west-1\n  s3 =\n    max_concurrent_requests = 20\n')
	write_file(env.home, '.aws/credentials', '[default]\naws_access_key_id = AKIDDEFAULT\naws_secret_access_key = default-secret\n\n[deploy]\naws_access_key_id = AKIDDEPLOY ; a comment\naws_secret_access_key = deploy-secret\n')

	got := retrieve(env)!
	assert same(got, Credentials{
		access_key_id:     'AKIDDEPLOY'
		secret_access_key: 'deploy-secret'
	})
}

// A profile with role_arn and source_profile signs AssumeRole with the
// source profile's keys.
fn test_the_chain_assumes_a_profiles_role() {
	mut sts, mut last := fake_sts()
	defer {
		sts.close()
	}
	env := env_for({
		'AWS_PROFILE':          'admin'
		'AWS_ENDPOINT_URL_STS': sts.url
	})
	write_file(env.home, '.aws/config', '[profile admin]\nrole_arn = arn:aws:iam::123456789012:role/admin\nsource_profile = base\nexternal_id = acme\nrole_session_name = deploys\nduration_seconds = 900\n')
	write_file(env.home, '.aws/credentials', '[base]\naws_access_key_id = AKIDBASE\naws_secret_access_key = base-secret\n')

	got := retrieve(env)!
	assert same(got, role_credentials)
	for name, want in {
		'Action':          'AssumeRole'
		'RoleArn':         'arn:aws:iam::123456789012:role/admin'
		'ExternalId':      'acme'
		'RoleSessionName': 'deploys'
		'DurationSeconds': '900'
		'Version':         '2011-06-15'
	} {
		assert last.get(name) == want, name
	}
	auth := last.auth()
	assert auth.contains('Credential=AKIDBASE/') && auth.contains('/eu-west-1/sts/aws4_request'), auth
}

// A profile whose credential_source is Environment assumes its role with
// the environment's keys.
fn test_the_chain_assumes_a_role_with_a_credential_source() {
	mut sts, mut last := fake_sts()
	defer {
		sts.close()
	}
	mut env := env_for({
		'AWS_PROFILE':          'admin'
		'AWS_ENDPOINT_URL_STS': sts.url
	})
	write_file(env.home, '.aws/config', '[profile admin]\nrole_arn = arn:aws:iam::123456789012:role/admin\ncredential_source = Environment\n')

	retrieve(env) or { assert err.msg().contains("AWS_ACCESS_KEY_ID isn't set"), err.msg() }

	vars := {
		'AWS_PROFILE':           'admin'
		'AWS_ENDPOINT_URL_STS':  sts.url
		'AWS_ACCESS_KEY_ID':     'AKIDENV'
		'AWS_SECRET_ACCESS_KEY': 'env-secret'
	}
	env.getenv = fn [vars] (name string) string {
		return vars[name] or { '' }
	}
	// The environment's keys come first in the chain, so ask the profile.
	got := env.from_profile(context.background())!
	assert same(got, role_credentials)
	assert last.auth().contains('Credential=AKIDENV/'), last.auth()
}

fn test_the_chain_trades_a_web_identity_token() {
	mut sts, mut last := fake_sts()
	defer {
		sts.close()
	}
	dir := os.join_path(os.temp_dir(), 'aws_token_${os.getpid()}')
	token := write_file(dir, 'token', 'eyJhbGciOi.pod-token\n')
	env := env_for({
		'AWS_WEB_IDENTITY_TOKEN_FILE': token
		'AWS_ROLE_ARN':                'arn:aws:iam::123456789012:role/pod'
		'AWS_ENDPOINT_URL_STS':        sts.url
	})

	got := retrieve(env)!
	assert same(got, role_credentials)
	assert last.get('Action') == 'AssumeRoleWithWebIdentity'
	assert last.get('WebIdentityToken') == 'eyJhbGciOi.pod-token'
	assert last.get('RoleArn') == 'arn:aws:iam::123456789012:role/pod'
	assert last.auth() == ''
}

fn test_the_chain_names_sts_errors() {
	mut sts := httptest.new_server(fn (mut w httptest.ResponseWriter, r &httptest.Request) {
		w.write_header(403)
		w.write_string('<ErrorResponse><Error><Type>Sender</Type><Code>AccessDenied</Code><Message>Not authorized to perform sts:AssumeRoleWithWebIdentity</Message></Error></ErrorResponse>')
	})!
	defer {
		sts.close()
	}
	dir := os.join_path(os.temp_dir(), 'aws_token2_${os.getpid()}')
	token := write_file(dir, 'token', 'pod-token')
	env := env_for({
		'AWS_WEB_IDENTITY_TOKEN_FILE': token
		'AWS_ROLE_ARN':                'arn:aws:iam::123456789012:role/pod'
		'AWS_ENDPOINT_URL_STS':        sts.url
	})

	retrieve(env) or {
		assert err.msg().contains('STS AssumeRoleWithWebIdentity for arn:aws:iam::123456789012:role/pod answered AccessDenied: Not authorized'), err.msg()
		return
	}
	assert false
}

const metadata_answer = '{"Code":"Success","AccessKeyId":"ASIAMETA","SecretAccessKey":"meta-secret","Token":"meta-token","Expiration":"2030-01-01T00:00:00Z"}'

const metadata_credentials = Credentials{
	access_key_id:     'ASIAMETA'
	secret_access_key: 'meta-secret'
	session_token:     'meta-token'
	expires:           time.unix(1893456000)
}

fn test_the_chain_asks_the_container_endpoint() {
	mut server := httptest.new_server(fn (mut w httptest.ResponseWriter, r &httptest.Request) {
		if r.path != '/v2/credentials/task' || r.header_value('Authorization') != 'pod-identity-token' {
			w.write_header(401)
			w.write_string('unauthorized')
			return
		}
		w.write_string(metadata_answer)
	})!
	defer {
		server.close()
	}
	dir := os.join_path(os.temp_dir(), 'aws_token3_${os.getpid()}')
	token_file := write_file(dir, 'token', 'pod-identity-token\n')

	mut relative := env_for({
		'AWS_CONTAINER_CREDENTIALS_RELATIVE_URI': '/v2/credentials/task'
		'AWS_CONTAINER_AUTHORIZATION_TOKEN':      'pod-identity-token'
	})
	relative.container_host = server.url
	assert same(retrieve(relative)!, metadata_credentials)

	full := env_for({
		'AWS_CONTAINER_CREDENTIALS_FULL_URI':     server.url + '/v2/credentials/task'
		'AWS_CONTAINER_AUTHORIZATION_TOKEN_FILE': token_file
	})
	assert same(retrieve(full)!, metadata_credentials)
}

// A full URI over HTTP must stay on this machine or ECS's and EKS's
// addresses, so the token isn't sent in the clear.
fn test_the_chain_refuses_a_container_uri_on_another_host() {
	env := env_for({
		'AWS_CONTAINER_CREDENTIALS_FULL_URI': 'http://credentials.example.com/creds'
		'AWS_CONTAINER_AUTHORIZATION_TOKEN':  'secret'
	})

	retrieve(env) or { assert err.msg().contains('over HTTP it must be on this machine'), err.msg() }
	for allowed in ['https://credentials.example.com/creds', 'http://127.0.0.1:8080/creds',
		'http://169.254.170.23/v1/credentials', 'http://[fd00:ec2::23]/v1/credentials',
		'http://localhost/creds'] {
		check_container_uri(allowed) or { assert false, '${allowed}: ${err.msg()}' }
	}
}

fn test_the_chain_asks_the_instance_metadata_service_with_a_session_token() {
	mut server := httptest.new_server(fn (mut w httptest.ResponseWriter, r &httptest.Request) {
		if r.method == 'PUT' && r.path == '/latest/api/token'
			&& r.header_value('X-Aws-Ec2-Metadata-Token-Ttl-Seconds') != '' {
			w.write_string('imds-token')
		} else if r.header_value('X-Aws-Ec2-Metadata-Token') != 'imds-token' {
			w.write_header(401)
		} else if r.path == '/latest/meta-data/iam/security-credentials/' {
			w.write_string('web-server\n')
		} else if r.path == '/latest/meta-data/iam/security-credentials/web-server' {
			w.write_string(metadata_answer)
		} else {
			w.write_header(404)
		}
	})!
	defer {
		server.close()
	}
	env := env_for({
		'AWS_EC2_METADATA_DISABLED':         ''
		'AWS_EC2_METADATA_SERVICE_ENDPOINT': server.url + '/'
	})

	assert same(retrieve(env)!, metadata_credentials)
}

fn test_the_chain_trades_an_sso_login() {
	mut portal := httptest.new_server(fn (mut w httptest.ResponseWriter, r &httptest.Request) {
		if r.path != '/federation/credentials' || r.query_value('account_id') != '123456789012'
			|| r.query_value('role_name') != 'Developer'
			|| r.header_value('X-Amz-Sso_bearer_token') != 'sso-access-token' {
			w.write_header(401)
			return
		}
		w.write_string('{"roleCredentials":{"accessKeyId":"ASIASSO","secretAccessKey":"sso-secret","sessionToken":"sso-token","expiration":1893456000000}}')
	})!
	defer {
		portal.close()
	}
	env := env_for({
		'AWS_PROFILE':          'dev'
		'AWS_ENDPOINT_URL_SSO': portal.url
	})
	write_file(env.home, '.aws/config', '[profile dev]\nsso_session = acme\nsso_account_id = 123456789012\nsso_role_name = Developer\n\n[sso-session acme]\nsso_region = us-east-1\nsso_start_url = https://acme.awsapps.com/start\n')

	retrieve(env) or { assert err.msg().contains('run aws sso login --profile dev'), err.msg() }

	later := time.unix(time.utc().unix() + 3600)
	expires := '${later.year:04}-${later.month:02}-${later.day:02}T${later.hour:02}:${later.minute:02}:${later.second:02}Z'
	write_file(env.home, '.aws/sso/cache/' + sha1.sum('acme'.bytes()).hex() + '.json', '{"accessToken":"sso-access-token","expiresAt":"${expires}"}')

	got := retrieve(env)!
	assert same(got, Credentials{
		access_key_id:     'ASIASSO'
		secret_access_key: 'sso-secret'
		session_token:     'sso-token'
		expires:           time.unix_milli(1893456000000)
	})
}

fn test_the_chain_runs_a_credential_process() {
	env := env_for({})
	write_file(env.home, '.aws/config', '[default]\ncredential_process = echo \'{"Version": 1, "AccessKeyId": "AKIDPROCESS", "SecretAccessKey": "process-secret", "Expiration": "2030-01-01T00:00:00Z"}\'\n')

	got := retrieve(env)!
	assert same(got, Credentials{
		access_key_id:     'AKIDPROCESS'
		secret_access_key: 'process-secret'
		expires:           time.unix(1893456000)
	})
}

// A chain that finds nothing says where it looked.
fn test_the_chain_names_where_it_looked() {
	retrieve(env_for({})) or {
		assert err is NoCredentials
		for looked in ["AWS_ACCESS_KEY_ID isn't set", 'no default profile', "AWS_WEB_IDENTITY_TOKEN_FILE isn't set",
			"AWS_CONTAINER_CREDENTIALS_RELATIVE_URI and AWS_CONTAINER_CREDENTIALS_FULL_URI aren't set",
			'AWS_EC2_METADATA_DISABLED is true'] {
			assert err.msg().contains(looked), err.msg()
		}
		return
	}
	assert false
}

// A profile that's asked for by name and fails stops the chain, rather
// than handing over to another identity.
fn test_the_chain_stops_at_a_profile_that_fails() {
	mut env := env_for({
		'AWS_PROFILE': 'missing'
	})
	write_file(env.home, '.aws/config', '[profile cycle]\nrole_arn = arn:aws:iam::123456789012:role/a\nsource_profile = other\n\n[profile other]\nrole_arn = arn:aws:iam::123456789012:role/b\nsource_profile = cycle\n')

	retrieve(env) or {
		assert err !is NoCredentials && err.msg().contains('AWS_PROFILE is set to missing'), err.msg()
	}

	vars := {
		'AWS_PROFILE':               'cycle'
		'AWS_EC2_METADATA_DISABLED': 'true'
	}
	env.getenv = fn [vars] (name string) string {
		return vars[name] or { '' }
	}
	retrieve(env) or {
		assert err.msg().contains('cycle, other, cycle name each other'), err.msg()
		return
	}
	assert false
}

@[heap]
struct Refreshes {
mut:
	mu sync.Mutex
	n  int
}

// An SSO login that has expired is refreshed through SSO OIDC with the
// cached refresh token, and the cache keeps the new tokens.
fn test_the_chain_refreshes_an_expired_sso_login() {
	mut refreshes := &Refreshes{}
	mut server := httptest.new_server(fn [mut refreshes] (mut w httptest.ResponseWriter, r &httptest.Request) {
		if r.path == '/token' {
			body := json2.decode[map[string]string](r.body.bytestr()) or { map[string]string{} }
			if (body['grantType'] or { '' }) != 'refresh_token'
				|| (body['clientId'] or { '' }) != 'client'
				|| (body['clientSecret'] or { '' }) != 'client-secret' {
				w.write_header(400)
				w.write_string('{"error":"invalid_request"}')
				return
			}
			if (body['refreshToken'] or { '' }) != 'refresh-1' {
				w.write_header(400)
				w.write_string('{"error":"invalid_grant"}')
				return
			}
			refreshes.mu.lock()
			refreshes.n++
			refreshes.mu.unlock()
			w.write_string('{"accessToken":"new-access-token","expiresIn":3600,"refreshToken":"refresh-2","tokenType":"Bearer"}')
		} else if r.path == '/federation/credentials' {
			if r.header_value('X-Amz-Sso_bearer_token') != 'new-access-token' {
				w.write_header(401)
				return
			}
			w.write_string('{"roleCredentials":{"accessKeyId":"ASIASSO","secretAccessKey":"sso-secret","sessionToken":"sso-token","expiration":1893456000000}}')
		}
	})!
	defer {
		server.close()
	}
	env := env_for({
		'AWS_PROFILE':               'dev'
		'AWS_ENDPOINT_URL_SSO':      server.url
		'AWS_ENDPOINT_URL_SSO_OIDC': server.url
	})
	write_file(env.home, '.aws/config', '[profile dev]\nsso_session = acme\nsso_account_id = 123456789012\nsso_role_name = Developer\n\n[sso-session acme]\nsso_region = us-east-1\nsso_start_url = https://acme.awsapps.com/start\n')
	name := '.aws/sso/cache/' + sha1.sum('acme'.bytes()).hex() + '.json'
	cache := write_file(env.home, name, '{"startUrl":"https://acme.awsapps.com/start","accessToken":"old-access-token","expiresAt":"2026-01-01T00:00:00UTC","refreshToken":"refresh-1","clientId":"client","clientSecret":"client-secret","registrationExpiresAt":"2099-01-01T00:00:00Z"}')

	got := retrieve(env)!
	assert same(got, Credentials{
		access_key_id:     'ASIASSO'
		secret_access_key: 'sso-secret'
		session_token:     'sso-token'
		expires:           time.unix_milli(1893456000000)
	})
	saved := json2.decode[map[string]string](os.read_file(cache)!)!
	expires := parse_rfc3339(saved['expiresAt'] or { '' })!
	assert (saved['accessToken'] or { '' }) == 'new-access-token'
	assert (saved['refreshToken'] or { '' }) == 'refresh-2'
	assert (saved['startUrl'] or { '' }) == 'https://acme.awsapps.com/start'
	assert expires - time.utc() >= 50 * time.minute

	// The refreshed token is used until its refresh window.
	retrieve(env)!
	assert refreshes.n == 1

	write_file(env.home, name, '{"accessToken":"old-access-token","expiresAt":"2026-01-01T00:00:00Z","refreshToken":"revoked","clientId":"client","clientSecret":"client-secret"}')
	retrieve(env) or {
		assert err.msg().contains('has expired, and refreshing it answered 400')
			&& err.msg().contains('run aws sso login --profile dev'), err.msg()
		return
	}
	assert false
}

@[heap]
struct Imds {
mut:
	mu     sync.Mutex
	region string
	status int
	asked  int
}

// fake_imds answers the region, or fails with status when it's set.
fn fake_imds(mut imds Imds) &httptest.Server {
	return httptest.new_server(fn [mut imds] (mut w httptest.ResponseWriter, r &httptest.Request) {
		imds.mu.lock()
		status := imds.status
		region := imds.region
		imds.asked++
		imds.mu.unlock()
		if status != 0 {
			w.write_header(status)
		} else if r.method == 'PUT' && r.path == '/latest/api/token' {
			w.write_string('imds-token')
		} else if r.path == '/latest/meta-data/placement/region'
			&& r.header_value('X-Aws-Ec2-Metadata-Token') == 'imds-token' {
			w.write_string(region)
		} else {
			w.write_header(404)
		}
	}) or { panic(err) }
}

struct RegionCase {
	name       string
	vars       map[string]string
	profiles   string
	want       string
	want_final bool
}

fn test_the_region_comes_from_the_environment_then_the_profile_then_the_instance() {
	mut imds := &Imds{
		region: 'ap-southeast-2'
	}
	mut server := fake_imds(mut imds)
	defer {
		server.close()
	}
	mut closed := httptest.new_server(fn (mut w httptest.ResponseWriter, r &httptest.Request) {})!
	closed_url := closed.url
	closed.close()
	profiles := '[default]\nregion = us-west-2\n\n[profile deploy]\nregion = ca-central-1\n'

	for tt in [
		RegionCase{'AWS_REGION wins', {
			'AWS_REGION':         'eu-west-1'
			'AWS_DEFAULT_REGION': 'eu-central-1'
		}, profiles, 'eu-west-1', true},
		RegionCase{'AWS_DEFAULT_REGION', {
			'AWS_REGION':         ''
			'AWS_DEFAULT_REGION': 'eu-central-1'
		}, profiles, 'eu-central-1', true},
		RegionCase{'the default profile', {
			'AWS_REGION': ''
		}, profiles, 'us-west-2', true},
		RegionCase{'the profile AWS_PROFILE names', {
			'AWS_REGION':  ''
			'AWS_PROFILE': 'deploy'
		}, profiles, 'ca-central-1', true},
		RegionCase{'the instance', {
			'AWS_REGION':                        ''
			'AWS_EC2_METADATA_DISABLED':         ''
			'AWS_EC2_METADATA_SERVICE_ENDPOINT': server.url
		}, '[default]\noutput = json\n', 'ap-southeast-2', true},
		RegionCase{'metadata turned off', {
			'AWS_REGION': ''
		}, '', 'us-east-1', true},
		RegionCase{'no metadata service', {
			'AWS_REGION':                        ''
			'AWS_EC2_METADATA_DISABLED':         ''
			'AWS_EC2_METADATA_SERVICE_ENDPOINT': closed_url
		}, '', 'us-east-1', true},
	] {
		env := env_for(tt.vars)
		write_file(env.home, '.aws/config', tt.profiles)

		got, final := env.find_region(context.background(), false)
		assert got == tt.want && final == tt.want_final, '${tt.name}: ${got}, ${final}'
	}
}

// A client with an endpoint of its own, such as Cloudflare R2, never asks
// the metadata service, even on an instance whose service would answer.
fn test_the_region_of_a_custom_endpoint_doesnt_ask_the_metadata_service() {
	mut imds := &Imds{
		region: 'ap-southeast-2'
	}
	mut server := fake_imds(mut imds)
	defer {
		server.close()
	}
	env := env_for({
		'AWS_REGION':                        ''
		'AWS_EC2_METADATA_DISABLED':         ''
		'AWS_EC2_METADATA_SERVICE_ENDPOINT': server.url
	})
	mut cache := &RegionCache{
		env:     env
		off_aws: true
	}

	assert cache.get() == 'us-east-1' && cache.final && imds.asked == 0

	configured := env_for({
		'AWS_REGION':                        'auto'
		'AWS_EC2_METADATA_DISABLED':         ''
		'AWS_EC2_METADATA_SERVICE_ENDPOINT': server.url
	})
	got, _ := configured.find_region(context.background(), true)
	assert got == 'auto' && imds.asked == 0
}

@[heap]
struct Now {
mut:
	t time.Time
}

// A metadata service that fails, rather than being absent, is asked again
// once the retry window has passed, and the region it then answers is
// kept.
fn test_the_region_asks_the_metadata_service_again_after_a_failure() {
	mut imds := &Imds{
		region: 'eu-west-1'
		status: 503
	}
	mut server := fake_imds(mut imds)
	defer {
		server.close()
	}
	mut env := env_for({
		'AWS_REGION':                        ''
		'AWS_EC2_METADATA_DISABLED':         ''
		'AWS_EC2_METADATA_SERVICE_ENDPOINT': server.url
	})
	mut now := &Now{
		t: time.utc()
	}
	env.now = fn [mut now] () time.Time {
		return now.t
	}
	mut cache := &RegionCache{
		env: env
	}

	assert cache.get() == 'us-east-1'
	imds.status = 0
	assert cache.get() == 'us-east-1'
	now.t = now.t.add(region_retry)
	assert cache.get() == 'eu-west-1'
	imds.status = 503
	now.t = now.t.add(time.hour)
	assert cache.get() == 'eu-west-1'
}
