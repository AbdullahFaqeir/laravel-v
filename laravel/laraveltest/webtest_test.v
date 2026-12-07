// The Go port's webtest assertions_test.go and webtest_test.go: the test
// client follows redirects, and its assertions check statuses, redirects,
// headers, JSON, the session, who is logged in and the errors reported.
// A recording client keeps the failures its assertions find, so a test
// can check them.
module laraveltest

import context
import x.json2
import laravel
import laravel.auth
import laravel.config
import laravel.httpclient
import laravel.httpclienttest
import laravel.log
import laravel.queue
import laravel.routing
import laravel.urls
import laravel.validation
import laravel.validation.rule
import laravel.web
import time

const webtest_users = '{"data":[{"id":1,"name":"Taylor","team":{"id":7,"name":"Laravel"}},{"id":2,"name":"Abigail","team":null}],"meta":{"total":2}}'

// answers is a client of an application that answers every GET to its
// paths with what they map to.
fn answers(pages map[string]web.Response) &Client {
	return new(laravel.Options{
		root:   '/nonexistent-laravel-root'
		routes: laravel.Routes{
			web: fn [pages] (mut route routing.Router, _ &config.Config) {
				for path, page in pages {
					route.get(path, fn [page] (mut _ web.Request) web.Response {
						return page
					})
				}
			}
		}
	}, Setup{})
}

fn json_page(body string) web.Response {
	return web.Response{
		status: 200
		body:   body
	}.with_header('Content-Type', 'application/json')
}

fn html_page(body string) web.Response {
	return web.html(body)
}

// setting_cookies is a page whose response sets cookies with these
// Set-Cookie lines, as written.
fn setting_cookies(page web.Response, lines ...string) web.Response {
	mut res := page
	for line in lines {
		res.header.add_custom('Set-Cookie', line) or {}
	}
	return res
}

// want_failures checks that the recording client's assertions failed once
// for each of want, in order, each containing its text.
fn want_failures(failures &AssertionFailures, want ...string) {
	mut f := unsafe { failures }
	got := f.all()
	assert got.len == want.len, 'the failures are ${got}, want ${want.len}'
	for i, text in want {
		assert got[i].contains(text), 'failure ${i} is "${got[i]}", want it to contain "${text}"'
	}
}

fn json_any(text string) json2.Any {
	return json2.decode[json2.Any](text) or { panic(err) }
}

