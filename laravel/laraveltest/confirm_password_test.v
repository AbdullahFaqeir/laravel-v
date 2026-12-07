// PHP Laravel's RequirePasswordTest: the RequirePassword middleware lets a
// recent confirmation through, and sends an old one to the confirmation
// route, or answers JSON with a 423.
module laraveltest

import time
import x.json2
import laravel
import laravel.auth
import laravel.config
import laravel.routing
import laravel.web

fn confirm_client(timeout int) &Client {
	return new(laravel.Options{
		root:      '/nonexistent-laravel-root'
		configure: fn [timeout] (mut cfg config.Config, mut _ config.Env) {
			if timeout > 0 {
				cfg.auth.password_timeout = timeout
			}
		}
		routes:    laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.get('/password-confirm', fn (mut r web.Request) web.Response {
					return web.text('foo')
				}).name('password.confirm')
				route.get('/confirm', fn (mut r web.Request) web.Response {
					return web.text('foo')
				}).name('my-password.confirm')
				mut guarded := route.middleware(auth.RequirePassword{})
				guarded.get('/test-route', fn (mut r web.Request) web.Response {
					return web.text('foobar')
				})
				mut custom := route.middleware(auth.RequirePassword{
					route: 'my-password.confirm'
				})
				custom.get('/custom-route', fn (mut r web.Request) web.Response {
					return web.text('foobar')
				})
				mut short := route.middleware(auth.RequirePassword{
					timeout: 100 * time.second
				})
				short.get('/short-route', fn (mut r web.Request) web.Response {
					return web.text('foobar')
				})
				route.post('/password-confirm', fn (mut r web.Request) web.Response {
					auth.password_confirmed(mut r)
					return auth.redirect_intended('/')
				})
			}
		}
	}, Setup{}).freeze_second()
}

fn confirmed_ago(c &Client, seconds i64) &Client {
	return c.with_session({
		auth.password_confirmed_key: json2.Any(time.now().unix() - seconds)
	})
}

fn test_the_user_sees_the_page_when_the_password_was_recently_confirmed() {
	c := confirm_client(0)
	confirmed_ago(c, 0).get('/test-route').assert_ok().assert_see('foobar')
}

fn test_the_user_is_sent_to_the_confirmation_route_when_it_was_not() {
	c := confirm_client(0).without_redirects()
	confirmed_ago(c, 10801).get('/test-route').assert_redirect('/password-confirm')
	// No confirmation at all is an old one.
	c.get('/test-route').assert_redirect('/password-confirm')
}

fn test_a_custom_route_and_timeout() {
	c := confirm_client(0).without_redirects()
	confirmed_ago(c, 10801).get('/custom-route').assert_redirect('/confirm')
	confirmed_ago(c, 99).get('/short-route').assert_ok()
	confirmed_ago(c, 101).get('/short-route').assert_redirect('/password-confirm')
}

fn test_a_json_request_gets_a_423() {
	c := confirm_client(0)
	confirmed_ago(c, 10801).get_json('/test-route').assert_status(423).assert_exact_json(json_any('{"message":"Password confirmation required."}'))
}

fn test_the_password_timeout_is_configurable() {
	c := confirm_client(500).without_redirects()
	confirmed_ago(c, 495).get('/test-route').assert_ok().assert_see('foobar')
	confirmed_ago(c, 501).get('/test-route').assert_redirect('/password-confirm')
}

fn test_confirming_returns_to_the_page() {
	c := confirm_client(0)
	c.get('/test-route').assert_see('foo')
	c.post('/password-confirm', map[string]string{}).assert_ok().assert_see('foobar')
	c.get('/test-route').assert_ok().assert_see('foobar')
}

fn json_any(text string) json2.Any {
	return json2.decode[json2.Any](text) or { panic(err) }
}
