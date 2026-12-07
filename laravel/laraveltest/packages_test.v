// What a provider adds to an application beside its services, as the Go
// port's package_test.go checks it: assets, bare routes, stores, log
// handlers, ticks, and the mistakes that stop the application.
module laraveltest

import context
import os
import sync
import time
import laravel
import laravel.assets
import laravel.cache
import laravel.config
import laravel.feature
import laravel.log
import laravel.mail
import laravel.queue
import laravel.routing
import laravel.session
import laravel.view
import laravel.web

const packages_test_key = 'base64:AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE='

// Inspiration adds a header to each response of the web routes.
struct Inspiration {
	quote string
}

fn (m Inspiration) handle(mut r web.Request, next web.Next) web.Response {
	return next(mut r).with_header('X-Inspiration', m.quote)
}

// quotes is a package as an author would write one: routes, middleware,
// a view and an asset.
fn quotes() laravel.ServiceProvider {
	return laravel.ServiceProvider{
		name:     'quotes'
		register: fn (mut app laravel.Registrar) {
			app.views(fn (mut v view.Config, _ &config.Config) {
				v.namespace('inspire', view.Embedded{
					dir:   'quotes/views'
					files: {
						'quote.html': '<link href="{{ vendor_asset("inspire", "inspire.css") }}"><q>{{ quote }}</q> <a href="{{ route("inspire.page") }}">again</a>'
					}
				})
			})
			app.assets('inspire', {
				'inspire.css': 'q { color: red }'
			})
			app.web_routes(fn (mut route routing.Router, _ &config.Config) {
				route.get('/inspire/page', fn (mut _ web.Request) web.Response {
					return web.view('inspire::quote', {
						'quote': 'Ship it.'
					})
				}).name('inspire.page')
			})
			app.middleware(fn (mut m laravel.Middleware, _ &config.Config) {
				m.web << Inspiration{
					quote: 'Ship it.'
				}
			})
		}
	}
}

fn quotes_client(root string, env map[string]string) &Client {
	mut all := {
		'APP_KEY': packages_test_key
	}
	for k, v in env {
		all[k] = v
	}
	return new(laravel.Options{
		root:      root
		env:       all
		providers: [quotes()]
	}, Setup{})
}

fn stylesheet(page string) string {
	return page.all_after('<link href="').all_before('"')
}

fn test_a_packages_assets_are_served_with_a_hash() {
	c := quotes_client('/nonexistent-laravel-root', {})

	page := c.get('/inspire/page').assert_ok().body()
	hash := page.all_after('/vendor/inspire/inspire.css?id=').all_before('"')
	assert hash.len == 16, 'the page links to the stylesheet with id ${hash}, want a 16-character hash'

	c.get('/vendor/inspire/inspire.css?id=${hash}').assert_ok().assert_see('q { color: red }').assert_header('Cache-Control',
		'public, max-age=31536000, immutable').assert_header('ETag', '"${hash}"').assert_header('Content-Type',
		'text/css; charset=utf-8')
	c.get('/vendor/inspire/inspire.css').assert_ok().assert_header('Cache-Control', 'no-cache')
	c.with_header('If-None-Match', '"${hash}"').get('/vendor/inspire/inspire.css').assert_status(304)
	c.get('/vendor/inspire/missing.css').assert_not_found()
	c.get('/vendor/inspire/../inspire/inspire.css').assert_not_found()
	c.get('/vendor/other/inspire.css').assert_not_found()
}

fn test_the_application_overrides_a_packages_asset() {
	root := os.join_path(os.temp_dir(), 'packages_override_${os.getpid()}')
	defer {
		os.rmdir_all(root) or {}
	}
	own := os.join_path(root, 'public', 'vendor', 'inspire')
	os.mkdir_all(own)!
	os.write_file(os.join_path(own, 'inspire.css'), 'q { color: blue }')!

	c := quotes_client(root, {})
	c.get('/vendor/inspire/inspire.css').assert_ok().assert_see('q { color: blue }')
	page := c.get('/inspire/page').assert_ok().body()
	packaged := quotes_client('/nonexistent-laravel-root', {}).get('/inspire/page').body()
	assert stylesheet(page) != stylesheet(packaged), "the overridden stylesheet's URL is ${stylesheet(page)}, the same as the package's"
}