fn test_assert_json_contains_the_expected_json() {
	c := answers({
		'/': json_page(webtest_users)
	})
	c.get('/').assert_json(json_any('{"data": [{"name": "Taylor"}]}')).assert_exact_json(json_any('{"meta": {"total": 2},
		"data": [{"id": 1, "name": "Taylor", "team": {"name": "Laravel", "id": 7}},
		{"id": 2, "name": "Abigail", "team": null}]}'))

	r, failures := c.recording()
	res := r.get('/')
	res.assert_json(json_any('{"data": [{"name": "Abigail"}]}'))
	res.assert_json(json_any('{"meta": {"count": 2}}'))
	res.assert_exact_json(json_any('{"meta": {"total": 2}}'))
	res.assert_exact_json(json_any('{"data": [{"id": 1, "name": "Taylor", "team": {"id": 7, "name": "Laravel"}}], "meta": {"total": 2}}'))
	want_failures(failures, '"data.0.name" is "Taylor"', '"meta.count" is missing', 'it has "data" too',
		'"data" has 2 items, not 1')
}

fn test_assert_similar_json_compares_lists_in_any_order() {
	c := answers({
		'/': json_page('{"tags":["php","go",{"name":"rust"}]}')
	})
	c.get('/').assert_similar_json(json_any('{"tags": [{"name": "rust"}, "go", "php"]}'))

	r, failures := c.recording()
	res := r.get('/')
	res.assert_similar_json(json_any('{"tags": ["go", "php"]}'))
	res.assert_similar_json(json_any('{"tags": ["go", "php", "rust"]}'))
	want_failures(failures, 'has 3 items, not 2', '"tags.2" is {"name":"rust"}')
}

fn test_assert_json_fragment_searches_the_whole_body() {
	c := answers({
		'/': json_page(webtest_users)
	})
	c.get('/').assert_json_fragment(json_any('{"id": 7, "name": "Laravel"}')).assert_json_fragment(json_any('{"name": "Abigail"}')).assert_json_missing(json_any('{"name": "Abigail", "id": 1}'))

	r, failures := c.recording()
	res := r.get('/')
	res.assert_json_fragment(json_any('{"name": "Abigail", "id": 1}'))
	res.assert_json_missing(json_any('{"name": "Laravel"}'))
	want_failures(failures, 'doesn\'t contain the fragment {"id":1,"name":"Abigail"}', '"data.0.team" contains the fragment')
}

fn test_assert_json_structure_checks_keys_at_every_level() {
	c := answers({
		'/': json_page(webtest_users)
	})
	c.get('/').assert_json_structure('{"data": {"*": ["id"]}}').assert_exact_json_structure('{"data": {"*": ["id", "name", "team"]}, "meta": ["total"]}')

	r, failures := c.recording()
	res := r.get('/')
	res.assert_json_structure('{"data": {"*": ["email"]}}')
	res.assert_exact_json_structure('{"data": {"*": ["id", "name"]}, "meta": ["total"]}')
	res.assert_json_structure('{"meta": {"total": ["value"]}}')
	want_failures(failures, '"data.0.email" is missing', 'it has "data.0.team" too', '"meta.total" is 2, not an object with "value"')
}

fn test_the_json_path_assertions_read_the_value_at_the_path() {
	c := answers({
		'/': json_page(webtest_users)
	})
	c.get('/').assert_json_count('data', 2).assert_json_count('', 2).assert_json_count('data.0.team',
		2).assert_json_path_where[int]('meta.total', fn (total int) bool {
		return total > 1
	}).assert_json_missing_path('data.0.email').assert_json_missing_path('data.2')

	r, failures := c.recording()
	res := r.get('/')
	res.assert_json_count('data', 3)
	res.assert_json_count('meta.total', 1)
	res.assert_json_path_where[[]int]('data.0.name', fn (n []int) bool {
		return true
	})
	res.assert_json_path_where[int]('meta.total', fn (total int) bool {
		return total > 2
	})
	res.assert_json_missing_path('data.1.team')
	want_failures(failures, '"data" has 2 items, want 3', '"meta.total" is 2, not a list or object',
		"doesn't decode into", '"meta.total" is 2, which fails the check', 'has null at "data.1.team"')
}

fn test_assert_json_matches_needs_every_key_checked() {
	c := answers({
		'/': json_page(webtest_users)
	})
	c.get('/').assert_json_matches(fn (mut j Json) {
		j.count('data', 2).count_between('data', 1, 3).contains('data.0.team', 'Laravel')
		j.first('data', fn (mut user Json) {
			user.equals('name', 'Taylor').where[i64]('id', fn (id i64) bool {
				return id == 1
			}).has('team')
		})
		j.each('data', fn (mut user Json) {
			user.has('id').missing('password').etc()
		})
		j.scope('meta', fn (mut meta Json) {
			meta.equals('total', 2)
		})
	})

	r, failures := c.recording()
	r.get('/').assert_json_matches(fn (mut j Json) {
		j.has('data')
		j.each('data', fn (mut user Json) {
			user.equals('name', 'Taylor').etc()
		})
		j.first('data', fn (mut user Json) {
			user.has('name')
		})
		j.has_any('links', 'pagination').equals('missing.path', 1)
	})
	want_failures(failures, 'want "data.1.name" in the JSON body to be "Taylor", but "data.1.name" is "Abigail"',
		'"data.0" in the JSON body has keys that no assertion checks: [\'data.0.id\', \'data.0.team\']',
		"want the JSON body to have one of ['links', 'pagination']", 'want "missing.path" in the JSON body to have a value',
		"the JSON body has keys that no assertion checks: ['meta']")
}

fn test_assert_json_matches_marks_checked_keys_on_an_empty_path() {
	list := '[{"id":1,"name":"Taylor"},{"id":2,"name":"Abigail"}]'
	c := answers({
		'/list':  json_page(list)
		'/one':   json_page('[{"id":1}]')
		'/users': json_page(webtest_users)
		'/total': json_page('{"total":2}')
	})
	c.get('/list').assert_json_matches(fn (mut j Json) {
		j.count('', 2).each('', fn (mut user Json) {
			user.has('id').has('name')
		})
	})
	c.get('/one').assert_json_matches(fn (mut j Json) {
		j.first('', fn (mut user Json) {
			user.equals('id', 1)
		})
	})
	c.get('/users').assert_json_matches(fn (mut j Json) {
		j.scope('data', fn (mut data Json) {
			data.each('', fn (mut user Json) {
				user.has('id').has('name').has('team')
			})
		})
		j.scope('meta', fn (mut meta Json) {
			meta.equals('', {
				'total': 2
			})
		})
	})
	c.get('/total').assert_json_matches(fn (mut j Json) {
		j.where[map[string]int]('', fn (m map[string]int) bool {
			return m['total'] == 2
		})
	})

	// first('') on a list of several items still reports the others.
	r, failures := c.recording()
	r.get('/list').assert_json_matches(fn (mut j Json) {
		j.first('', fn (mut user Json) {
			user.has('id').has('name')
		})
	})
	want_failures(failures, "the JSON body has keys that no assertion checks: ['1']")
}

fn test_assert_inertia_matches_leaves_top_level_props_open() {
	c := answers({
		'/users': html_page('<script type="application/json" data-page="app">{"component":"Users/Index","props":{"errors":{},"users":[{"id":1,"name":"Taylor","password":"secret"}]}}</script>')
	})
	c.get('/users').assert_inertia_matches(fn (mut props Json) {
		props.count('users', 1).first('users', fn (mut user Json) {
			user.equals('name', 'Taylor').etc()
		})
	})

	r, failures := c.recording()
	r.get('/users').assert_inertia_matches(fn (mut props Json) {
		props.first('users', fn (mut user Json) {
			user.has('id').has('name')
		})
	})
	want_failures(failures, '"users.0" in the Inertia page\'s props has keys that no assertion checks: [\'users.0.password\']')
}

fn test_the_status_assertions_check_the_status() {
	c := answers({
		'/429': web.Response{
			status: 429
		}
		'/503': web.Response{
			status: 503
		}
		'/202': web.Response{
			status: 202
		}
		'/422': web.Response{
			status: 422
		}
		'/old': web.redirect('/new')
		'/new': web.text('new')
	})
	c.get('/429').assert_too_many_requests().assert_client_error()
	c.get('/503').assert_service_unavailable().assert_server_error()
	c.get('/202').assert_accepted().assert_successful()
	c.without_redirects().get('/old').assert_found()

	r, failures := c.recording()
	r.get('/422').assert_conflict().assert_server_error().assert_successful()
	r.get('/old').assert_found()
	want_failures(failures, 'want status 409 Conflict', 'want a server error, 5xx', 'want a successful status, 2xx',
		'the client followed the redirect')
}

fn test_assert_see_in_order_finds_texts_as_written_or_escaped() {
	c := answers({
		'/': html_page('<ol><li>O&#39;Brien</li><li><b>Otwell</b></li><li>Abigail</li></ol>')
	})
	c.get('/').assert_see_in_order("O'Brien", 'Otwell', 'Abigail').assert_see_html('<b>Otwell</b>').assert_dont_see_html("O'Brien")

	r, failures := c.recording()
	r.get('/').assert_see_in_order('Abigail', 'Otwell').assert_see_html("O'Brien")
	want_failures(failures, '"Otwell" isn\'t after those before it', 'body doesn\'t contain "O\'Brien"')
}

fn test_the_header_assertions_read_the_headers() {
	download := setting_cookies(web.Response{
		status: 200
	}.with_header('Content-Type', 'text/csv; charset=utf-8').with_header('Content-Disposition',
		"attachment; filename=\"R_sum_.csv\"; filename*=UTF-8''R%C3%A9sum%C3%A9.csv"), 'theme=dark',
		'draft=; Max-Age=0')
	c := answers({
		'/':     download
		'/json': json_page('{}')
	})
	c.get('/').assert_download('Résumé.csv').assert_header_present('Content-Type').assert_header_contains('Content-Type',
		'charset=utf-8').assert_cookie_present('theme')

	r, failures := c.recording()
	r.get('/').assert_download('report.csv').assert_header_present('ETag').assert_cookie_present('draft')
	r.get('/json').assert_download('report.csv')
	want_failures(failures, 'want a download of "report.csv", but it downloads "Résumé.csv"', 'want the header ETag',
		'removes the cookie "draft"', 'has no Content-Disposition header')
}

fn test_cookie_is_the_last_one_a_response_sets() {
	c := answers({
		'/': setting_cookies(web.text(''), 'theme=light', 'theme=dark', 'draft=1', 'draft=; Max-Age=0')
	})
	c.get('/').assert_cookie('theme', 'dark').assert_cookie_expired('draft')
}

fn test_with_ip_sends_requests_from_the_address() {
	c := new(laravel.Options{
		root:   '/nonexistent-laravel-root'
		routes: laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.get('/', fn (mut r web.Request) web.Response {
					return web.text('from ${r.ip}')
				})
			}
		}
	}, Setup{})
	c.with_ip('10.0.0.1').get('/').assert_see('from 10.0.0.1')
	c.with_ip('2001:db8::1').get('/').assert_see('from 2001:db8::1')
}

