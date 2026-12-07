// Inertia, as the Go port's inertia_test.go checks it. The test of the
// errors' respond hook waits for that hook.
module laraveltest

import context
import os
import sync
import time
import net.http
import laravel
import laravel.broadcast
import laravel.config
import laravel.inertia
import laravel.log
import laravel.pagination
import laravel.routing
import laravel.session
import laravel.validation
import laravel.validation.rule
import laravel.web

const inertia_views = {
	'app.html':       '<head>{{ inertia_head }}</head><body>{{ inertia }}</body>'
	'themed.html':    '<html class="{{ theme | default("") }}"><head>{{ inertia_head }}</head><body>{{ inertia }}</body></html>'
	'described.html': '<head>{{ inertia_head }}</head><body><p>{{ page.component }} at {{ page.url }}, version {{ page.version }}, for {% if page.props.user %}{{ page.props.user.name }}{% endif %}, rendered on the server: {{ ssr }}</p>{{ inertia }}</body>'
}

struct InertiaOptions {
	middleware inertia.Middleware
	routes     fn (mut route routing.Router, cfg &config.Config) @[required]
	env        map[string]string
	views      bool = true
	logger     &log.Logger = unsafe { nil }
	errors     web.Errors
}

// Logs collects what an application logs.
struct Logs {
mut:
	text string
}

fn (mut l Logs) write(buf []u8) !int {
	l.text += buf.bytestr()
	return buf.len
}

fn inertia_root(name string) string {
	root := os.join_path(os.temp_dir(), 'inertia_${name}_${os.getpid()}')
	os.rmdir_all(root) or {}
	for path, text in inertia_views {
		full := os.join_path(root, 'resources', 'views', path)
		os.mkdir_all(os.dir(full)) or { panic(err) }
		os.write_file(full, text) or { panic(err) }
	}
	return root
}

fn inertia_app(name string, o InertiaOptions) &Client {
	mut m := o.middleware
	if isnil(m.version) {
		m = inertia.Middleware{
			...m
			version: fn (_ &web.Request) string {
				return 'v1'
			}
		}
	}
	mut env := {
		'APP_NAME':  'Laravel'
		'APP_DEBUG': 'true'
		'APP_KEY':   'base64:AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE='
	}
	for k, v in o.env {
		env[k] = v
	}
	middleware := m
	return new(laravel.Options{
		root:       if o.views { inertia_root(name) } else { os.join_path(os.temp_dir(), 'inertia_none_${os.getpid()}') }
		env:        env
		logger:     o.logger
		errors:     o.errors
		middleware: fn [middleware] (mut m laravel.Middleware, _ &config.Config) {
			m.web << middleware
		}
		routes:     laravel.Routes{
			web: o.routes
		}
	}, Setup{})
}

// visit returns a client that makes Inertia visits with the current asset
// version.
fn visit(c &Client) &Client {
	return c.with_header('X-Inertia', 'true').with_header('X-Inertia-Version', 'v1').with_header('X-Requested-With',
		'XMLHttpRequest').with_header('Accept', 'text/html, application/xhtml+xml')
}

fn test_a_full_visit_renders_the_page_into_the_root_view() {
	c := inertia_app('full', InertiaOptions{
		middleware: inertia.Middleware{
			share: fn (mut r web.Request) !inertia.Props {
				return inertia.props({
					'app.name': 'Laravel'
				})
			}
		}
		routes:     fn (mut route routing.Router, _ &config.Config) {
			route.get('/users/{user}', fn (mut r web.Request) web.Response {
				return inertia.render('Users/Show', {
					'user': inertia.Value(inertia.props({
						'name': '</script><b>Taylor</b>'
					}))
				})
			})
		}
	})

	res := c.get('/users/1?tab=posts').assert_ok()
		.assert_header('Content-Type', 'text/html; charset=utf-8')
		.assert_header('Vary', 'X-Inertia')
		.assert_see('<head><title data-inertia="title">Laravel</title></head>')
		.assert_see('<script data-page="app" type="application/json">{"component":"Users/Show","props":{"app":{"name":"Laravel"},"errors":{},"head":["\\u003ctitle data-inertia=\\"title\\"\\u003eLaravel\\u003c/title\\u003e"],"user":{"name":"\\u003c/script\\u003e\\u003cb\\u003eTaylor\\u003c/b\\u003e"}},"url":"/users/1?tab=posts","version":"v1","sharedProps":["app","errors","head"]}</script><div id="app"></div>')
		.assert_inertia('Users/Show')
		.assert_prop('user.name', '</script><b>Taylor</b>')
	assert !res.body().contains('clearHistory') && !res.body().contains('encryptHistory')
}

fn test_a_pages_nested_props_join_the_shared_ones() {
	c := inertia_app('nested', InertiaOptions{
		middleware: inertia.Middleware{
			share: fn (mut r web.Request) !inertia.Props {
				return inertia.props({
					'auth.user': 'Taylor'
					'app':       inertia.props({
						'name': 'Laravel'
					})
				})
			}
		}
		routes:     fn (mut route routing.Router, _ &config.Config) {
			route.get('/posts', fn (mut r web.Request) web.Response {
				return inertia.render('Posts/Index', inertia.props({
					'auth.can':   ['create']
					'app.locale': 'en'
				}))
			})
		}
	})

	visit(c).get('/posts').assert_ok()
		.assert_prop('auth', {
			'user': inertia.Value('Taylor')
			'can':  ['create']
		})
		.assert_prop('app', {
			'name':   'Laravel'
			'locale': 'en'
		})
		.assert_json_path('sharedProps', ['app', 'auth', 'errors', 'head'])
}

struct Counter {
mut:
	mu    sync.Mutex
	count int
}

fn (mut c Counter) add() {
	c.mu.lock()
	c.count++
	c.mu.unlock()
}

fn (mut c Counter) swap() int {
	c.mu.lock()
	defer {
		c.mu.unlock()
	}
	n := c.count
	c.count = 0
	return n
}

fn test_a_nested_prop_joins_a_shared_func() {
	mut runs := &Counter{}
	c := inertia_app('shared_func', InertiaOptions{
		middleware: inertia.Middleware{
			share: fn [mut runs] (mut r web.Request) !inertia.Props {
				return inertia.props({
					'auth': inertia.Func(fn [mut runs] (_ context.Context) !inertia.Value {
						runs.add()
						return inertia.props({
							'user': 'Taylor'
						})
					})
				})
			}
		}
		routes:     fn (mut route routing.Router, _ &config.Config) {
			route.get('/posts', fn (mut r web.Request) web.Response {
				return inertia.render('Posts/Index', inertia.props({
					'auth.can': ['create']
					'posts':    [1]
				}))
			})
		}
	})

	page := c.get('/posts').assert_ok().assert_prop('auth', {
		'user': inertia.Value('Taylor')
		'can':  ['create']
	})
	page.reload_only('posts').assert_prop_missing('auth')
	assert runs.swap() == 1
}

