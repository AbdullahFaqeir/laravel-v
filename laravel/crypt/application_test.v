module main

import context
import laravel
import laravel.config
import laravel.console
import laravel.crypt
import laravel.laraveltest

// Ported from the Go port's crypt/application_test.go: commands and tests
// encrypt with the application's key.

struct SealToken {
mut:
	payload &string
}

fn (c SealToken) name() string {
	return 'token:seal'
}

fn (c SealToken) description() string {
	return 'Encrypt a token'
}

fn (c SealToken) run(ctx context.Context, mut _ console.Console) ! {
	sealed := crypt.encrypt(ctx, {
		'token': 'ghp_secret'
	})!
	unsafe {
		*c.payload = sealed
	}
}

fn test_commands_and_tests_encrypt_with_the_applications_key() {
	mut payload := ''
	mut client := laraveltest.new(laravel.Options{
		commands: [console.Command(SealToken{
			payload: &payload
		})]
	}, laraveltest.Setup{})
	client.command('token:seal').assert_successful()
	decrypted := crypt.decrypt[map[string]string](client.context(), payload)!
	assert decrypted['token'] or { '' } == 'ghp_secret'
	app := config.from(client.context()).app
	own := crypt.new(app.key, app.cipher)!
	sealed := crypt.encrypt_string(client.context(), 'ghp_secret')!
	assert own.decrypt_string(sealed)! == 'ghp_secret'
}

fn test_encrypting_without_the_applications_context_fails() {
	if _ := crypt.encrypt_string(context.background(), 'secret') {
		assert false, 'encrypting without an application succeeded'
	} else {
		assert err.msg().starts_with("crypt.encrypt_string needs the application's context"), err.msg()
	}
}