fn test_a_packages_view_links_its_asset_outside_a_request() {
	c := quotes_client('/nonexistent-laravel-root', {
		'APP_URL': 'https://quotes.example.com'
	})
	html := view.render(c.context(), 'inspire::quote', {
		'quote': 'Ship it.'
	})!
	assert html.contains('<link href="https://quotes.example.com/vendor/inspire/inspire.css?id='), html
	assert assets.url(c.context(), 'inspire', 'inspire.css').starts_with('https://quotes.example.com/vendor/inspire/inspire.css?id=')
	assert assets.url(c.context(), 'inspire', 'missing.css') == 'https://quotes.example.com/vendor/inspire/missing.css'
}

fn test_a_package_adds_bare_routes_without_group_middleware() {
	billing := laravel.ServiceProvider{
		name:     'billing'
		register: fn (mut app laravel.Registrar) {
			app.bare_routes(fn (mut route routing.Router, _ &config.Config) {
				route.post('/webhooks/billing', fn (mut r web.Request) web.Response {
					return web.text('session=${r.has_session()}')
				}).name('billing.webhook')
			})
		}
	}
	c := new(laravel.Options{
		root:      '/nonexistent-laravel-root'
		env:       {
			'APP_KEY': packages_test_key
		}
		providers: [quotes(), billing]
		routes:    laravel.Routes{
			bare: fn (mut route routing.Router, _ &config.Config) {
				route.post('/webhooks/shipping', fn (mut r web.Request) web.Response {
					return web.text('session=${r.has_session()}')
				})
			}
		}
	}, Setup{})

	for path in ['/webhooks/billing', '/webhooks/shipping'] {
		c.with_header('Sec-Fetch-Site', 'cross-site').post(path, {}).assert_ok().assert_see('session=false').assert_header_missing('X-Inspiration')
	}
}

fn package_problem(providers []laravel.ServiceProvider) string {
	laravel.new(laravel.Options{
		root:      '/nonexistent-laravel-root'
		providers: providers
	}) or { return err.msg() }
	return ''
}

fn registers(name string, register fn (mut app laravel.Registrar)) laravel.ServiceProvider {
	return laravel.ServiceProvider{
		name:     name
		register: register
	}
}

fn test_package_mistakes_stop_the_application() {
	cases := {
		'the assets namespace inspire has no files':                       [
			registers('a', fn (mut app laravel.Registrar) {
				app.assets('inspire', {})
			}),
		]
		'the assets namespace "in/spire" isn\'t a name':                    [
			registers('a', fn (mut app laravel.Registrar) {
				app.assets('in/spire', {
					'a.css': ''
				})
			}),
		]
		'the assets namespace inspire is already taken by another package': [
			registers('a', fn (mut app laravel.Registrar) {
				app.assets('inspire', {
					'a.css': ''
				})
			}),
			registers('b', fn (mut app laravel.Registrar) {
				app.assets('inspire', {
					'b.css': ''
				})
			}),
		]
		'the mailer has no name':                                           [
			registers('a', fn (mut app laravel.Registrar) {
				app.mailer('', mail.LogTransport{})
			}),
		]
		'the mailer postmark is already taken by another package':          [
			registers('a', fn (mut app laravel.Registrar) {
				app.mailer('postmark', mail.LogTransport{})
			}),
			registers('b', fn (mut app laravel.Registrar) {
				app.mailer('postmark', mail.LogTransport{})
			}),
		]
		'the queue connection has no name':                                 [
			registers('a', fn (mut app laravel.Registrar) {
				app.queue_connection('', queue.Connection{})
			}),
		]
		'the queue connection cloudflare is already taken by another package': [
			registers('a', fn (mut app laravel.Registrar) {
				app.queue_connection('cloudflare', queue.Connection{})
			}),
			registers('b', fn (mut app laravel.Registrar) {
				app.queue_connection('cloudflare', queue.Connection{})
			}),
		]
		'the cache store name "redis" is Laravel\'s':                        [
			registers('a', fn (mut app laravel.Registrar) {
				app.cache_store('redis', cache.new_memory_store())
			}),
		]
		'the feature store name "memory" is Laravel\'s':                     [
			registers('a', fn (mut app laravel.Registrar) {
				app.feature_store('memory', feature.new_memory_store())
			}),
		]
		'the session store vault is already taken by another package':      [
			registers('a', fn (mut app laravel.Registrar) {
				app.session_store('vault', session.new_memory_store(time.hour))
			}),
			registers('b', fn (mut app laravel.Registrar) {
				app.session_store('vault', session.new_memory_store(time.hour))
			}),
		]
	}
	for want, providers in cases {
		got := package_problem(providers)
		assert got.contains(want), 'got ${got}, want it to contain ${want}'
	}
}

