// Request and response helpers, from the Go port's web/web_test.go and
// web/response_test.go: content negotiation, URLs with changed queries,
// redirects with a query or fragment, JSON bodies and peeking.
module laraveltest

import laravel
import laravel.config
import laravel.cookie
import laravel.routing
import laravel.urls
import laravel.web

// helpers_client serves routes in the web group, or in the api group,
// which sets no cookies of its own and answers errors as JSON.
fn helpers_client(routes fn (mut route routing.Router, cfg &config.Config), api bool) &Client {
	return new(laravel.Options{
		env:    {
			'APP_DEBUG': 'false'
		}
		routes: if api {
			laravel.Routes{
				api_prefix: '/'
				api:        routes
			}
		} else {
			laravel.Routes{
				web: routes
			}
		}
	}, Setup{})
}

// TestContentNegotiation.
fn test_content_negotiation() {
	c := helpers_client(fn (mut route routing.Router, _ &config.Config) {
		route.get('/', fn (mut r web.Request) web.Response {
			return web.text('expects=${r.expects_json()} wants=${r.wants_json()} prefers=${r.prefers('text/html',
				'application/json')} accepts=${r.accepts('application/json')}')
		})
	}, false)
	for accept, want in {
		'':                                    'expects=false wants=false prefers=text/html accepts=true'
		'text/html, application/json;q=0.9':   'expects=false wants=false prefers=text/html accepts=true'
		'application/json;q=0.9, text/html':   'expects=false wants=false prefers=text/html accepts=true'
		'application/vnd.api+json, text/html': 'expects=true wants=true prefers=application/json accepts=false'
		'application/json':                    'expects=true wants=true prefers=application/json accepts=true'
		'image/png':                           'expects=false wants=false prefers= accepts=false'
	} {
		got := if accept == '' {
			c.get('/').body()
		} else {
			c.with_header('Accept', accept).get('/').body()
		}
		assert got == want, 'Accept ${accept}'
	}
	// A script that accepts anything gets JSON.
	c.with_header('X-Requested-With', 'XMLHttpRequest').with_header('Accept', '*/*').get('/').assert_see('expects=true wants=false')
}

// TestResponses: the parts V has, as a V handler can't return nil or a
// value JSON can't encode.
fn test_responses() {
	c := helpers_client(fn (mut route routing.Router, _ &config.Config) {
		route.get('/', fn (mut r web.Request) web.Response {
			return web.html('<h1>Home</h1>')
		})
		route.get('/created', fn (mut r web.Request) web.Response {
			return web.created({
				'id': 7
			}).with_header('X-Kind', 'user')
		})
		route.get('/nothing', fn (mut r web.Request) web.Response {
			return web.no_content()
		})
		route.get('/redirect', fn (mut r web.Request) web.Response {
			return web.redirect('/login').with_status(303).with_fragment('#form')
		})
		route.get('/back', fn (mut r web.Request) web.Response {
			return web.back().with_cookie(cookie.Cookie{
				name:  'seen'
				value: 'yes'
			})
		})
		route.get('/split', fn (mut r web.Request) web.Response {
			return web.redirect('/a\r\nSet-Cookie: x=y')
		})
	}, true).without_redirects()

	c.get('/').assert_ok().assert_header('Content-Type', 'text/html; charset=utf-8').assert_header('Content-Length',
		'13').assert_see('<h1>Home</h1>')
	c.head('/').assert_ok().assert_header('Content-Length', '13')
	c.get('/created').assert_created().assert_header('Content-Type', 'application/json').assert_header('X-Kind',
		'user').assert_exact_json({
		'id': 7
	})
	c.get('/nothing').assert_no_content().assert_header_missing('Content-Length')
	c.get('/redirect').assert_status(303).assert_redirect('/login#form')
	c.get('/back').assert_redirect('/').assert_header('Location', 'http://localhost/').assert_cookie('seen',
		'yes')
	c.with_header('Referer', 'http://localhost/posts?page=2').get('/back').assert_redirect('/posts?page=2')
	c.get('/split').assert_status(500).assert_header_missing('Location').assert_header_missing('Set-Cookie')
	assert c.head('/').body() == ''
}