fn test_fake_files_have_their_sizes() {
	file := fake_file('document', 'report.pdf', 3)
	assert file.content.len == 3 * 1024 && file.field == 'document'
	image := fake_image('avatar', 'taylor.png', 64, 48)
	bytes := image.content.bytes()
	assert bytes[..8] == [u8(0x89), `P`, `N`, `G`, `\r`, `\n`, 0x1a, `\n`]
	width := (u32(bytes[16]) << 24) | (u32(bytes[17]) << 16) | (u32(bytes[18]) << 8) | u32(bytes[19])
	height := (u32(bytes[20]) << 24) | (u32(bytes[21]) << 16) | (u32(bytes[22]) << 8) | u32(bytes[23])
	assert width == 64 && height == 48
}

// A Member logs in to the shop.
struct Member {
	id             i64
	email          string
	password       string
	remember_token string
}

// Members finds the one member, Taylor.
struct Members {}

fn (m Members) find(_ context.Context, id string) !(Member, bool) {
	if id != '7' {
		return Member{}, false
	}
	return webtest_taylor, true
}

fn (m Members) find_for_login(ctx context.Context, _ string) !(Member, bool) {
	return m.find(ctx, '7')
}

fn (m Members) update_password(_ context.Context, mut _ Member, _ string) ! {}