fn test_a_nested_prop_joins_a_shared_prop() {
	mut runs := &Counter{}
	c := inertia_app('shared_prop', InertiaOptions{
		middleware: inertia.Middleware{
			share: fn [mut runs] (mut r web.Request) !inertia.Props {
				return inertia.props({
					'auth': inertia.lazy(fn [mut runs] (_ context.Context) !map[string]string {
						runs.add()
						return {
							'user': 'Taylor'
						}
					})
					'app':  inertia.always(inertia.props({
						'name': 'Laravel'
					}))
				})
			}
		}
		routes:     fn (mut route routing.Router, _ &config.Config) {
			route.get('/posts', fn (mut r web.Request) web.Response {
				return inertia.render('Posts/Index', inertia.props({
					'auth.can':   ['create']
					'app.locale': 'en'
					'posts':      [1]
				}))
			})
		}
	})

	page := c.get('/posts').assert_ok()
		.assert_prop('auth', {
			'user': inertia.Value('Taylor')
			'can':  ['create']
		})
		.assert_prop('app', {
			'name':   'Laravel'
			'locale': 'en'
		})
	page.reload_only('posts').assert_prop_missing('auth').assert_prop('app', {
		'name':   'Laravel'
		'locale': 'en'
	})
	assert runs.swap() == 1
}

fn test_an_inertia_visit_receives_the_page_as_json() {
	c := inertia_app('json', InertiaOptions{
		routes: fn (mut route routing.Router, _ &config.Config) {
			route.inertia('/about', 'About')
		}
	})

	res := visit(c).get('/about').assert_ok()
		.assert_header('Content-Type', 'application/json')
		.assert_header('X-Inertia', 'true')
		.assert_header('Vary', 'X-Inertia')
	assert res.body() == '{"component":"About","props":{"errors":{},"head":["\\u003ctitle data-inertia=\\"title\\"\\u003eLaravel\\u003c/title\\u003e"]},"url":"/about","version":"v1","sharedProps":["errors","head"]}'
}

fn test_flash_data_lasts_until_a_page_shows_it() {
	mut renders := &Counter{}
	c := inertia_app('flash', InertiaOptions{
		routes: fn [mut renders] (mut route routing.Router, _ &config.Config) {
			route.post('/posts', fn (mut r web.Request) web.Response {
				inertia.flash(mut r, 'message', 'Saved')
				return web.redirect('/posts')
			})
			route.get('/posts', fn [mut renders] (mut r web.Request) web.Response {
				renders.add()
				return inertia.render('Posts/Index')
			})
			route.get('/articles', fn (mut r web.Request) web.Response {
				return web.redirect('/posts')
			})
		}
	}).without_redirects()

	c.post('/posts', {}).assert_redirect('/posts')

	c.with_header('X-Inertia', 'true').with_header('X-Inertia-Version', 'v0').get('/posts?page=2')
		.assert_status(409)
		.assert_header('X-Inertia-Location', 'http://localhost/posts?page=2')
		.assert_header('X-Inertia-Version', 'v1')
	assert renders.swap() == 0
	c.get('/articles').assert_redirect('/posts')

	c.get('/posts').assert_ok().assert_flash('message', 'Saved')
	assert c.get('/posts').assert_ok().body().contains('"flash"') == false
}

fn test_inertia_visits_redirect_as_the_client_needs() {
	c := inertia_app('redirects', InertiaOptions{
		routes: fn (mut route routing.Router, _ &config.Config) {
			route.put('/posts/1', fn (mut r web.Request) web.Response {
				return web.redirect('/posts')
			})
			route.post('/posts', fn (mut r web.Request) web.Response {
				return web.redirect('/posts')
			})
			route.post('/posts/1/comments', fn (mut r web.Request) web.Response {
				return web.redirect('/posts/1#comments')
			})
			route.get('/billing', fn (mut r web.Request) web.Response {
				return inertia.location('https://billing.example.com/portal')
			})
		}
	}).without_redirects()
	inertia_client := visit(c)

	inertia_client.put('/posts/1', {}).assert_status(303).assert_header('Location', '/posts')
	inertia_client.post('/posts', {}).assert_status(302)
	c.put('/posts/1', {}).assert_status(302)

	res := inertia_client.post('/posts/1/comments', {}).assert_status(409).assert_header('X-Inertia-Redirect',
		'/posts/1#comments')
	assert res.header('Location') == ''
	inertia_client.with_header('Purpose', 'prefetch').post('/posts/1/comments', {}).assert_status(302)

	inertia_client.get('/billing').assert_status(409).assert_header('X-Inertia-Location', 'https://billing.example.com/portal')
	c.get('/billing').assert_redirect('https://billing.example.com/portal')
}

fn test_a_partial_reload_resolves_only_the_props_it_asks_for() {
	mut queries := &Counter{}
	c := inertia_app('partial', InertiaOptions{
		routes: fn [mut queries] (mut route routing.Router, _ &config.Config) {
			route.get('/users', fn [mut queries] (mut r web.Request) web.Response {
				return inertia.render('Users/Index', inertia.props({
					'users':   inertia.lazy(fn [mut queries] (_ context.Context) ![]string {
						queries.add()
						return ['Taylor']
					})
					'filters': inertia.props({
						'role': 'admin'
						'sort': 'name'
					})
					'auth':    inertia.always('taylor')
					'stats':   inertia.optional(fn [mut queries] (_ context.Context) !int {
						queries.add()
						return 7
					})
				}))
			})
		}
	})

	full := c.get('/users').assert_ok().assert_prop('users', ['Taylor']).assert_prop_missing('stats')
	assert queries.swap() == 1

	full.reload_only('stats').assert_ok().assert_exact_prop_json('{"auth":"taylor","errors":{},"stats":7}')
	assert queries.swap() == 1

	full.reload_only('filters.role').assert_exact_prop_json('{"auth":"taylor","errors":{},"filters":{"role":"admin"}}')
	// Leaving props out of a reload includes the optional ones it doesn't
	// name.
	full.reload_except('users', 'stats', 'filters.sort', 'head').assert_exact_prop_json('{"auth":"taylor","errors":{},"filters":{"role":"admin"}}')
	assert queries.swap() == 0

	// A reload for another component receives every prop.
	visit(c).with_header('X-Inertia-Partial-Component', 'Users/Edit').with_header('X-Inertia-Partial-Data',
		'stats').get('/users').assert_prop('users', ['Taylor']).assert_prop_missing('stats')
}

