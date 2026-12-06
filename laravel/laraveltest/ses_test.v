// The SES mailer and disk attachments in an application, as the Go port's
// mail/ses/ses_test.go and mail/email_test.go check them.
module laraveltest

import context
import crypto.hmac
import crypto.sha256
import encoding.base64
import os
import rand
import laravel
import laravel.config
import laravel.httpclienttest
import laravel.httptest
import laravel.jinja
import laravel.mail
import laravel.mail.ses
import laravel.mailtest

// ses_context is the context of a test application, whose HTTP client the
// transport sends with.
fn ses_context() context.Context {
	return new(laravel.Options{
		root: '/nonexistent-laravel-root'
	}).context()
}

// SesDiscard takes email and keeps none.
struct SesDiscard {}

fn (mut d SesDiscard) send(_ context.Context, _ &mail.Email) ! {}

fn ses_render(message mail.Message) &mail.Email {
	mut discard := &SesDiscard{}
	mailers, _ := mail.new(
		config:     &config.Config{}
		transports: {
			'log': mail.Transport(discard)
		}
	)
	return mailers.mailer().to(mail.Address{
		email: 'taylor@laravel.com'
	}).render(context.background(), message) or { panic(err) }
}

// SesSeen is what the test server saw.
@[heap]
struct SesSeen {
mut:
	path          string
	authorization string
	token         string
	body          []u8
	problem       string
}

fn ses_server(status int, answer string, mut seen SesSeen, secret string) &httptest.Server {
	return httptest.new_server(fn [status, answer, mut seen, secret] (mut w httptest.ResponseWriter, r &httptest.Request) {
		seen.path = r.path
		seen.authorization = r.header_value('Authorization')
		seen.token = r.header_value('X-Amz-Security-Token')
		seen.body = r.body.clone()
		if secret != '' {
			verify_signature(r, secret) or { seen.problem = err.msg() }
		}
		w.write_header(status)
		w.write_string(answer)
	}) or { panic(err) }
}

fn with_env(vars map[string]string) map[string]string {
	mut saved := map[string]string{}
	for name, value in vars {
		saved[name] = os.getenv(name)
		os.setenv(name, value, true)
	}
	return saved
}

fn restore_env(saved map[string]string) {
	for name, value in saved {
		if value == '' {
			os.unsetenv(name)
		} else {
			os.setenv(name, value, true)
		}
	}
}

fn test_send_posts_a_raw_message_to_ses() {
	mut seen := &SesSeen{}
	mut srv := ses_server(200, '{"MessageId":"ses-1"}', mut seen, 'secret')
	defer {
		srv.close()
	}
	saved := with_env({
		'AWS_ACCESS_KEY_ID':     'ENVKEY'
		'AWS_SECRET_ACCESS_KEY': 'env-secret'
	})
	defer {
		restore_env(saved)
	}
	mut transport := ses.new(config.SES{
		region:            'eu-west-1'
		credentials:       config.AWSCredentials{
			access_key_id:     'AKID'
			secret_access_key: 'secret'
		}
		configuration_set: 'transactional'
		endpoint:          srv.url
	})

	transport.send(ses_context(), ses_render(mail.Message{
		subject: 'Receipt'
		text:    'Thanks'
		bcc:     [mail.Address{
			email: 'audit@acme.test'
		}]
		tags:    {
			'category': 'receipts'
		}
	}))!

	assert seen.problem == ''
	assert seen.path == '/v2/email/outbound-emails'
	assert seen.authorization.starts_with('AWS4-HMAC-SHA256 Credential=AKID/')
		&& seen.authorization.contains('/eu-west-1/ses/aws4_request'), seen.authorization
	body := jinja.from_json(seen.body.bytestr())!
	assert jinja.marshal(get_item(body, 'Destination'), jinja.MarshalOptions{})! == '{"ToAddresses":["taylor@laravel.com"],"BccAddresses":["audit@acme.test"]}'
	assert (get_item(body, 'FromEmailAddress').as_str() or { '' }) == 'hello@example.com'
	assert (get_item(body, 'ConfigurationSetName').as_str() or { '' }) == 'transactional'
	assert jinja.marshal(get_item(body, 'EmailTags'), jinja.MarshalOptions{})! == '[{"Name":"category","Value":"receipts"}]'
	data := get_item(get_item(get_item(body, 'Content'), 'Raw'), 'Data').as_str() or { '' }
	raw := base64_decode(data)
	assert raw.contains('Subject: Receipt\r\n') && !raw.contains('audit@acme.test'), raw
	// The request body is in the Go port's field order.
	assert seen.body.bytestr().starts_with('{"FromEmailAddress":"hello@example.com","Destination":{')
}

