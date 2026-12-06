// Trusted proxies and Laravel Cloud, as the Go port's tests of
// web.Proxies, Middleware.Proxies and a misleading Host check them.
module laraveltest

import laravel
import laravel.config
import laravel.routing
import laravel.web

fn describing(proxies []string, env map[string]string) &Client {
	return new(laravel.Options{
		root:       '/nonexistent-laravel-root'
		env:        env
		middleware: fn [proxies] (mut m laravel.Middleware, _ &config.Config) {
			if proxies.len > 0 {
				m.proxies = proxies.clone()
			}
		}
		routes:     laravel.Routes{
			api: fn (mut route routing.Router, _ &config.Config) {
				route.get('/describe', fn (mut r web.Request) web.Response {
					return web.text('${r.ip} ${r.root()} "${r.header_value('X-Forwarded-For')}"')
				})
			}
		}
	}, Setup{})
}

fn forwarded(c &Client) TestResponse {
	return c.request('GET', 'http://internal.test/api/describe',
		ip:      '10.0.0.5'
		headers: {
			'X-Forwarded-For':   '203.0.113.9, 198.51.100.7, 10.0.0.2'
			'X-Forwarded-Proto': 'https, http'
			'X-Forwarded-Host':  'shop.example.com'
		}
	)
}

fn test_forwarded_headers_count_only_from_trusted_proxies() {
	forwarded(describing([], {})).assert_see('10.0.0.5 http://internal.test ""')

	// The visitor is the last address that isn't one of our proxies, since
	// anything to its left is the visitor's own claim.
	forwarded(describing(['10.0.0.0/8'], {})).assert_see('198.51.100.7 https://shop.example.com "203.0.113.9, 198.51.100.7, 10.0.0.2"')

	// "*" trusts only the calling proxy, so the visitor can't pick its
	// address by sending X-Forwarded-For itself.
	describing(['*'], {}).request('GET', '/api/describe',
		ip:      '10.0.0.5'
		headers: {
			'X-Forwarded-For': '198.51.100.9, 203.0.113.7, 10.0.0.5'
		}
	).assert_see('203.0.113.7 ')

	// An IPv4 address mapped into IPv6 is the IPv4 address.
	describing(['10.0.0.0/8'], {}).request('GET', '/api/describe', ip: '::ffff:10.0.0.5').assert_see('10.0.0.5 ')

	if _ := web.parse_proxies('10.0.0.0/8', 'not-an-address') {
		assert false, 'parse_proxies accepted not-an-address'
	}
}

fn test_a_host_that_could_mislead_url_generation_is_replaced() {
	c := describing([], {})
	for host, want in {
		'example.com:8080':      'http://example.com:8080'
		'[::1]:8000':            'http://[::1]:8000'
		'example.com:@evil.com': 'http://localhost'
		'example.com:123456':    'http://localhost'
		'exa mple.com':          'http://localhost'
	} {
		got := c.request('GET', '/api/describe', headers: {
			'Host': host
		}).body().all_after(' ').all_before(' ')
		assert got == want, 'host ${host} gives the root ${got}, want ${want}'
	}
}

fn test_proxies_are_trusted_only_when_listed() {
	// A request without a Host starts its URLs at APP_URL, so these name
	// one.
	untrusted := describing([], {}).with_header('Host', 'example.com').with_header('X-Forwarded-Proto',
		'https')
	untrusted.get('/api/describe').assert_see('http://')

	trusted := describing(['*'], {}).with_header('Host', 'example.com').with_header('X-Forwarded-Proto',
		'https')
	trusted.get('/api/describe').assert_see('https://')

	on_cloud := describing([], {
		'LARAVEL_CLOUD': '1'
	}).with_header('Host', 'example.com').with_header('X-Forwarded-Proto', 'https')
	on_cloud.get('/api/describe').assert_see('https://')
}

fn test_a_proxy_that_isnt_an_address_stops_the_application() {
	laravel.new(laravel.Options{
		root:       '/nonexistent-laravel-root'
		middleware: fn (mut m laravel.Middleware, _ &config.Config) {
			m.proxies = ['load-balancer']
		}
	}) or {
		assert err.msg().contains('"load-balancer" isn\'t an IP address or network')
		return
	}
	assert false, 'the application started'
}