// Recorded is what a log handler saw.
@[heap]
struct Recorded {
mut:
	mu    &sync.Mutex = sync.new_mutex()
	lines []string
}

fn (mut r Recorded) add(line string) {
	r.mu.lock()
	r.lines << line
	r.mu.unlock()
}

fn (mut r Recorded) all() []string {
	r.mu.lock()
	defer {
		r.mu.unlock()
	}
	return r.lines.clone()
}

// RecordHandler records each message under its name, with whether it
// was logged with a request ID, and passes the record on.
struct RecordHandler {
	name     string
	recorded &Recorded = unsafe { nil }
	next     log.Handler
}

fn (h RecordHandler) enabled(_ context.Context, _ log.Level) bool {
	return true
}

fn (h RecordHandler) handle(ctx context.Context, r log.Record) ! {
	mut recorded := unsafe { h.recorded }
	recorded.add('${h.name}: ${r.message} ${log.request_id(ctx) != ''}')
	h.next.handle(ctx, r)!
}

fn (h RecordHandler) with_attrs(attrs []log.Attr) log.Handler {
	return RecordHandler{
		...h
		next: h.next.with_attrs(attrs)
	}
}

fn (h RecordHandler) with_group(name string) log.Handler {
	return RecordHandler{
		...h
		next: h.next.with_group(name)
	}
}

// CountedSessions is a session store that counts its writes.
@[heap]
struct CountedSessions {
mut:
	inner  &session.MemoryStore = session.new_memory_store(time.hour)
	writes int
}

fn (mut s CountedSessions) read(ctx context.Context, id string) !string {
	return s.inner.read(ctx, id)
}

fn (mut s CountedSessions) write(ctx context.Context, id string, payload string, w session.Write) ! {
	s.writes++
	s.inner.write(ctx, id, payload, w)!
}

fn (mut s CountedSessions) destroy(ctx context.Context, id string) ! {
	s.inner.destroy(ctx, id)!
}

fn store_keeper(caches cache.Store, sessions session.Store, features feature.Store, recorded &Recorded) laravel.ServiceProvider {
	return laravel.ServiceProvider{
		name:     'keeper'
		register: fn [caches, sessions, features, recorded] (mut app laravel.Registrar) {
			app.cache_store('vault', caches)
			app.session_store('vault', sessions)
			app.feature_store('vault', features)
			app.log_handler(fn [recorded] (next log.Handler) log.Handler {
				return RecordHandler{
					name:     'package'
					recorded: recorded
					next:     next
				}
			})
		}
	}
}

fn test_a_packages_stores_and_log_handler() {
	caches := cache.new_memory_store()
	mut sessions := &CountedSessions{}
	features := feature.new_memory_store()
	mut recorded := &Recorded{}
	vault_beta := feature.define[feature.Global, bool]('vault-beta', fn (_ context.Context, _ feature.Global) !bool {
		return false
	})
	opts := laravel.Options{
		root:      '/nonexistent-laravel-root'
		env:       {
			'APP_KEY':        packages_test_key
			'CACHE_STORE':    'vault'
			'SESSION_DRIVER': 'vault'
			'FEATURE_STORE':  'vault'
		}
		providers: [
			store_keeper(cache.Store(caches), session.Store(sessions), feature.Store(features),
				recorded),
		]
		features:  [feature.Definition(vault_beta)]
		routes:    laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.get('/visit', fn (mut r web.Request) web.Response {
					mut s := r.session()
					session.put(mut s, 'visited', true)
					return web.text('visited')
				})
			}
		}
	}
	c := new(opts, Setup{})

	c.get('/visit').assert_ok()
	assert sessions.writes > 0, "SESSION_DRIVER=vault didn't write the session to the package's store"
	cache.put(c.context(), 'plan', 'pro', time.minute)!
	feature.activate(c.context(), vault_beta)!

	// Another application on the same stores sees what the first kept.
	again := new(opts, Setup{})
	plan, found := cache.get[string](again.context(), 'plan')!
	assert found && plan == 'pro', "CACHE_STORE=vault didn't keep the value in the package's store"
	assert feature.active(again.context(), vault_beta)!, "FEATURE_STORE=vault didn't keep the flag's value in the package's store"
	assert 'package: GET /visit 200 true' in recorded.all(), "the package's log handler received ${recorded.all()}"
}