fn (m Members) update_remember_token(_ context.Context, mut _ Member, _ string) ! {}

const webtest_taylor = Member{
	id:       7
	email:    'taylor@laravel.com'
	password: r'$2y$04$hash'
}

// DeclinedError is an error with a reason, for assert_error_where.
struct DeclinedError {
	Error
	reason string
}

fn (e DeclinedError) msg() string {
	return 'the card was declined: ${e.reason}'
}

fn (e DeclinedError) code() int {
	return 402
}

// CheckoutError wraps the error of a checkout, keeping its status.
struct CheckoutError {
	Error
	cause IError
}

fn (e CheckoutError) msg() string {
	return 'checking out: ${e.cause.msg()}'
}

fn (e CheckoutError) code() int {
	return e.cause.code()
}

fn (e CheckoutError) unwrap() IError {
	return e.cause
}

const rate_limited = error('the provider limited the rate')

// ProviderError is an error a payment provider returned, for
// assert_reported_where.
struct ProviderError {
	Error
	code_text string
	cause     IError
}

fn (e ProviderError) msg() string {
	return 'the provider answered ${e.code_text}'
}

fn (e ProviderError) unwrap() IError {
	return e.cause
}

// ChargeError wraps a provider's error, as an application reports it.
struct ChargeError {
	Error
	cause IError
}

fn (e ChargeError) msg() string {
	return 'charging the card: ${e.cause.msg()}'
}

fn (e ChargeError) unwrap() IError {
	return e.cause
}

// PostForm is a form that needs a title.
struct PostForm {
	title string
}

fn (f &PostForm) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.title, rule.required))
}

// shop is a client of an application with a form, logins and signed
// links.
fn shop() &Client {
	return new(laravel.Options{
		root:       '/nonexistent-laravel-root'
		users:      [laravel.users[Member](Members{})]
		middleware: fn (mut m laravel.Middleware, _ &config.Config) {
			m.web << auth.Session[Member]{}
		}
		routes:     laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.get('/profile/edit', fn (mut _ web.Request) web.Response {
					return web.text('edit')
				})
				route.post('/profile', fn (mut r web.Request) web.Response {
					r.validate[PostForm]() or { return web.fail(err) }
					return web.back()
				})
				route.post('/sign-up', fn (mut r web.Request) web.Response {
					mut s := r.session()
					s.flash_input({
						'email':    json2.Any(r.input('email'))
						'password': json2.Any(r.input('password'))
					})
					s.put_any('cart.items', json2.Any([json2.Any(3), json2.Any(7)]))
					return web.back()
				})
				route.post('/login', fn (mut r web.Request) web.Response {
					auth.login(mut r, webtest_taylor, false) or { return web.fail(err) }
					return web.redirect_route('orders.show', {
						'order': '42'
					})
				})
				route.post('/logout', fn (mut r web.Request) web.Response {
					auth.logout(mut r) or { return web.fail(err) }
					return web.redirect('/')
				})
				route.get('/orders/{order}', fn (mut _ web.Request) web.Response {
					return web.text('order')
				}).name('orders.show')
				route.get('/invoices/{invoice}', fn (mut _ web.Request) web.Response {
					return web.text('invoice')
				}).name('invoices.show')
				route.post('/invoices', fn (mut r web.Request) web.Response {
					link := urls.temporary_signed_route(r, 'invoices.show', time.hour, {
						'invoice': '5'
						'format':  'pdf'
					}) or { return web.fail(err) }
					return web.redirect(link)
				})
				route.get('/', fn (mut _ web.Request) web.Response {
					return web.text('home')
				})
				route.post('/checkout', fn (mut r web.Request) web.Response {
					web.report(r, ChargeError{
						cause: ProviderError{
							code_text: 'rate_limited'
							cause:     rate_limited
						}
					})
					return web.fail(CheckoutError{
						cause: DeclinedError{
							reason: 'insufficient funds'
						}
					})
				})
			}
		}
	}, Setup{})
}

fn test_assert_redirect_back_compares_with_the_page_the_request_came_from() {
	c := shop().without_redirects()
	c.from('/profile/edit').post('/profile', {
		'title': 'Hi'
	}).assert_redirect_back().assert_redirect_back_without_errors()
	c.from('http://localhost/profile/edit').post('/profile', {}).assert_redirect_back_with_errors('title')

	r, failures := shop().without_redirects().recording()
	r.post('/profile', {}).assert_redirect_back()
	r.from('/profile/edit').post('/login', {}).assert_redirect_back()
	r.from('/profile/edit').post('/profile', {}).assert_redirect_back_without_errors()
	want_failures(failures, "the request didn't say which page it came from", 'want a redirect back to /profile/edit',
		'want validation to pass')
}