// TestRequestURLHelpers and TestChangingTheQueryReplacesAParametersBracketedFields.
fn test_request_url_helpers() {
	c := helpers_client(fn (mut route routing.Router, _ &config.Config) {
		route.get('/', fn (mut r web.Request) web.Response {
			return web.json({
				'secure':  (r.scheme == 'https').str()
				'is':      r.path_is('/').str()
				'full':    r.full_url()
				'without': r.full_url_without_query('q')
				'host':    r.hostname()
			})
		})
		route.get('/posts', fn (mut r web.Request) web.Response {
			return web.json({
				'with':    r.full_url_with_query({
					'tags': ['rust']
				})
				'without': r.full_url_without_query('tags', 'page')
			})
		})
	}, false)
	c.get('http://example.com/?q=shoes').assert_exact_json({
		'secure':  'false'
		'is':      'true'
		'full':    'http://example.com/?q=shoes'
		'without': 'http://example.com/'
		'host':    'example.com'
	})
	c.get('http://example.com:8000/posts?page=2&tags[]=go&tags[]=php&tagline=new').assert_exact_json({
		'with':    'http://example.com:8000/posts?page=2&tagline=new&tags=rust'
		'without': 'http://example.com:8000/posts?tagline=new'
	})
	c.get('http://[::1]:8000/').assert_json_path('host', '::1')
}

// TestRedirectWithQueryAndFragment.
fn test_redirect_with_query_and_fragment() {
	c := helpers_client(fn (mut route routing.Router, _ &config.Config) {
		route.get('/query', fn (mut r web.Request) web.Response {
			return web.redirect('/posts/42').with_query({
				'tab':  ['comments']
				'sort': ['newest']
			})
		})
		route.get('/existing', fn (mut r web.Request) web.Response {
			return web.redirect('/posts/42?draft=1').with_query({
				'tab': ['comments']
			})
		})
		route.get('/before-fragment', fn (mut r web.Request) web.Response {
			return web.redirect('/posts/42').with_query({
				'tab': ['comments']
			}).with_fragment('reply')
		})
		route.get('/after-fragment', fn (mut r web.Request) web.Response {
			return web.redirect('/posts/42#reply').with_query({
				'tab': ['comments']
			})
		})
		route.get('/empty', fn (mut r web.Request) web.Response {
			return web.redirect('/posts/42').with_query(map[string][]string{})
		})
	}, false).without_redirects()

	c.get('/query').assert_redirect('/posts/42?sort=newest&tab=comments')
	c.get('/existing').assert_redirect('/posts/42?draft=1&tab=comments')
	c.get('/before-fragment').assert_redirect('/posts/42?tab=comments#reply')
	c.get('/after-fragment').assert_redirect('/posts/42?tab=comments#reply')
	c.get('/empty').assert_redirect('/posts/42')
}

// TestRequestJSONDecodesAndPreservesBody and TestRequestPeekBody: a V
// request holds its body, so peeking reads it without changing it.
fn test_request_json_decodes_and_preserves_the_body() {
	c := helpers_client(fn (mut route routing.Router, _ &config.Config) {
		route.post('/', fn (mut r web.Request) web.Response {
			items := r.json[[]string]() or { return web.fail(err) }
			return web.text('${items.len}:${r.body}')
		})
		route.get('/', fn (mut r web.Request) web.Response {
			items := r.json[[]string]() or { return web.fail(err) }
			return web.text('${items.len}')
		})
		route.post('/peek', fn (mut r web.Request) web.Response {
			first := r.peek_body(4)
			second := r.peek_body(8)
			third := r.peek_body(2)
			return web.text('${first.bytestr()} ${second.bytestr()} ${third.bytestr()} ${r.peek_body(64).bytestr()} ${r.body}')
		})
	}, true)
	c.post_body('/', 'application/json', '["a","b"]'.bytes()).assert_ok().assert_see('2:["a","b"]')
	c.post_body('/', 'application/json', '{bad'.bytes()).assert_status(400)
	c.get('/').assert_status(400)
	c.post_body('/peek', 'text/plain', 'abcdefghij'.bytes()).assert_see('abcd abcdefgh ab abcdefghij abcdefghij')
}

// A signed URL verifies, and a changed one doesn't.
fn test_a_request_checks_its_signature() {
	c := new(laravel.Options{
		env:    {
			'APP_KEY': 'base64:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA='
		}
		routes: laravel.Routes{
			api_prefix: '/'
			api:        fn (mut route routing.Router, _ &config.Config) {
				route.get('/unsubscribe/{user}', fn (mut r web.Request) web.Response {
					return web.text(r.has_valid_signature().str())
				}).name('unsubscribe')
			}
		}
	}, Setup{})
	signed := urls.signed_route(c.context(), 'unsubscribe', {
		'user': '7'
	}) or { panic(err) }
	c.get(signed).assert_see('true')
	c.get(signed.replace('/7?', '/8?')).assert_see('false')
	c.get('/unsubscribe/7').assert_see('false')
}