fn test_a_ses_rejection_shows_its_message() {
	mut seen := &SesSeen{}
	mut srv := ses_server(400, '{"message":"Email address is not verified."}', mut seen, '')
	defer {
		srv.close()
	}
	mut transport := ses.new(config.SES{
		region:      'us-east-1'
		credentials: config.AWSCredentials{
			access_key_id:     'AKID'
			secret_access_key: 'secret'
		}
		endpoint:    srv.url
	})
	transport.send(ses_context(), ses_render(mail.Message{
		text: 'Hi'
	})) or {
		assert err.msg().contains('HTTP 400: Email address is not verified.'), err.msg()
		assert err is mail.RejectedError
		if err is mail.RejectedError {
			assert err.status == 400
		}
		return
	}
	assert false, 'SES accepted the email'
}

fn test_a_transport_without_keys_signs_with_the_default_chain() {
	mut seen := &SesSeen{}
	mut srv := ses_server(200, '{"MessageId":"ses-1"}', mut seen, '')
	defer {
		srv.close()
	}
	saved := with_env({
		'AWS_ACCESS_KEY_ID':     'ASIAROLE'
		'AWS_SECRET_ACCESS_KEY': 'role-secret'
		'AWS_SESSION_TOKEN':     'role-token'
	})
	defer {
		restore_env(saved)
	}
	mut transport := ses.new(config.SES{
		region:   'us-east-1'
		endpoint: srv.url
	})
	transport.send(ses_context(), ses_render(mail.Message{
		text: 'Hi'
	}))!

	assert seen.authorization.starts_with('AWS4-HMAC-SHA256 Credential=ASIAROLE/')
		&& seen.token == 'role-token', '${seen.authorization} ${seen.token}'
}

// A transport without a region signs for the one the AWS SDKs find, such
// as AWS_REGION.
fn test_send_finds_the_region() {
	mut seen := &SesSeen{}
	mut srv := ses_server(200, '{"MessageId":"ses-1"}', mut seen, '')
	defer {
		srv.close()
	}
	saved := with_env({
		'AWS_REGION': 'ap-south-1'
	})
	defer {
		restore_env(saved)
	}
	mut transport := ses.new(config.SES{
		credentials: config.AWSCredentials{
			access_key_id:     'AKID'
			secret_access_key: 'secret'
		}
		endpoint:    srv.url
	})
	transport.send(ses_context(), ses_render(mail.Message{
		text: 'Hi'
	}))!
	assert seen.authorization.contains('/ap-south-1/ses/aws4_request'), seen.authorization
}

fn test_ses_needs_a_body() {
	mut transport := ses.new(config.SES{
		region: 'us-east-1'
	})
	email := &mail.Email{
		from: mail.Address{
			email: 'hello@example.com'
		}
	}
	transport.send(ses_context(), email) or {
		assert err.msg() == 'ses: SES needs an HTML or text body'
		return
	}
	assert false
}