fn test_deferred_props_load_after_the_page_in_their_groups() {
	c := inertia_app('deferred', InertiaOptions{
		routes: fn (mut route routing.Router, _ &config.Config) {
			route.get('/dashboard', fn (mut r web.Request) web.Response {
				return inertia.render('Dashboard', inertia.props({
					'activity': inertia.deferred(fn (_ context.Context) ![]string {
						return ['Signed in']
					})
					'sales':    inertia.deferred(fn (_ context.Context) !int {
						return 120
					}, 'reports')
					'visits':   inertia.deferred(fn (_ context.Context) !int {
						return 9
					}, 'reports')
					'feed':     inertia.deferred(fn (_ context.Context) !inertia.Value {
						return error('the feed is down')
					}).rescue()
				}))
			})
		}
	})

	page := c.get('/dashboard').assert_ok()
		.assert_deferred('activity', 'sales', 'visits')
		.assert_prop_missing('activity')
		.assert_see('"deferredProps":{"default":["activity","feed"],"reports":["sales","visits"]}')

	page.reload_only('sales', 'visits').assert_prop('sales', 120).assert_prop('visits', 9).assert_prop_missing('activity')
	page.reload_only('activity', 'feed').assert_ok()
		.assert_prop('activity', ['Signed in'])
		.assert_prop_missing('feed')
		.assert_json_path('rescuedProps', ['feed'])

	page.load_deferred_groups('reports').assert_prop('sales', 120).assert_prop('visits', 9).assert_prop_missing('activity')
	page.load_deferred_props().assert_prop('activity', ['Signed in']).assert_prop('sales', 120).assert_prop('visits',
		9)
	page.reload().assert_ok().assert_deferred('activity', 'sales', 'visits').assert_prop_missing('sales')
}

fn test_merge_and_once_props_describe_themselves_to_the_client() {
	c := inertia_app('merge', InertiaOptions{
		routes: fn (mut route routing.Router, _ &config.Config) {
			route.get('/feed', fn (mut r web.Request) web.Response {
				return inertia.render('Feed', inertia.props({
					'posts':    inertia.merge([3, 4]).match_on('id')
					'messages': inertia.deferred(fn (_ context.Context) ![]int {
						return [1]
					}).prepend()
					'settings': inertia.deep_merge(inertia.props({
						'theme': 'dark'
					}))
					'plans':    inertia.once(['pro'])
				}))
			})
		}
	})

	c.get('/feed').assert_ok()
		.assert_see('"mergeProps":["posts"],"prependProps":["messages"],"deepMergeProps":["settings"],"matchPropsOn":["posts.id"]')
		.assert_see('"onceProps":{"plans":{"prop":"plans","expiresAt":null}}')

	// The client already has the once prop, so a visit leaves it out.
	visit(c).with_header('X-Inertia-Except-Once-Props', 'plans').get('/feed').assert_prop_missing('plans').assert_json_path('onceProps.plans.prop',
		'plans')

	// A reset reload replaces the merged prop.
	visit(c).with_header('X-Inertia-Reset', 'posts').get('/feed').assert_dont_see('"mergeProps"').assert_dont_see('"matchPropsOn"')
}

fn test_props_merge_at_nested_paths_and_share_once_keys() {
	c := inertia_app('nested_merge', InertiaOptions{
		routes: fn (mut route routing.Router, _ &config.Config) {
			route.get('/users', fn (mut r web.Request) web.Response {
				return inertia.render('Users/Index', inertia.props({
					'users':    inertia.merge(inertia.props({
						'data':  [1, 2]
						'total': 4
					})).append_at('data').match_on('data.id')
					'messages': inertia.lazy(fn (_ context.Context) !inertia.Value {
						return inertia.props({
							'items': [9]
						})
					}).prepend_at('items')
					'plans':    inertia.once(['pro']).as('billing.plans')
				}))
			})
		}
	})

	c.get('/users').assert_ok()
		.assert_see('"mergeProps":["users.data"],"prependProps":["messages.items"],"matchPropsOn":["users.data.id"]')
		.assert_see('"onceProps":{"billing.plans":{"prop":"plans","expiresAt":null}}')

	// The client keeps the once prop under its key, not its name.
	visit(c).with_header('X-Inertia-Except-Once-Props', 'plans').get('/users').assert_prop('plans',
		['pro'])
	visit(c).with_header('X-Inertia-Except-Once-Props', 'billing.plans').get('/users').assert_prop_missing('plans').assert_see('"onceProps":{"billing.plans":{"prop":"plans","expiresAt":null}}')
}

fn test_a_root_view_receives_its_own_data_and_a_page_may_keep_the_fragment() {
	c := inertia_app('root_data', InertiaOptions{
		middleware: inertia.Middleware{
			root_view: 'themed'
		}
		routes:     fn (mut route routing.Router, _ &config.Config) {
			route.get('/dashboard', fn (mut r web.Request) web.Response {
				inertia.view_data(r, 'theme', 'dark')
				return inertia.render('Dashboard')
			})
			route.inertia('/plain', 'Plain')
			route.post('/comments', fn (mut r web.Request) web.Response {
				inertia.preserve_fragment(mut r)
				return web.redirect('/plain')
			})
		}
	})

	res := c.get('/dashboard').assert_ok().assert_see('<html class="dark">')
	assert !res.body().contains('theme')
	c.get('/plain').assert_ok().assert_see('<html class="">')
	visit(c).get('/plain').assert_dont_see('preserveFragment')

	c.without_redirects().post('/comments', {}).assert_redirect('/plain')
	visit(c).get('/plain').assert_json_path('preserveFragment', true)
	visit(c).get('/plain').assert_dont_see('preserveFragment')
}

fn test_a_func_prop_may_return_a_prop_or_map() {
	c := inertia_app('func_prop', InertiaOptions{
		routes: fn (mut route routing.Router, _ &config.Config) {
			route.get('/feed', fn (mut r web.Request) web.Response {
				return inertia.render('Feed', inertia.props({
					'posts':   inertia.Func(fn (_ context.Context) !inertia.Value {
						return inertia.merge([1])
					})
					'later':   inertia.Func(fn (_ context.Context) !inertia.Value {
						return inertia.deferred(fn (_ context.Context) !int {
							return 2
						})
					})
					'filters': inertia.Func(fn (_ context.Context) !inertia.Value {
						return inertia.props({
							'role': 'admin'
							'sort': 'name'
						})
					})
					'plans':   inertia.once(['pro'])
				}))
			})
		}
	})

	page := c.get('/feed').assert_ok()
		.assert_prop('posts', [1])
		.assert_prop_missing('later')
		.assert_see('"mergeProps":["posts"]')
		.assert_see('"deferredProps":{"default":["later"]}')

	// The children of a Func's map aren't filtered.
	page.reload_only('filters.role').assert_prop('filters', {
		'role': 'admin'
		'sort': 'name'
	}).assert_dont_see('"mergeProps"').assert_dont_see('"onceProps"')
	page.reload_only('later').assert_prop('later', 2)

	// Only an Inertia visit leaves out a once prop the client has.
	c.with_header('X-Inertia-Except-Once-Props', 'plans').get('/feed').assert_prop('plans', ['pro'])
}