fn test_assert_redirect_to_route_builds_the_routes_url() {
	shop().post('/login', {}).assert_redirect_to_route('orders.show', {
		'order': '42'
	}).assert_redirect_contains('/orders/4')

	r, failures := shop().recording()
	res := r.post('/login', {})
	res.assert_redirect_to_route('orders.show', {
		'order': '43'
	})
	res.assert_redirect_to_route('orders.missing', {})
	res.assert_redirect_contains('/carts')
	res.assert_redirect('')
	want_failures(failures, 'want a redirect to http://localhost/orders/43, the route "orders.show"',
		'the URL of the route "orders.missing" can\'t be built', 'want a redirect to a location that contains "/carts"',
		"assert_redirect needs the location to expect: for a location you can't predict, such as one with a generated ID, use assert_redirect_contains")
}

fn test_assert_redirect_to_signed_route_checks_the_signature() {
	shop().post('/invoices', {}).assert_redirect_to_signed_route('invoices.show', {
		'invoice': '5'
		'format':  'pdf'
	})

	r, failures := shop().recording()
	r.post('/invoices', {}).assert_redirect_to_signed_route('invoices.show', {
		'invoice': '6'
		'format':  'pdf'
	})
	r.post('/login', {}).assert_redirect_to_signed_route('orders.show', {
		'order': '42'
	})
	want_failures(failures, 'want a redirect to a signed URL of http://localhost/invoices/6?format=pdf',
		'its signature fails')
}

fn test_the_session_assertions_read_old_input_and_values() {
	shop().post('/sign-up', {
		'email':    'taylor@laravel.com'
		'password': 'secret'
	}).assert_session_has_input('email', 'taylor@laravel.com').assert_session_missing_input('password').assert_session_present('cart.items').assert_session_where[[]i64]('cart.items',
		fn (items []i64) bool {
		return items.len == 2 && items[1] == 7
	})

	r, failures := shop().recording()
	r.post('/sign-up', {
		'email': 'taylor@laravel.com'
	}).assert_session_has_input('email', 'abigail@laravel.com').assert_session_missing_input('email').assert_session_present('coupon').assert_session_where[[]int]('cart.items',
		fn (items []int) bool {
		return items.len == 3
	})
	want_failures(failures, 'the old input at "email" is "taylor@laravel.com"', 'flashed "taylor@laravel.com" as old input at "email"',
		'the session has nothing at "coupon"', 'the session value at "cart.items" is [3,7], which fails the check')
}

fn test_the_auth_assertions_read_the_sessions_user() {
	c := shop()
	c.get('/').assert_guest()
	c.post('/login', {}).assert_authenticated().assert_authenticated_as(Member{ id: 7 })
	c.post('/logout', {}).assert_guest()
	c.acting_as(webtest_taylor).get('/').assert_guest()

	r, failures := shop().recording()
	r.get('/').assert_authenticated()
	r.post('/login', {}).assert_guest().assert_authenticated_as(Member{ id: 8 })
	want_failures(failures, 'want a user logged in to the session, but none is', 'want no user logged in to the session, but the user with ID 7 is',
		'want the user with ID 8 logged in to the session, but the user with ID 7 is')
}

fn test_the_error_assertions_match_the_errors_type() {
	shop().post('/checkout', {}).assert_payment_required().assert_error_where[DeclinedError](fn (err DeclinedError) bool {
		return err.reason == 'insufficient funds'
	}).assert_reported(rate_limited).assert_reported_where[ProviderError](fn (err ProviderError) bool {
		return err.code_text == 'rate_limited'
	}).assert_not_reported(error('the handler timed out'))

	r, failures := shop().recording()
	r.post('/checkout', {}).assert_error_where[DeclinedError](fn (err DeclinedError) bool {
		return err.reason == 'expired'
	}).assert_error_where[ProviderError](fn (err ProviderError) bool {
		return true
	}).assert_not_reported(rate_limited).assert_reported_where[ProviderError](fn (err ProviderError) bool {
		return err.code_text == 'card_declined'
	}).assert_reported_where[DeclinedError](fn (err DeclinedError) bool {
		return true
	})
	want_failures(failures, 'which fails the check', 'want a laraveltest.ProviderError', 'want no MessageError "the provider limited the rate"',
		'the request reported ProviderError "the provider answered rate_limited", which fails the check',
		'want a reported laraveltest.DeclinedError')
}

// The Go port's webtest_test.go.

fn test_assert_redirect_matches_the_path_on_any_host() {
	c := answers({
		'/old':  web.redirect('http://elsewhere.example.com/dashboard?tab=posts')
		'/home': web.redirect('http://elsewhere.example.com')
		'/page': web.redirect('http://elsewhere.example.com?page=2')
	})
	c.get('/old').assert_redirect('/dashboard?tab=posts').assert_redirect('http://elsewhere.example.com/dashboard?tab=posts')
	c.get('/home').assert_redirect('/')
	c.get('/page').assert_redirect('/?page=2')

	r, failures := c.recording()
	r.get('/home').assert_redirect('/dashboard')
	r.get('/old').assert_redirect('/')
	want_failures(failures, 'want a redirect to /dashboard', 'want a redirect to /')
}

