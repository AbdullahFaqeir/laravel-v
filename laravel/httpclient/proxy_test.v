// The proxy tests of golang.org/x/net/http/httpproxy.
module httpclient

import os

struct ProxyCase {
	http_proxy  string
	https_proxy string
	no_proxy    string
	cgi         bool
	req         string
	want        string
	err         string
}

fn test_proxy_for_url() {
	for c in [
		ProxyCase{
			http_proxy: '127.0.0.1:8080'
			want:       'http://127.0.0.1:8080'
		},
		ProxyCase{
			http_proxy: 'cache.corp.example.com:1234'
			want:       'http://cache.corp.example.com:1234'
		},
		ProxyCase{
			http_proxy: 'cache.corp.example.com'
			want:       'http://cache.corp.example.com'
		},
		ProxyCase{
			http_proxy: 'localhost'
			want:       'http://localhost'
		},
		ProxyCase{
			http_proxy: 'https://cache.corp.example.com'
			want:       'https://cache.corp.example.com'
		},
		ProxyCase{
			http_proxy: 'http://127.0.0.1:8080'
			want:       'http://127.0.0.1:8080'
		},
		ProxyCase{
			http_proxy: 'https://127.0.0.1:8080'
			want:       'https://127.0.0.1:8080'
		},
		ProxyCase{
			http_proxy: 'socks5://127.0.0.1'
			want:       'socks5://127.0.0.1'
		},
		ProxyCase{
			http_proxy: 'foo://host'
			want:       'foo://host'
		},
		ProxyCase{
			http_proxy:  'http.proxy.tld'
			https_proxy: 'secure.proxy.tld'
			req:         'http://insecure.tld/'
			want:        'http://http.proxy.tld'
		},
		ProxyCase{
			http_proxy:  'http.proxy.tld'
			https_proxy: 'secure.proxy.tld'
			req:         'https://secure.tld/'
			want:        'http://secure.proxy.tld'
		},
		ProxyCase{
			http_proxy:  'http.proxy.tld'
			https_proxy: 'https://secure.proxy.tld'
			req:         'https://secure.tld/'
			want:        'https://secure.proxy.tld'
		},
		ProxyCase{
			http_proxy: 'http.proxy.tld'
			req:        'https://secure.tld/'
		},
		ProxyCase{
			http_proxy: 'http.proxy.tld'
			req:        'ftp://insecure.tld/'
		},
		ProxyCase{
			http_proxy: 'http://10.1.2.3:8080'
			cgi:        true
			err:        'refusing to use HTTP_PROXY value in CGI environment; see golang.org/s/cgihttpproxy'
		},
		ProxyCase{
			https_proxy: 'https://secure.proxy.tld'
			cgi:         true
			req:         'https://secure.tld/'
			want:        'https://secure.proxy.tld'
		},
		ProxyCase{},
		ProxyCase{
			no_proxy:   'example.com'
			http_proxy: 'proxy'
			req:        'http://example.com/'
		},
		ProxyCase{
			no_proxy:   '.example.com'
			http_proxy: 'proxy'
			req:        'http://example.com/'
			want:       'http://proxy'
		},
		ProxyCase{
			no_proxy:   'ample.com'
			http_proxy: 'proxy'
			req:        'http://example.com/'
			want:       'http://proxy'
		},
		ProxyCase{
			no_proxy:   'example.com'
			http_proxy: 'proxy'
			req:        'http://foo.example.com/'
		},
		ProxyCase{
			no_proxy:   '.foo.com'
			http_proxy: 'proxy'
			req:        'http://example.com/'
			want:       'http://proxy'
		},
		ProxyCase{
			no_proxy:   '.示例.com'
			http_proxy: 'proxy'
			req:        'http://www.示例.com'
		},
		ProxyCase{
			no_proxy:   'xn--fsq092h.com'
			http_proxy: 'proxy'
			req:        'http://www.示例.com'
		},
		ProxyCase{
			no_proxy:   '示例.com'
			http_proxy: 'proxy'
			req:        'http://www.xn--fsq092h.com'
		},
		ProxyCase{
			no_proxy:   'example.com'
			http_proxy: 'proxy'
			req:        'http://[1000::%25.example.com]:123'
			want:       'http://proxy'
		},
	] {
		cfg := ProxyConfig{
			http_proxy:  c.http_proxy
			https_proxy: c.https_proxy
			no_proxy:    c.no_proxy
			cgi:         c.cgi
		}
		req := if c.req == '' { 'http://example.com' } else { c.req }
		got := cfg.proxies().proxy_for(req) or {
			assert err.msg() == c.err, '${c}'
			continue
		}
		assert c.err == '', '${c}'
		assert got == c.want, '${c}'
	}
}

fn test_from_environment() {
	for name in ['HTTP_PROXY', 'HTTPS_PROXY', 'NO_PROXY', 'http_proxy', 'https_proxy', 'no_proxy',
		'REQUEST_METHOD'] {
		os.unsetenv(name)
	}
	os.setenv('HTTP_PROXY', 'httpproxyupper', true)
	os.setenv('HTTPS_PROXY', 'httpsproxy', true)
	os.setenv('NO_PROXY', 'noproxy', true)
	assert proxy_config_from_environment() == ProxyConfig{'httpproxyupper', 'httpsproxy', 'noproxy', false}
	os.setenv('http_proxy', 'httpproxylower', true)
	os.setenv('REQUEST_METHOD', 'PUT', true)
	assert proxy_config_from_environment() == ProxyConfig{'httpproxylower', 'httpsproxy', 'noproxy', true}
	for name in ['HTTP_PROXY', 'HTTPS_PROXY', 'NO_PROXY', 'http_proxy', 'REQUEST_METHOD'] {
		os.unsetenv(name)
	}
}

const use_proxy_hosts = {
	'localhost':                   false
	'127.0.0.1':                   false
	'127.0.0.2':                   false
	'[::1]':                       false
	'[::2]':                       true
	'192.168.1.1':                 false
	'192.168.1.2':                 true
	'192.168.1.3':                 false
	'192.168.1.4':                 true
	'10.0.0.2':                    false
	'[2001:db8::52:0:1]':          false
	'[2001:db8::52:0:2]':          true
	'[2001:db8::52:0:3]':          false
	'[2002:db8:a::123]':           false
	'[fe80::424b:c8be:1643:a1b6]': true
	'barbaz.net':                  true
	'www.barbaz.net':              false
	'foobar.com':                  false
	'www.foobar.com':              false
	'foofoobar.com':               true
	'baz.com':                     true
	'localhost.net':               true
	'local.localhost':             true
	'barbarbaz.net':               true
	'wildcard.io':                 true
	'nested.wildcard.io':          false
	'awildcard.io':                true
}

fn test_use_proxy() {
	p := ProxyConfig{
		no_proxy: 'foobar.com, .barbaz.net, *.wildcard.io, 192.168.1.1, 192.168.1.2:81, 192.168.1.3:80, 10.0.0.0/30, 2001:db8::52:0:1, [2001:db8::52:0:2]:443, [2001:db8::52:0:3]:80, 2002:db8:a::45/64'
	}.proxies()
	for host, want in use_proxy_hosts {
		assert p.use_proxy(host + ':80') == want, host
	}
	assert ProxyConfig{
		no_proxy: ':1'
	}.proxies().use_proxy('example.com:80')
	all := ProxyConfig{
		no_proxy: '*'
	}.proxies()
	for host, _ in use_proxy_hosts {
		assert !all.use_proxy(host + ':80'), host
	}
}