fn test_scroll_props_load_the_next_page_alone() {
	mut queries := &Counter{}
	c := inertia_app('scroll', InertiaOptions{
		routes: fn [mut queries] (mut route routing.Router, _ &config.Config) {
			route.get('/users', fn [mut queries] (mut r web.Request) web.Response {
				page := r.page(2)
				return inertia.render('Users/Index', inertia.props({
					'users':  inertia.scroll(inertia.func(fn [page] (_ context.Context) !pagination.Paginator[string] {
						users := ['Abigail', 'Jess', 'Taylor']
						from := int(page.offset())
						start := if from < users.len { from } else { users.len }
						end := if from + page.size < users.len { from + page.size } else { users.len }
						return pagination.new(users[start..end], users.len, page)
					}))
					'teams':  inertia.Func(fn [mut queries] (_ context.Context) !inertia.Value {
						queries.add()
						return ['Laravel']
					})
					'broken': inertia.optional(fn (_ context.Context) !inertia.Value {
						return inertia.scroll(['Taylor'])
					})
				}))
			})
		}
	})

	visit(c).get('/users').assert_ok()
		.assert_prop('users.data', ['Abigail', 'Jess'])
		.assert_json_path('mergeProps', ['users.data'])
		.assert_exact_json_at('scrollProps', '{"users":{"currentPage":1,"nextPage":2,"pageName":"page","previousPage":null,"reset":false}}')
	queries.swap()

	// <InfiniteScroll> asks for the next page's prop alone.
	next := visit(c).with_header('X-Inertia-Partial-Component', 'Users/Index').with_header('X-Inertia-Partial-Data',
		'users')
	next.get('/users?page=2').assert_ok()
		.assert_prop('users.data', ['Taylor'])
		.assert_prop_missing('teams')
		.assert_json_path('mergeProps', ['users.data'])
		.assert_exact_json_at('scrollProps.users', '{"currentPage":2,"nextPage":null,"pageName":"page","previousPage":1,"reset":false}')
	assert queries.swap() == 0

	// Scrolling up prepends the previous page, and a reset replaces the
	// pages.
	next.with_header('X-Inertia-Infinite-Scroll-Merge-Intent', 'prepend').get('/users?page=1').assert_json_path('prependProps',
		['users.data']).assert_dont_see('"mergeProps"')
	next.with_header('X-Inertia-Reset', 'users').get('/users').assert_dont_see('"mergeProps"').assert_json_path('scrollProps.users.reset',
		true)

	visit(c).with_header('X-Inertia-Partial-Component', 'Users/Index').with_header('X-Inertia-Partial-Data',
		'broken').get('/users').assert_status(500)
}

struct Titled {
	title string
}

fn (f &Titled) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.title, rule.required, rule.min(5)))
}

fn test_validation_errors_reach_the_page_that_sent_the_form() {
	c := inertia_app('errors', InertiaOptions{
		routes: fn (mut route routing.Router, _ &config.Config) {
			route.inertia('/posts/create', 'Posts/Create')
			route.post('/posts', fn (mut r web.Request) web.Response {
				r.validate[Titled]() or { return web.fail(err) }
				return web.redirect('/posts')
			})
			route.post('/login', fn (mut r web.Request) web.Response {
				r.validate_in[Titled]('login') or { return web.fail(err) }
				return web.redirect('/')
			})
		}
	}).without_redirects()
	form := visit(c).with_header('Referer', 'http://localhost/posts/create')

	form.post('/posts', {
		'title': 'Go'
	}).assert_redirect('/posts/create')
	visit(c).get('/posts/create').assert_prop('errors', {
		'title': 'The title field must be at least 5 characters.'
	})

	form.post('/posts', {}).assert_redirect('/posts/create')
	visit(c).with_header('X-Inertia-Error-Bag', 'createPost').get('/posts/create').assert_prop('errors',
		{
		'createPost': {
			'title': 'The title field is required.'
		}
	})

	form.post('/login', {}).assert_redirect('/posts/create')
	visit(c).get('/posts/create').assert_prop('errors', {
		'login': {
			'title': 'The title field is required.'
		}
	})

	visit(c).get('/posts/create').assert_prop('errors', map[string]string{})
}

struct CardDeclined {
	Error
	code string
}

fn (e CardDeclined) msg() string {
	return 'Your card was declined.'
}

fn (e CardDeclined) respond(r &web.Request) ?web.Response {
	return inertia.render('Billing/CardDeclined', inertia.props({
		'code': e.code
	})).with_status(402)
}

fn error_routes(mut route routing.Router, _ &config.Config) {
	route.get('/forbidden', fn (mut r web.Request) web.Response {
		return web.abort(403)
	})
	route.get('/edit', fn (mut r web.Request) web.Response {
		return web.abort_with(403, 'Only the author may edit it.')
	})
	route.get('/upgrade', fn (mut r web.Request) web.Response {
		return web.abort_with(402, 'Upgrade your plan.')
	})
	route.get('/broken', fn (mut r web.Request) web.Response {
		return web.fail(error('the disk is full'))
	})
	route.post('/checkout', fn (mut r web.Request) web.Response {
		return web.fail(CardDeclined{
			code: 'insufficient_funds'
		})
	})
	route.fallback(fn (mut r web.Request) web.Response {
		return web.abort(404)
	})
}

fn test_errors_render_as_the_error_page() {
	c := inertia_app('error_page', InertiaOptions{
		middleware: inertia.Middleware{
			error_page: 'Error'
		}
		routes:     error_routes
	})

	c.get('/nowhere').assert_not_found().assert_inertia('Error').assert_prop('error', {
		'status':  inertia.Value(404)
		'message': 'Not Found'
	})
	visit(c).get('/forbidden').assert_forbidden().assert_header('X-Inertia', 'true').assert_prop('error.status',
		403)
	c.with_header('Accept', 'application/json').get('/forbidden').assert_forbidden().assert_json_path('message',
		'Forbidden')
	// The page shows the status's reason phrase, except a 403's message.
	visit(c).get('/upgrade').assert_status(402).assert_prop('error', {
		'status':  inertia.Value(402)
		'message': 'Payment Required'
	})
	visit(c).get('/edit').assert_forbidden().assert_prop('error', {
		'status':  inertia.Value(403)
		'message': 'Only the author may edit it.'
	})

	// An error that renders its own page keeps it.
	c.post('/checkout', {}).assert_status(402).assert_inertia('Billing/CardDeclined').assert_prop('code',
		'insufficient_funds')

	// Debug mode keeps its page for server errors, which shows the cause.
	c.get('/broken').assert_status(500).assert_see('the disk is full').assert_dont_see('data-page')

	production := inertia_app('error_page_production', InertiaOptions{
		middleware: inertia.Middleware{
			error_page: 'Error'
		}
		routes:     error_routes
		env:        {
			'APP_DEBUG': 'false'
		}
	})
	production.get('/broken').assert_status(500).assert_prop('error.message', 'Server Error').assert_dont_see('the disk is full')

	// Without an error page, errors render as on other routes.
	inertia_app('error_page_none', InertiaOptions{
		routes: error_routes
	}).get('/forbidden').assert_forbidden().assert_dont_see('data-page')
}

