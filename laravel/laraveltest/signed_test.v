// Signed URLs in an application, as the Go port's signature_test.go
// checks the ValidateSignature middleware.
module laraveltest

import crypto.hmac
import crypto.sha256
import os
import time
import laravel
import laravel.config
import laravel.middleware
import laravel.routing
import laravel.urls
import laravel.web

fn signed_routes(ignore []string) fn (mut routing.Router, &config.Config) {
	return fn [ignore] (mut route routing.Router, _ &config.Config) {
		mut guarded := route.middleware(middleware.ValidateSignature{
			ignore: ignore
		})
		guarded.get('/unsubscribe/{user}', fn (mut r web.Request) web.Response {
			return web.text('unsubscribed')
		}).name('unsubscribe')
		route.get('/link', fn (mut r web.Request) web.Response {
			link := urls.signed_route(r, 'unsubscribe', {
				'user': '7'
			}) or { return web.fail(err) }
			return web.text(link)
		})
		route.get('/expired', fn (mut r web.Request) web.Response {
			link := urls.temporary_signed_route(r, 'unsubscribe', -time.minute, {
				'user': '7'
			}) or { return web.fail(err) }
			return web.text(link)
		})
	}
}

fn signed_client(name string, key string, ignore []string) &Client {
	return new(laravel.Options{
		root:      os.join_path(os.temp_dir(), 'signed_${name}_${os.getpid()}')
		env:       {
			'APP_URL': 'http://example.com'
		}
		configure: fn [key] (mut cfg config.Config, mut _ config.Env) {
			cfg.app.key = key
		}
		routes:    laravel.Routes{
			web: signed_routes(ignore)
		}
	}, Setup{})
}

const signed_key = 'base64:AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE='

fn test_only_signed_urls_reach_the_route() {
	client := signed_client('only', signed_key, [])
	link := client.get('/link').assert_ok().body()
	assert link.starts_with('http://example.com/unsubscribe/7?signature='), link
	path := link.all_after('http://example.com')

	client.get(path).assert_ok().assert_see('unsubscribed')
	client.get('/unsubscribe/7').assert_forbidden().assert_see('Invalid signature.')
	client.get(path + '0').assert_forbidden().assert_see('Invalid signature.')
	client.get(path + '&utm_source=mail').assert_forbidden()

	expired := client.get('/expired').assert_ok().body().all_after('http://example.com')
	client.get(expired).assert_forbidden().assert_see('This link has expired.')
}

fn test_signed_urls_need_an_application_key() {
	client := signed_client('keyless', '', [])
	client.get('/link').assert_status(500)
	// A URL signed with an empty key is no signed URL.
	forged := hmac.new([]u8{}, 'http://example.com/unsubscribe/7'.bytes(), sha256.sum,
		sha256.block_size).hex()
	client.get('/unsubscribe/7?signature=${forged}').assert_status(500)
}

fn test_ignored_parameters_may_change() {
	client := signed_client('ignored', signed_key, ['utm_source'])
	path := client.get('/link').assert_ok().body().all_after('http://example.com')

	client.get(path + '&utm_source=mail').assert_ok()
	client.get(path + '&user=8').assert_forbidden()
}