// MAIL_MAILER=ses sends through SES with the application's HTTP client,
// configured by the environment.
fn test_the_ses_mailer_is_an_application_mailer() {
	client := new(laravel.Options{
		root: '/nonexistent-laravel-root'
		env:  {
			'MAIL_MAILER':           'ses'
			'AWS_ACCESS_KEY_ID':     'AKID'
			'AWS_SECRET_ACCESS_KEY': 'secret'
			'AWS_DEFAULT_REGION':    'eu-central-1'
			'SES_CONFIGURATION_SET': 'transactional'
		}
	})
	ctx := client.context()
	mut fake := httpclienttest.new(ctx)
	fake.respond('email.eu-central-1.amazonaws.com/*', httpclienttest.json({
		'MessageId': 'ses-9'
	}))
	mail.to(mail.addr('taylor@laravel.com')).send(ctx, mail.Message{
		subject: 'Hi'
		text:    'Hello'
	})!
	fake.assert_sent(fn (req &httpclienttest.Request) bool {
		return req.method == 'POST'
			&& req.url == 'https://email.eu-central-1.amazonaws.com/v2/email/outbound-emails'
			&& req.header.get('Authorization').starts_with('AWS4-HMAC-SHA256 Credential=AKID/')
			&& req.body.bytestr().contains('"ConfigurationSetName":"transactional"')
	})
}

fn test_a_disk_attachment_reads_from_the_applications_disk() {
	dir := os.join_path(os.temp_dir(), 'laraveltest-contracts-${rand.ulid()}')
	os.mkdir_all(os.join_path(dir, 'contracts')) or { panic(err) }
	defer {
		os.rmdir_all(dir) or {}
	}
	os.write_file(os.join_path(dir, 'contracts', '8f3a.pdf'), '%PDF contract') or { panic(err) }
	client := new(laravel.Options{
		root:      '/nonexistent-laravel-root'
		configure: fn [dir] (mut cfg config.Config, mut env config.Env) {
			cfg.filesystems.disks['contracts'] = config.LocalDisk{
				root: dir
			}
		}
	})
	fake := mailtest.new(client.context())
	ctx := client.context()

	mail.to(mail.addr('taylor@laravel.com')).send(ctx, mail.Message{
		text:        'Your contract'
		attachments: [
			mail.attach_disk('contracts', 'contracts/8f3a.pdf').as('Contract.pdf'),
		]
	})!

	data := fake.emails()[0].attachments[0].read(context.background())!
	assert data.bytestr() == '%PDF contract'

	// A disk the application doesn't have fails the send.
	mail.to(mail.addr('taylor@laravel.com')).send(ctx, mail.Message{
		text:        'Your contract'
		attachments: [mail.attach_disk('vault', 'a.pdf')]
	}) or {
		assert err.msg() == "mail: the attachment a.pdf is on the disk vault: there's no disk named vault in config.filesystems.disks"
		return
	}
	assert false
}

fn get_item(v jinja.Value, key string) jinja.Value {
	return v.get_item(jinja.from_str(key)) or { jinja.none_value }
}

fn base64_decode(s string) string {
	return base64.decode(s).bytestr()
}

// verify_signature checks the SigV4 signature of the request r received,
// as AWS does, over the headers and body that arrived.
fn verify_signature(r &httptest.Request, secret string) ! {
	mut fields := map[string]string{}
	for part in r.header_value('Authorization').trim_string_left('AWS4-HMAC-SHA256 ').split(', ') {
		fields[part.all_before('=')] = part.all_after('=')
	}
	scope := fields['Credential'].all_after('/')
	day := scope.all_before('/')
	region := scope.all_after('/').all_before('/')
	signed := fields['SignedHeaders'].split(';')
	if 'host' !in signed || 'content-type' !in signed || 'x-amz-date' !in signed {
		return error('the signed headers are ${signed}, want host, content-type, and x-amz-date')
	}
	mut canonical := ''
	for name in signed {
		value := r.header_value(name)
		canonical += name + ':' + value.fields().join(' ') + '\n'
	}
	request := [r.method, r.path, r.query, canonical, fields['SignedHeaders'],
		sha256.sum(r.body).hex()].join('\n')
	to_sign := ['AWS4-HMAC-SHA256', r.header_value('X-Amz-Date'), scope,
		sha256.sum(request.bytes()).hex()].join('\n')
	mut key := ('AWS4' + secret).bytes()
	for part in [day, region, 'ses', 'aws4_request', to_sign] {
		key = hmac.new(key, part.bytes(), sha256.sum, sha256.block_size)
	}
	if fields['Signature'] != key.hex() {
		return error('the signature is ${fields['Signature']}, want ${key.hex()} for the request that arrived')
	}
}