fn test_the_error_page_keeps_shared_props_named_status_and_message() {
	c := inertia_app('error_shared', InertiaOptions{
		middleware: inertia.Middleware{
			error_page: 'Error'
			share:      fn (mut r web.Request) !inertia.Props {
				return inertia.props({
					'status':  'The page expired.'
					'message': 'Welcome back'
				})
			}
		}
		routes:     fn (mut route routing.Router, _ &config.Config) {
			route.fallback(fn (mut r web.Request) web.Response {
				return web.abort(404)
			})
		}
	})

	visit(c).get('/nowhere').assert_not_found().assert_inertia('Error')
		.assert_prop('status', 'The page expired.')
		.assert_prop('message', 'Welcome back')
		.assert_prop('error', {
			'status':  inertia.Value(404)
			'message': 'Not Found'
		})
}

fn test_a_page_on_a_route_without_the_middleware_is_a_server_error() {
	c := new(laravel.Options{
		root:   os.temp_dir()
		env:    {
			'APP_DEBUG': 'true'
			'APP_KEY':   'base64:AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE='
		}
		routes: laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.inertia('/', 'Welcome')
			}
		}
	}, Setup{})

	c.get('/').assert_status(500).assert_see('add inertia.Middleware')
}

fn test_a_full_visit_needs_a_root_view() {
	c := inertia_app('no_root', InertiaOptions{
		views:  false
		routes: fn (mut route routing.Router, _ &config.Config) {
			route.inertia('/', 'Welcome')
		}
	})

	c.get('/').assert_status(500).assert_see('the view `app` doesn&#39;t exist')
	visit(c).get('/').assert_ok().assert_inertia('Welcome')
}

fn test_history_encryption_and_clearing() {
	c := inertia_app('history', InertiaOptions{
		routes: fn (mut route routing.Router, _ &config.Config) {
			route.get('/account', fn (mut r web.Request) web.Response {
				inertia.encrypt_history(r)
				return inertia.render('Account')
			})
			route.post('/logout', fn (mut r web.Request) web.Response {
				inertia.clear_history(mut r)
				return web.redirect('/')
			})
			route.inertia('/', 'Welcome')
		}
	}).without_redirects()

	visit(c).get('/account').assert_json_path('encryptHistory', true)
	c.post('/logout', {}).assert_redirect('/')
	visit(c).get('/').assert_json_path('clearHistory', true)
	visit(c).get('/').assert_ok().assert_dont_see('clearHistory')

	everywhere := inertia_app('history_everywhere', InertiaOptions{
		middleware: inertia.Middleware{
			encrypt_history: true
		}
		routes:     fn (mut route routing.Router, _ &config.Config) {
			route.inertia('/', 'Welcome')
			route.get('/public', fn (mut r web.Request) web.Response {
				inertia.encrypt_history(r, false)
				return inertia.render('Public')
			})
		}
	})
	visit(everywhere).get('/').assert_json_path('encryptHistory', true)
	visit(everywhere).get('/public').assert_ok().assert_dont_see('encryptHistory')
}

// SsrServer answers SSR requests with a fixed reply, and records what it
// received.
@[heap]
struct SsrServer {
mut:
	reply    string
	mu       sync.Mutex
	received string
}

fn (mut s SsrServer) handle(req http.Request) http.Response {
	s.mu.lock()
	s.received = req.url + ' ' + req.data
	s.mu.unlock()
	mut res := http.new_response(body: s.reply)
	res.header.set(.content_type, 'application/json')
	return res
}

fn (mut s SsrServer) got() string {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	return s.received
}

// serve_ssr starts an SSR server on a port of its own and returns its URL.
fn serve_ssr(mut handler SsrServer, port int) string {
	mut server := &http.Server{
		addr:    '127.0.0.1:${port}'
		handler: handler
	}
	spawn fn [mut server] () {
		server.listen_and_serve()
	}()
	server.wait_till_running() or { panic(err) }
	return 'http://127.0.0.1:${port}'
}

fn ssr_port(n int) int {
	return 20000 + (os.getpid() % 20000) + n
}

fn ssr_env(url string) map[string]string {
	return {
		'INERTIA_SSR':     'true'
		'INERTIA_SSR_URL': url
	}
}

fn welcome_route(mut route routing.Router, _ &config.Config) {
	route.inertia('/', 'Welcome')
}

fn test_server_side_rendering_fills_the_root_view() {
	mut ssr := &SsrServer{
		reply: '{"head":["<title inertia>Welcome</title>","<meta name=\\"x\\">"],"body":"<div id=\\"app\\" data-server-rendered=\\"true\\">Hi</div>"}'
	}
	url := serve_ssr(mut ssr, ssr_port(0))

	inertia_app('ssr', InertiaOptions{
		env:    ssr_env(url)
		routes: welcome_route
	}).get('/').assert_ok()
		.assert_see('<head><title data-inertia="title">Laravel</title>\n<title inertia>Welcome</title>\n<meta name="x"></head>')
		.assert_see('<body><div id="app" data-server-rendered="true">Hi</div></body>')
	assert ssr.got().starts_with('/render {"component":"Welcome"'), ssr.got()

	// Vite's development server answers null while it warms up, which
	// leaves the page to the browser without a report.
	mut warming := &SsrServer{
		reply: 'null'
	}
	warming_url := serve_ssr(mut warming, ssr_port(1))
	mut logs := &Logs{}
	inertia_app('ssr_warming', InertiaOptions{
		env:    ssr_env(warming_url)
		routes: welcome_route
		logger: log.new(log.new_text_handler(logs))
	}).get('/').assert_ok().assert_inertia('Welcome')
	assert !logs.text.contains('server-side rendering'), logs.text

	// An SSR server that is down or misnamed leaves the page to the
	// browser, and the failure is reported.
	for i, down in ['http://127.0.0.1:${ssr_port(2)}', '127.0.0.1:13714'] {
		mut failed := &Logs{}
		inertia_app('ssr_down_${i}', InertiaOptions{
			env:    ssr_env(down)
			routes: welcome_route
			logger: log.new(log.new_text_handler(failed))
		}).get('/').assert_ok()
			.assert_see('<script data-page="app" type="application/json">{"component":"Welcome"')
			.assert_inertia('Welcome')
		assert failed.text.contains('server-side rendering at ${down}'), failed.text
	}
}

