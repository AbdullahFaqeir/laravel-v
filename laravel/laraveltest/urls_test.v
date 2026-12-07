// The Go port's TestURLsStartAtTheRequestsHostOrElseTheApplicationURL.
module laraveltest

import context
import laravel
import laravel.config
import laravel.console
import laravel.routing
import laravel.urls
import laravel.web

// UserLink prints the URL to user 7.
struct UserLink {}

fn (u UserLink) name() string {
	return 'users:link'
}

fn (u UserLink) description() string {
	return 'Print the URL to user 7'
}

fn (u UserLink) run(ctx context.Context, mut c console.Console) ! {
	c.line(urls.route(ctx, 'users.show', {
		'user': '7'
	})!)
}

fn test_urls_start_at_the_requests_host_or_else_the_application_url() {
	client := new(laravel.Options{
		root:     '/nonexistent-laravel-root'
		env:      {
			'APP_URL': 'https://acme.test'
		}
		commands: [console.Command(UserLink{})]
		routes:   laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.get('/users/{user}', fn (mut r web.Request) web.Response {
					return web.text('user')
				}).name('users.show')
				route.get('/link', fn (mut r web.Request) web.Response {
					link := urls.route(r, 'users.show', {
						'user': '7'
					}) or { return web.fail(err) }
					signed := urls.signed_route(r, 'users.show', {
						'user': '7'
					}) or { return web.fail(err) }
					return web.text('${link} ${signed}')
				})
				mut accounts := route.domain('{account}.acme.test')
				accounts.get('/billing/{invoice}', fn (mut r web.Request) web.Response {
					return web.text('${r.path_value('account')} ${r.path_value('invoice')}')
				}).name('accounts.billing')
				route.get('/verify', fn (mut r web.Request) web.Response {
					urls.verify(r, '/users/7', r.raw_query) or { return web.text('invalid') }
					return web.text('valid')
				})
			}
		}
	}, Setup{})
	ctx := client.context()

	shown := client.get('http://example.com:8080/link').assert_ok().assert_see('http://example.com:8080/users/7 ')
	signed := shown.res.body.all_after(' ')
	assert signed.starts_with('http://example.com:8080/users/7?signature=')
	// A signature made in a request verifies at the same host, and not at
	// another.
	query := signed.all_after('?')
	assert client.get('http://example.com:8080/verify?${query}').res.body == 'valid'
	assert client.get('http://other.test/verify?${query}').res.body == 'invalid'

	client.command('users:link').assert_successful().assert_output_contains('https://acme.test/users/7')
	assert urls.route(ctx, 'users.show', {
		'user': '7'
	})! == 'https://acme.test/users/7'
	outside := urls.signed_route(ctx, 'users.show', {
		'user': '7'
	})!
	urls.verify(ctx, '/users/7', outside.all_after('?'))!
	assert urls.has(ctx, 'users.show') && !urls.has(ctx, 'users.edit')

	// A route's domain is the host of its URLs, on the root's scheme and
	// port.
	billing := urls.route(ctx, 'accounts.billing', {
		'account': 'Laravel'
		'invoice': '42'
		'tab':     'paid'
	})!
	assert billing == 'https://laravel.acme.test/billing/42?tab=paid'
	urls.route(ctx, 'accounts.billing', {
		'invoice': '42'
	}) or { assert err.msg() == 'urls: route "accounts.billing": missing the "account" parameter' }
	urls.route(ctx, 'accounts.billing', {
		'account': 'a.b'
		'invoice': '42'
	}) or {
		assert err.msg() == 'urls: route "accounts.billing": the domain parameter "account" must be one host label, such as acme, not "a.b"'
	}
	assert client.get('http://laravel.acme.test:8080/billing/42').res.body == 'laravel 42'
}