fn test_a_misspelled_package_store_names_the_packages_stores() {
	recorded := &Recorded{}
	for setting in ['CACHE_STORE', 'SESSION_DRIVER', 'FEATURE_STORE'] {
		got := startup_failure(laravel.Options{
			root:      '/nonexistent-laravel-root'
			env:       {
				setting: 'vaults'
			}
			providers: [
				store_keeper(cache.Store(cache.new_memory_store()), session.Store(&CountedSessions{}),
					feature.Store(feature.new_memory_store()), recorded),
			]
		})
		assert got.contains('${setting} is set to "vaults"') && got.contains(', or vault, '), '${setting}: ${got}'
	}
}

fn startup_failure(opts laravel.Options) string {
	laravel.new(opts) or { return err.msg() }
	return ''
}

fn test_the_applications_log_handler_receives_records_before_the_packages() {
	mut recorded := &Recorded{}
	ordered := laravel.ServiceProvider{
		name:     'ordered'
		register: fn [recorded] (mut app laravel.Registrar) {
			app.log_handler(fn [recorded] (next log.Handler) log.Handler {
				return RecordHandler{
					name:     'package'
					recorded: recorded
					next:     next
				}
			})
		}
	}
	c := new(laravel.Options{
		root:        '/nonexistent-laravel-root'
		env:         {
			'TRACKER_NAME': 'tracker'
		}
		providers:   [ordered]
		log_handler: fn [recorded] (next log.Handler, env &config.Env) log.Handler {
			return RecordHandler{
				name:     env.string('TRACKER_NAME', '')
				recorded: recorded
				next:     next
			}
		}
		routes:      laravel.Routes{
			api: fn (mut route routing.Router, _ &config.Config) {
				route.get('/ping', fn (mut _ web.Request) web.Response {
					return web.text('pong')
				})
			}
		}
	}, Setup{})

	c.get('/api/ping').assert_ok()
	assert recorded.all() == ['tracker: GET /api/ping 200 true', 'package: GET /api/ping 200 true']
}

fn test_a_packages_ticks_join_the_applications() {
	tick := fn (name string) laravel.Tick {
		return laravel.Tick{
			name:  name
			every: time.minute
			run:   fn (_ context.Context) ! {}
		}
	}
	flags := laravel.ServiceProvider{
		name:     'flags'
		register: fn [tick] (mut app laravel.Registrar) {
			app.ticks(tick('flags:refresh'))
		}
	}
	application := laravel.new(laravel.Options{
		root:      '/nonexistent-laravel-root'
		providers: [flags]
		ticks:     [tick('metrics:flush')]
	})!
	assert application.ticks.map(it.name) == ['flags:refresh', 'metrics:flush']

	got := startup_failure(laravel.Options{
		root:      '/nonexistent-laravel-root'
		providers: [flags]
		ticks:     [tick('flags:refresh')]
	})
	assert got.contains('flags:refresh'), got
}

fn test_nil_package_callbacks_are_ignored() {
	laravel.new(laravel.Options{
		root:      '/nonexistent-laravel-root'
		providers: [
			registers('nil', fn (mut app laravel.Registrar) {
				app.web_routes(unsafe { nil })
				app.api_routes(unsafe { nil })
				app.bare_routes(unsafe { nil })
				app.channels(unsafe { nil })
				app.middleware(unsafe { nil })
				app.log_handler(unsafe { nil })
				app.views(unsafe { nil })
				app.schedule(unsafe { nil })
			}),
		]
	})!
}

// A package's asset answers range requests, as Go's http.ServeContent
// does.
fn test_a_packages_asset_answers_a_range() {
	c := quotes_client('/nonexistent-laravel-root', {})
	c.with_header('Range', 'bytes=2-6').get('/vendor/inspire/inspire.css').assert_status(206).assert_see('{ col').assert_header('Content-Range',
		'bytes 2-6/16').assert_header('Accept-Ranges', 'bytes')
	c.with_header('Range', 'bytes=40-').get('/vendor/inspire/inspire.css').assert_status(416)
}