fn test_props_take_functions_that_return_any_type() {
	mut runs := &Counter{}
	c := inertia_app('typed_funcs', InertiaOptions{
		routes: fn [mut runs] (mut route routing.Router, _ &config.Config) {
			route.get('/billing', fn [mut runs] (mut r web.Request) web.Response {
				return inertia.render('Billing', inertia.props({
					'plans':    inertia.once(inertia.func(fn [mut runs] (_ context.Context) ![]string {
						runs.add()
						return ['pro']
					})).as('billing.plans')
					'invoices': inertia.merge(inertia.func(fn (_ context.Context) ![]int {
						return [7]
					}))
					'total':    inertia.func(fn (_ context.Context) !int {
						return 42
					})
				}))
			})
		}
	})

	c.get('/billing').assert_ok().assert_prop('plans', ['pro']).assert_prop('invoices', [7]).assert_prop('total',
		42)

	// A client that keeps the plans doesn't make the function run.
	visit(c).with_header('X-Inertia-Except-Once-Props', 'billing.plans').get('/billing').assert_prop_missing('plans')
	assert runs.swap() == 1
}

struct Slugged {
	slug string
}

fn (f &Slugged) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.slug, rule.min(5), rule.starts_with('post-')))
}

fn test_all_errors_sends_every_message_of_a_field() {
	for all in [false, true] {
		c := inertia_app('all_errors_${all}', InertiaOptions{
			middleware: inertia.Middleware{
				all_errors: all
			}
			routes:     fn (mut route routing.Router, _ &config.Config) {
				route.inertia('/posts/create', 'Posts/Create')
				route.post('/posts', fn (mut r web.Request) web.Response {
					r.validate[Slugged]() or { return web.fail(err) }
					return web.redirect('/posts')
				})
			}
		}).without_redirects()

		visit(c).with_header('Referer', 'http://localhost/posts/create').post('/posts', {
			'slug': 'go'
		}).assert_redirect('/posts/create')

		min := 'The slug field must be at least 5 characters.'
		prefix := 'The slug field must start with one of the following: post-.'
		res := visit(c).get('/posts/create')
		if all {
			res.assert_prop('errors', {
				'slug': [min, prefix]
			})
		} else {
			res.assert_prop('errors', {
				'slug': min
			})
		}
	}
}

fn big_routes(mut route routing.Router, _ &config.Config) {
	route.get('/orders', fn (mut r web.Request) web.Response {
		inertia.flash(mut r, 'created', u64(18446744073709551615))
		return inertia.render('Orders/Show', inertia.props({
			'order': inertia.props({
				'id':     i64(9007199254740993)
				'safe':   i64(9007199254740991)
				'lowest': i64(-9007199254740992)
				'total':  1e300
				'label':  '12345678901234567890'
			})
		}))
	})
	route.get('/one', fn (mut r web.Request) web.Response {
		inertia.preserve_big_integers(r)
		return inertia.render('One', inertia.props({
			'id': i64(9007199254740993)
		}))
	})
	route.get('/plain', fn (mut r web.Request) web.Response {
		inertia.preserve_big_integers(r, false)
		return inertia.render('Plain', inertia.props({
			'id': i64(9007199254740993)
		}))
	})
}

fn test_preserved_big_integers_reach_the_client_as_big_int_markers() {
	global := visit(inertia_app('big_ints', InertiaOptions{
		middleware: inertia.Middleware{
			preserve_big_integers: true
		}
		routes:     big_routes
	}))
	res := global.get('/orders').assert_ok()
		.assert_json_path('preserveBigIntegers', true)
		.assert_exact_json_at('props.order', '{"id":{"$' + 'bigint":"9007199254740993"},"label":"12345678901234567890","lowest":{"$' +
		'bigint":"-9007199254740992"},"safe":9007199254740991,"total":1e+300}')
		.assert_exact_json_at('flash.created', '{"$' + 'bigint":"18446744073709551615"}')
		.assert_prop('order.id', i64(9007199254740993))
		.assert_prop('order.lowest', i64(-9007199254740992))
		.assert_flash('created', u64(18446744073709551615))
	assert !res.body().contains('"version":{"$' + 'bigint"')
	global.get('/plain').assert_ok().assert_dont_see('preserveBigIntegers').assert_dont_see('$' +
		'bigint')

	// A full visit holds the markers in the root view's script.
	inertia_app('big_ints_full', InertiaOptions{
		middleware: inertia.Middleware{
			preserve_big_integers: true
		}
		routes:     big_routes
	}).get('/orders').assert_ok().assert_see('"id":{"$' + 'bigint":"9007199254740993"}').assert_prop('order.id',
		i64(9007199254740993))

	plain := visit(inertia_app('big_ints_plain', InertiaOptions{
		routes: big_routes
	}))
	plain.get('/orders').assert_ok().assert_dont_see('preserveBigIntegers').assert_dont_see('$' +
		'bigint')
	plain.get('/one').assert_ok().assert_exact_json_at('props.id', '{"$' + 'bigint":"9007199254740993"}').assert_prop('id',
		i64(9007199254740993))
}

fn described_routes(mut route routing.Router, _ &config.Config) {
	route.get('/users/{user}', fn (mut r web.Request) web.Response {
		return inertia.render('Users/Show', inertia.props({
			'user': inertia.props({
				'name': 'Taylor'
			})
		}))
	})
	route.get('/map', fn (mut r web.Request) web.Response {
		inertia.without_ssr(r)
		return inertia.render('Map')
	})
}

fn test_the_root_view_receives_the_page_and_mounts_in_the_root_id() {
	mut ssr := &SsrServer{
		reply: '{"head":[],"body":"<div id=\\"root\\" data-server-rendered=\\"true\\">Hi</div>"}'
	}
	url := serve_ssr(mut ssr, ssr_port(3))
	m := inertia.Middleware{
		root_view: 'described'
		root_id:   'root'
	}

	inertia_app('described', InertiaOptions{
		middleware: m
		routes:     described_routes
	}).get('/users/7?tab=posts').assert_ok()
		.assert_see('<p>Users/Show at /users/7?tab=posts, version v1, for Taylor, rendered on the server: false</p>')
		.assert_see('<script data-page="root" type="application/json">{"component":"Users/Show"')
		.assert_see('<div id="root"></div>')

	ssr_client := inertia_app('described_ssr', InertiaOptions{
		middleware: m
		routes:     described_routes
		env:        ssr_env(url)
	})
	ssr_client.get('/users/7').assert_ok().assert_see('rendered on the server: true</p>').assert_see('<div id="root" data-server-rendered="true">Hi</div>')

	// A page that opts out of server-side rendering renders in the browser.
	ssr_client.get('/map').assert_ok().assert_see('rendered on the server: false</p>').assert_see('<script data-page="root" type="application/json">{"component":"Map"')
}