fn test_the_client_resolves_relative_redirects_against_the_request_url() {
	c := new(laravel.Options{
		root:   '/nonexistent-laravel-root'
		routes: laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.get('/posts/new', fn (mut _ web.Request) web.Response {
					return web.Response{
						status: 303
					}.with_header('Location', '42?tab=comments#latest')
				})
				route.get('/posts/42', fn (mut r web.Request) web.Response {
					return web.text('${r.header.get(.host) or { '' }} ${r.path}?${r.raw_query} ${r.scheme}')
				})
			}
		}
	}, Setup{})
	c.get('https://team.example.org/posts/new').assert_ok().assert_see('team.example.org /posts/42?tab=comments https')
}

fn test_assert_see_finds_text_a_template_escaped() {
	c := answers({
		'/': html_page('<h1>O&#39;Brien &amp; Sons &lt;taylor&#43;orders@laravel.com&gt;</h1>')
	})
	c.get('/').assert_see("O'Brien & Sons <taylor+orders@laravel.com>").assert_see('<h1>')

	r, failures := c.recording()
	r.get('/').assert_dont_see("O'Brien")
	want_failures(failures, 'body contains')
}

fn test_assert_json_path_reads_a_list_body() {
	c := answers({
		'/': json_page('[{"name": "Taylor", "roles": ["admin"]}, {"name": "Abigail"}]')
	})
	c.get('/').assert_json_path('1.name', 'Abigail').assert_json_path('0.roles.0', 'admin')
}

// blog is a client of an application whose posts need a title and whose
// reports fail.
fn blog() &Client {
	return new(laravel.Options{
		root:   '/nonexistent-laravel-root'
		routes: laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.post('/posts', fn (mut r web.Request) web.Response {
					r.validate[PostForm]() or { return web.fail(err) }
					return web.redirect('/posts')
				})
				route.get('/reports', fn (mut _ web.Request) web.Response {
					return web.fail(error('the reports database refused the connection'))
				})
			}
		}
	}, Setup{})
}

fn test_a_failed_assertion_describes_the_response() {
	r, failures := blog().recording()
	r.post('/posts', {}).assert_redirect('/posts')
	r.get('/reports').assert_ok()
	r.get('/reports').assert_header('Content-Type', 'application/json')
	r.post('/post', {}).assert_session_has('status', 'Published.')
	r.post('/posts', {}).assert_invalid('body', 'slug')
	want_failures(failures, 'the client followed 302 Found to http://localhost/\nthe response is 404 Not Found',
		'the response is 500 Internal Server Error\nrendered from the error: MessageError "the reports database refused the connection"',
		'the response is 500 Internal Server Error\nrendered from the error: MessageError "the reports database refused the connection"',
		'the response is 404 Not Found', "['body', 'slug']")
}

fn test_assert_invalid_message_reads_forms_and_json() {
	c := blog()
	c.post('/posts', {}).assert_invalid_message('title', 'is required')
	c.post_json('/posts', map[string]string{}).assert_invalid_message('title', 'The title field is required.')

	r, failures := blog().recording()
	r.post('/posts', {}).assert_invalid_message('title', 'too long').assert_invalid_message('body',
		'is required')
	want_failures(failures, 'no error for "title" contains "too long"', 'no error for "body" contains "is required"')
}

fn test_assert_valid_fails_on_a_422_without_json_errors() {
	c := answers({
		'/': web.Response{
			status: 422
			body:   'The title is missing.'
		}
	})
	r, failures := c.recording()
	r.get('/').assert_valid().assert_valid('title')
	want_failures(failures, 'validation failed with a 422 that has no JSON errors', 'validation failed with a 422 that has no JSON errors')
}

fn test_the_client_follows_redirects_to_their_page() {
	c := new(laravel.Options{
		root:   '/nonexistent-laravel-root'
		routes: laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.post('/posts', fn (mut r web.Request) web.Response {
					r.validate[PostForm]() or { return web.fail(err) }
					return web.redirect('/posts/1').with('status', 'Published.')
				})
				route.get('/posts/1', fn (mut r web.Request) web.Response {
					mut s := r.session()
					status := s.get('status') or { json2.Any('') }
					return web.text('post 1 ${status.str()} ${r.header.get_custom('X-Inertia') or {
						''
					}}')
				})
				route.get('/posts/create', fn (mut _ web.Request) web.Response {
					return web.text('create')
				})
				route.get('/checkout', fn (mut _ web.Request) web.Response {
					return web.redirect('https://pay.example.org/session')
				})
				route.post('/uploads', fn (mut _ web.Request) web.Response {
					return web.Response{
						status: 307
					}.with_header('Location', '/posts/1')
				})
			}
		}
	}, Setup{})
	form := c.with_header('Referer', 'http://localhost/posts/create')

	form.post('/posts', {
		'title': 'Go'
	}).assert_redirect('/posts/1').assert_ok().assert_see('post 1 Published.').assert_session_has('status',
		'Published.')
	form.post('/posts', {}).assert_redirect('/posts/create').assert_invalid('title').assert_see('create')
	c.with_header('X-Inertia', 'true').post('/posts', {
		'title': 'Go'
	}).assert_see('post 1 Published. true')

	c.get('/checkout').assert_status(302).assert_header('Location', 'https://pay.example.org/session')
	c.post('/uploads', {}).assert_status(307)
	c.without_redirects().post('/posts', {
		'title': 'Go'
	}).assert_status(302).assert_header('Location', '/posts/1')

	r, failures := c.recording()
	r.post('/posts', {
		'title': 'Go'
	}).assert_status(302)
	want_failures(failures, 'check it with assert_redirect, or send the request with client.without_redirects()')
}