// Feed is a page of items under items rather than data.
struct Feed {
	items []string
}

fn (Feed) scroll_metadata() pagination.ScrollMetadata {
	return pagination.ScrollMetadata{
		page_name: 'cursor'
		next_page: pagination.PageRef('abc')
	}
}

fn test_a_scroll_prop_merges_the_items_at_its_wrapper() {
	c := inertia_app('wrapper', InertiaOptions{
		routes: fn (mut route routing.Router, _ &config.Config) {
			route.get('/users', fn (mut r web.Request) web.Response {
				return inertia.render('Users/Index', inertia.props({
					'users': inertia.scroll(inertia.value(Feed{
						items: ['Taylor']
					})).wrapper('items')
				}))
			})
		}
	})

	visit(c).get('/users').assert_ok().assert_prop('users.items', ['Taylor']).assert_json_path('mergeProps',
		['users.items'])
	visit(c).with_header('X-Inertia-Infinite-Scroll-Merge-Intent', 'prepend').get('/users').assert_json_path('prependProps',
		['users.items'])
}

struct PostAuthor {
	author string @[json: 'Author']
}

struct PostStats {
	views int
}

struct ShowPostPage {
	PostAuthor
	PostStats
	title    string
	draft    bool          @[omitempty]
	comments inertia.Value
	ignored  string        @[json: '-']
}

fn (ShowPostPage) component() string {
	return 'Posts/Show'
}

fn test_inertia_optional_props_and_render_page() {
	c := inertia_app('render_page', InertiaOptions{
		routes: fn (mut route routing.Router, _ &config.Config) {
			route.get('/dashboard', fn (mut r web.Request) web.Response {
				return inertia.render('Dashboard')
			})
			route.get('/merged', fn (mut r web.Request) web.Response {
				return inertia.render('Dashboard', inertia.props({
					'a': 1
				}), inertia.props({
					'b': 2
				}))
			})
			route.get('/posts/1', fn (mut r web.Request) web.Response {
				return inertia.render_page(ShowPostPage{
					PostAuthor: PostAuthor{
						author: 'Taylor'
					}
					PostStats:  PostStats{
						views: 3
					}
					title:      'Hello'
					comments:   inertia.optional(fn (_ context.Context) ![]string {
						return ['nice']
					})
					ignored:    'secret'
				})
			})
		}
	})

	v := c.with_header('X-Inertia', 'true').with_header('X-Inertia-Version', 'v1')
	v.get('/dashboard').assert_ok().assert_json_path('component', 'Dashboard')
	v.get('/merged').assert_ok().assert_prop('a', 1).assert_prop('b', 2)

	v.get('/posts/1').assert_ok()
		.assert_json_path('component', 'Posts/Show')
		.assert_prop('title', 'Hello')
		.assert_prop('Author', 'Taylor')
		.assert_prop('views', 3)
		.assert_prop_missing('draft')
		.assert_prop_missing('comments')
		.assert_prop_missing('ignored')

	v.with_header('X-Inertia-Partial-Component', 'Posts/Show').with_header('X-Inertia-Partial-Data',
		'comments').get('/posts/1').assert_ok().assert_prop('comments', ['nice'])
}

fn test_once_props_refresh_conditionally_and_expire_after_a_duration() {
	now := time.new(year: 2026, month: 12, day: 2, hour: 10)
	fixed := now.add(2 * time.hour)
	c := inertia_app('once_expiry', InertiaOptions{
		routes: fn [fixed] (mut route routing.Router, _ &config.Config) {
			route.get('/plans', fn [fixed] (mut r web.Request) web.Response {
				return inertia.render('Plans', inertia.props({
					'plans':  inertia.once(['pro']).fresh(r.query_value('refresh') == '1').for_duration(24 * time.hour)
					'always': inertia.once(['v2']).fresh()
					'plain':  inertia.lazy(fn (_ context.Context) !string {
						return 'ok'
					}).fresh(false)
					'until':  inertia.once('a').for_duration(time.hour).until(fixed)
					'for':    inertia.once('b').until(fixed).for_duration(30 * time.minute)
				}))
			})
		}
	})
	c.travel_to(now)

	v := c.with_header('X-Inertia', 'true').with_header('X-Inertia-Version', 'v1')
	v.get('/plans').assert_ok()
		.assert_prop('plans', ['pro'])
		.assert_prop('plain', 'ok')
		.assert_json_path('onceProps.plans.expiresAt', now.add(24 * time.hour).unix_milli())
		.assert_json_path('onceProps.until.expiresAt', fixed.unix_milli())
		.assert_json_path('onceProps.for.expiresAt', now.add(30 * time.minute).unix_milli())
		.assert_dont_see('"plain":{"prop"')

	cached := v.with_header('X-Inertia-Except-Once-Props', 'plans,always')
	cached.get('/plans').assert_ok().assert_prop_missing('plans').assert_prop('always', ['v2'])
	cached.get('/plans?refresh=1').assert_ok().assert_prop('plans', ['pro'])
}

struct Tenant {}

fn (t Tenant) handle(mut r web.Request, next web.Next) web.Response {
	inertia.share(r, 'tenant', 'acme')
	inertia.share(r, 'auth.can', ['edit'])
	return next(mut r)
}

// shared_clash returns what sharing a prop named key panics with.
fn shared_clash(mut r web.Request, key string) string {
	mut out := &Logs{}
	share_or_note(mut r, key, mut out)
	return out.text
}

fn share_or_note(mut r web.Request, key string, mut out Logs) {
	defer {
		if msg := recover() {
			out.text = msg.str()
		}
	}
	inertia.share(r, key, 'nope')
}