fn test_a_redirect_loop_stops_the_test() {
	c := answers({
		'/loop': web.redirect('/loop')
	})
	r, failures := c.recording()
	r.get('/loop')
	want_failures(failures, 'followed 10 redirects without reaching a page')
}

fn test_the_body_methods_send_the_raw_payload_and_its_content_type() {
	c := new(laravel.Options{
		root:   '/nonexistent-laravel-root'
		routes: laravel.Routes{
			api: fn (mut route routing.Router, _ &config.Config) {
				echo := fn (mut r web.Request) web.Response {
					return web.text('${r.method}|${r.header.get(.content_type) or { '' }}|${r.header.get(.accept) or {
						''
					}}|${r.body}')
				}
				route.post('/hook', echo)
				route.put('/hook', echo)
				route.patch('/hook', echo)
				route.delete('/items/1', echo)
			}
		}
	}, Setup{})
	c.post_body('/api/hook', 'text/plain', 'ping'.bytes()).assert_ok().assert_see('POST|text/plain||ping')
	c.put_body('/api/hook', 'application/xml', '<a/>'.bytes()).assert_ok().assert_see_html('PUT|application/xml||<a/>')
	c.patch_body('/api/hook', 'application/json', '[1,2]'.bytes()).assert_ok().assert_see('PATCH|application/json||[1,2]')
	c.delete_json[map[string]string]('/api/items/1', none).assert_ok().assert_see('DELETE||application/json|')
	c.delete_json('/api/items/1', {
		'reason': 'duplicate'
	}).assert_ok().assert_see('DELETE|application/json|application/json|{"reason":"duplicate"}')
}

fn test_with_session_starts_a_session_the_request_reads() {
	c := new(laravel.Options{
		root:   '/nonexistent-laravel-root'
		routes: laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.post('/orders', fn (mut r web.Request) web.Response {
					mut s := r.session()
					coupon := s.get('coupon') or { json2.Any('') }
					s.forget('coupon')
					return web.text('coupon ${coupon.str()}')
				})
			}
		}
	}, Setup{})
	c.with_session({
		'coupon': json2.Any('WELCOME10')
	}).post('/orders', {}).assert_see('coupon WELCOME10').assert_session_missing('coupon')
}

// The Go port's laraveltest session_test.go, tick_test.go and the Queue
// and AssertReported tests.

fn orders_options(change fn (mut cfg config.Config)) laravel.Options {
	return laravel.Options{
		root:      '/nonexistent-laravel-root'
		configure: fn [change] (mut cfg config.Config, mut _ config.Env) {
			if change != unsafe { nil } {
				change(mut cfg)
			}
		}
		routes:    laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.post('/orders', fn (mut r web.Request) web.Response {
					mut s := r.session()
					coupon := s.get('coupon') or { json2.Any('') }
					s.forget('coupon')
					return web.redirect('/orders').with('status', 'Order placed with ${coupon.str()}')
				})
				route.get('/orders', fn (mut _ web.Request) web.Response {
					return web.text('orders')
				})
				route.get('/cart', fn (mut r web.Request) web.Response {
					mut s := r.session()
					items := s.get('cart.items') or { json2.Any(0) }
					coupon := s.get('coupon') or { json2.Any('') }
					return web.text('items=${items.str()} coupon=${coupon.str()}')
				})
				route.post('/login', fn (mut r web.Request) web.Response {
					mut s := r.session()
					s.regenerate()
					return web.no_content()
				})
			}
		}
	}
}

fn test_with_session_starts_a_request_with_session_data() {
	for encrypt in [false, true] {
		c := new(orders_options(fn [encrypt] (mut cfg config.Config) {
			cfg.session.encrypt = encrypt
		}), Setup{})
		c.with_session({
			'coupon':     json2.Any('WELCOME10')
			'cart.items': json2.Any(3)
		}).post('/orders', {}).assert_session_has('status', 'Order placed with WELCOME10').assert_session_missing('coupon')
		c.get('/cart').assert_see('items=3 coupon=')
	}
}

fn test_with_session_keeps_up_when_the_session_is_regenerated() {
	c := new(orders_options(unsafe { nil }), Setup{})
	c.with_session({
		'coupon': json2.Any('WELCOME10')
	})
	c.post('/login', {}).assert_no_content()
	c.get('/cart').assert_see('coupon=WELCOME10')
}

fn test_with_session_uses_the_travelled_clock() {
	c := new(orders_options(unsafe { nil }), Setup{})
	c.travel_to(time.parse('2030-03-04 09:00:00') or { panic(err) })
	c.with_session({
		'coupon':     json2.Any('WELCOME10')
		'cart.items': json2.Any(3)
	})
	c.get('/cart').assert_ok().assert_see('items=3 coupon=WELCOME10')
}

fn test_a_new_browser_has_a_session_of_its_own() {
	first := new(orders_options(unsafe { nil }), Setup{})
	second := first.new_browser()
	first.with_session({
		'coupon':     json2.Any('FIRST')
		'cart.items': json2.Any(1)
	})
	second.with_session({
		'coupon':     json2.Any('SECOND')
		'cart.items': json2.Any(2)
	})
	first.get('/cart').assert_see('items=1 coupon=FIRST')
	second.get('/cart').assert_see('items=2 coupon=SECOND')
}

// NoteForm needs a body.
struct NoteForm {
	body string
}

fn (f &NoteForm) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.body, rule.required))
}

fn test_the_in_assertions_check_the_named_bag() {
	opts := laravel.Options{
		root:   '/nonexistent-laravel-root'
		routes: laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.post('/notes', fn (mut r web.Request) web.Response {
					r.validate_in[NoteForm]('note') or { return web.fail(err) }
					return web.redirect('/')
				})
				route.get('/', fn (mut _ web.Request) web.Response {
					return web.text('home')
				})
			}
		}
	}
	c := new(opts, Setup{})
	c.post('/notes', {
		'body': 'Hello'
	}).assert_valid_in('note').assert_valid()
	c.post('/notes', {}).assert_invalid_in('note', 'body').assert_invalid_message_in('note', 'body',
		'is required').assert_valid('body')

	r, failures := new(opts, Setup{}).recording()
	r.post('/notes', {}).assert_valid_in('note').assert_valid_in('note', 'body').assert_invalid_message('body',
		'is required').assert_invalid_message_in('note', 'body', 'too long')
	mut f := unsafe { failures }
	assert f.all().len == 4, '${f.all()}'
}

fn test_a_ticks_lines_name_the_tick() {
	mut logs := &Kept{}
	logger := log.new(web.log_handler(log.new_text_handler(logs, log.HandlerOptions{})))
	c := new(laravel.Options{
		root:  '/nonexistent-laravel-root'
		ticks: [
			laravel.Tick{
				name:  'flush-view-counts'
				every: time.minute
				run:   fn [logger] (ctx context.Context) ! {
					logger.info(ctx, 'Flushed.')
				}
			},
		]
	}, Setup{})
	c.tick('flush-view-counts')!
	assert logs.text().contains('msg=Flushed. tick=flush-view-counts'), logs.text()
}

// Kept keeps what it's written.
@[heap]
struct Kept {
mut:
	buf []u8
}

fn (mut k Kept) write(buf []u8) !int {
	k.buf << buf
	return buf.len
}

fn (k &Kept) text() string {
	return k.buf.bytestr()
}

// AlertJob posts an alert.
struct AlertJob {
	text string
}

fn (j AlertJob) handle(ctx context.Context) ! {
	httpclient.post(ctx, 'https://hooks.example.com/alerts?text=${j.text}')!
}

fn alerting(queue_name string) &Client {
	return new(laravel.Options{
		root:      '/nonexistent-laravel-root'
		jobs:      [queue.job[AlertJob]()]
		configure: fn (mut cfg config.Config, mut _ config.Env) {
			cfg.queue.default = 'sync'
		}
	}, queue: queue_name)
}

fn test_queue_sends_jobs_to_the_named_connection_in_place_of_sync() {
	c := alerting('')
	mut synced := httpclienttest.new(c.context())
	synced.respond('*', httpclienttest.status(200))
	queue.dispatch(c.context(), AlertJob{'Billing API is down'})!
	synced.assert_sent_count(1)

	d := alerting('discard')
	mut discarded := httpclienttest.new(d.context())
	discarded.respond('*', httpclienttest.status(200))
	queue.dispatch(d.context(), AlertJob{'Billing API is down'})!
	discarded.assert_nothing_sent()
}

fn test_the_client_asserts_what_the_application_reported() {
	c := shop()
	c.post('/checkout', {})
	c.assert_reported(rate_limited)
	laravel.report(c.context(), error('the cache is cold'))
	c.assert_reported(error('the cache is cold'))

	r, failures := new(laravel.Options{
		root: '/nonexistent-laravel-root'
	}, Setup{}).recording()
	r.assert_reported(rate_limited)
	laravel.report(r.context(), error('the cache is cold'))
	r.assert_nothing_reported()
	want_failures(failures, 'the application reported no errors, want MessageError "the provider limited the rate" among them',
		'the application reported MessageError "the cache is cold", want none')
}