fn test_share_adds_per_request_shared_props() {
	c := new(laravel.Options{
		root:       inertia_root('share')
		env:        {
			'APP_NAME':  'Laravel'
			'APP_DEBUG': 'true'
			'APP_KEY':   'base64:AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE='
		}
		middleware: fn (mut m laravel.Middleware, _ &config.Config) {
			m.web << inertia.Middleware{
				error_page: 'Error'
				share:      fn (mut r web.Request) !inertia.Props {
					return inertia.props({
						'auth': inertia.Func(fn (_ context.Context) !inertia.Value {
							return inertia.props({
								'user': 'Taylor'
							})
						})
					})
				}
			}
		}
		routes:     laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.inertia('/home', 'Home')
				mut tenant := route.middleware(Tenant{})
				tenant.inertia('/billing', 'Billing')
				tenant.get('/override', fn (mut r web.Request) web.Response {
					return inertia.render('Billing', inertia.props({
						'tenant': 'custom'
					}))
				})
				tenant.get('/forbidden', fn (mut r web.Request) web.Response {
					return web.abort(403)
				})
				route.get('/head-clash', fn (mut r web.Request) web.Response {
					return web.text(shared_clash(mut r, 'head') + '\n' + shared_clash(mut r, 'head.title'))
				})
			}
			api: fn (mut route routing.Router, _ &config.Config) {
				route.get('/no-inertia', fn (mut r web.Request) web.Response {
					return web.text(shared_clash(mut r, 'tenant'))
				})
			}
		}
	}, Setup{})

	v := c.with_header('X-Inertia', 'true')
	v.get('/billing').assert_ok()
		.assert_prop('tenant', 'acme')
		.assert_prop('auth', {
			'user': inertia.Value('Taylor')
			'can':  ['edit']
		})
		.assert_json_path('sharedProps', ['auth', 'errors', 'head', 'tenant'])

	v.get('/home').assert_ok().assert_prop_missing('tenant').assert_prop('auth', {
		'user': 'Taylor'
	})

	v.get('/override').assert_ok().assert_prop('tenant', 'custom')

	v.get('/forbidden').assert_forbidden().assert_inertia('Error').assert_prop('tenant', 'acme')

	c.get('/head-clash').assert_ok()
		.assert_see('inertia.share: the shared prop "head" would replace the page\'s head')
		.assert_see('inertia.share: the shared prop "head.title" would replace the page\'s head')

	c.get('/api/no-inertia').assert_ok().assert_see('inertia.share: GET /api/no-inertia has no Inertia')
}

struct OrderUpdated {
	id i64
}

fn (e OrderUpdated) broadcast_on() []broadcast.Channel {
	return [broadcast.private('orders.${e.id}'), broadcast.public('orders')]
}

fn (e OrderUpdated) broadcast_as() string {
	return 'order.updated'
}

struct ParcelShipped {
	id i64
}

fn (e ParcelShipped) broadcast_on() []broadcast.Channel {
	return [broadcast.private('orders.${e.id}')]
}

struct Nowhere {}

fn (e Nowhere) broadcast_on() []broadcast.Channel {
	return []
}

fn test_a_live_prop_tells_the_client_which_broadcasts_reload_it() {
	c := inertia_app('live', InertiaOptions{
		routes: fn (mut route routing.Router, _ &config.Config) {
			route.get('/orders/42', fn (mut r web.Request) web.Response {
				return inertia.render('Orders/Show', inertia.props({
					'order':    inertia.optional(fn (_ context.Context) !string {
						return 'shipped'
					}).live(OrderUpdated{ id: 42 }).live(ParcelShipped{ id: 42 }, OrderUpdated{
						id: 42
					})
					'orders':   inertia.deferred(fn (_ context.Context) !int {
						return 3
					}).live_on(broadcast.presence('warehouse'), ParcelShipped{}).throttle(5 * time.second)
					'count':    inertia.live(1, ParcelShipped{ id: 42 })
					'customer': 'Taylor'
				}))
			})
		}
	})

	page := c.get('/orders/42').assert_ok().assert_prop_missing('order').assert_prop('count', 1).assert_see('"liveProps":{' +
		'"count":{"listeners":[{"channel":{"name":"orders.42","type":"private"},"events":["ParcelShipped"]}]},' +
		'"order":{"listeners":[{"channel":{"name":"orders.42","type":"private"},"events":["order.updated","ParcelShipped"]},{"channel":{"name":"orders","type":"public"},"events":["order.updated"]}]},' +
		'"orders":{"listeners":[{"channel":{"name":"warehouse","type":"presence"},"events":["ParcelShipped"]}],"throttle":5000}}')

	// The reload a broadcast makes describes only the props it reloads.
	page.reload_only('order').assert_prop('order', 'shipped').assert_prop_missing('count').assert_see('"liveProps":{"order":{"listeners":[{"channel":{"name":"orders.42","type":"private"},"events":["order.updated","ParcelShipped"]},{"channel":{"name":"orders","type":"public"},"events":["order.updated"]}]}}')
	page.reload_only('customer').assert_dont_see('"liveProps"')
}

fn test_a_live_prop_the_client_cant_follow_fails_the_page() {
	for name, prop in {
		'an event without channels': inertia.live(1, Nowhere{})
		'merging':                   inertia.merge([1]).live(ParcelShipped{ id: 1 })
		'no events':                 inertia.live(1)
		'a throttle alone':          inertia.always(1).throttle(time.second)
		'an invalid channel':        inertia.always(1).live_on(broadcast.private('orders 42'),
			ParcelShipped{})
	} {
		c := inertia_app('unfollowable', InertiaOptions{
			routes: fn [prop] (mut route routing.Router, _ &config.Config) {
				route.get('/orders', fn [prop] (mut r web.Request) web.Response {
					return inertia.render('Orders/Index', inertia.props({
						'orders': prop
					}))
				})
			}
		})

		res := c.get('/orders').assert_status(500)
		assert res.body().contains('orders') && res.body().contains('live'), 'a live prop with ${name} fails with ${res.body()}'
	}
}

fn test_an_expired_inertia_form_goes_back_with_the_respond_hooks_flash() {
	c := inertia_app('expired', InertiaOptions{
		middleware: inertia.Middleware{
			share: fn (mut r web.Request) !inertia.Props {
				mut s := r.session()
				return inertia.props({
					'notice': inertia.Value(session.value[string](mut s, 'notice') or { '' })
				})
			}
		}
		routes:     fn (mut route routing.Router, _ &config.Config) {
			route.inertia('/profile', 'Profile')
			route.patch('/profile', fn (mut _ web.Request) web.Response {
				return web.text('saved')
			})
		}
		errors:     web.Errors{
			respond: fn (r &web.Request, res web.Response, _ IError) ?web.Response {
				if res.status == 419 && r.header_value('X-Inertia') != '' {
					return web.back().with_status(303).with('notice', 'The page expired. Please try again.')
				}
				return res
			}
		}
	})
	cross_site := c.without_redirects().with_header('Sec-Fetch-Site', 'cross-site')

	visit(cross_site).with_header('Referer', '/profile').patch('/profile', {
		'_token': 'stale'
	}).assert_status(303).assert_redirect('/profile')
	visit(c).get('/profile').assert_prop('notice', 'The page expired. Please try again.')
	cross_site.patch('/profile', {}).assert_status(419)
}
