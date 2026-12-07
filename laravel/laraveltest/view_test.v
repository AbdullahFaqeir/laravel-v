// Views, as the Rust port's tests/views.rs checks them.
module laraveltest

import os
import time
import net.urllib
import laravel
import laravel.config
import laravel.jinja
import laravel.routing
import laravel.validation
import laravel.validation.rule
import laravel.view
import laravel.web

const view_test_key = 'base64:AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE='

// views_root writes view files under a new application root.
fn views_root(name string, files map[string]string) string {
	root := os.join_path(os.temp_dir(), 'views_${name}_${os.getpid()}')
	os.rmdir_all(root) or {}
	for path, text in files {
		full := os.join_path(root, 'resources', 'views', path)
		os.mkdir_all(os.dir(full)) or { panic(err) }
		os.write_file(full, text) or { panic(err) }
	}
	return root
}

// view_client serves the given view at /page, and the web routes at
// /web/page with a session.
fn view_client(root string, debug bool, page fn (mut r web.Request) web.Response) &Client {
	return new(laravel.Options{
		root:   root
		env:    {
			'APP_DEBUG': if debug { 'true' } else { 'false' }
			'APP_KEY':   view_test_key
		}
		routes: laravel.Routes{
			web: fn [page] (mut route routing.Router, _ &config.Config) {
				route.get('/page', page)
			}
			api: fn [page] (mut route routing.Router, _ &config.Config) {
				route.get('/page', page)
			}
		}
	}, Setup{})
}

// rendered renders a view response through an application at root and
// returns its body, or its error's message.
fn rendered(root string, page fn (mut r web.Request) web.Response) string {
	c := view_client(root, true, page)
	res := c.get('/page')
	return res.body()
}

const layout = '<title>{% block title %}Laravel{% endblock %}</title><main>{% block content %}{% endblock %}</main>'
const users_index = '{% extends "layouts.app" %}{% block title %}Users{% endblock %}{% block content %}{% include "users.nav" %}<ul>{% block list %}{% for user in users %}<li>{{ user }}</li>{% endfor %}{% endblock %}</ul>{% endblock %}'
const users_nav = '<nav>Users</nav>'

struct UsersPage {
	users []string
}

struct Greeting {
	name string
}

fn test_data_can_be_a_struct() {
	root := views_root('struct', {
		'greeting.html': '<h1>Hello, {{ name }}!</h1>'
	})
	defer { os.rmdir_all(root) or {} }
	body := rendered(root, fn (mut r web.Request) web.Response {
		return web.view('greeting', Greeting{'Abigail'})
	})
	assert body == '<h1>Hello, Abigail!</h1>'
}

fn test_json_numbers_remain_numeric_in_templates() {
	root := views_root('numbers', {
		'numbers.html': '{{ count + 1 }}|{{ nested.amount * 2 }}|{{ values[0] + 1 }}'
	})
	defer { os.rmdir_all(root) or {} }
	body := rendered(root, fn (mut r web.Request) web.Response {
		return web.view('numbers', jinja.from_json('{"count": 404, "nested": {"amount": 12.00}, "values": [2.5]}') or {
			panic(err)
		})
	})
	assert body == '405|24.0|3.5'
}

fn test_js_writes_values_safe_for_scripts_and_attributes() {
	assert view.js(['Taylor', '<b>'])! == 'JSON.parse(`[\\u0022Taylor\\u0022,\\u0022\\u003Cb\\u003E\\u0022]`)'
}

fn test_fragments_render_their_block_alone() {
	root := views_root('fragments', {
		'layouts/app.html': layout
		'users/index.html': users_index
		'users/nav.html':   users_nav
		'components.html':  '{% macro badge(label) %}<b>{{ label }}</b>{% endmacro %}'
		'orders.html':      '{% extends "layouts.app" %}{% import "components" as ui %}{% set heading = "Orders" %}{% block content %}<h1>x</h1>{% block list %}{{ ui.badge(heading) }}{% endblock %}{% endblock %}'
	})
	defer { os.rmdir_all(root) or {} }
	assert rendered(root, fn (mut r web.Request) web.Response {
		return web.view('orders', web.nothing).fragment('list')
	}) == '<b>Orders</b>'
	c := view_client(root, false, fn (mut r web.Request) web.Response {
		page := web.view('users.index', UsersPage{
			users: ['Taylor', 'Abigail']
		}).with_header('X-Result', 'users')
		return if r.query_value('fragment') == 'list' { page.fragment('list') } else { page }
	})
	fragment := c.get('/page?fragment=list')
	fragment.assert_ok().assert_header('X-Result', 'users')
	assert fragment.body() == '<li>Taylor</li><li>Abigail</li>'
	for uri in ['/page', '/page?fragment=other'] {
		page := c.get(uri)
		page.assert_ok().assert_view_is('users.index')
		assert page.body() == '<title>Users</title><main><nav>Users</nav><ul><li>Taylor</li><li>Abigail</li></ul></main>'
	}
}

fn test_error_shows_a_fields_first_message_or_nothing() {
	root := views_root('error_helper', {
		'form.html': "[{{ error('address.city') }}][{{ error('name') }}]{% if error('name') %}!{% endif %}"
	})
	defer { os.rmdir_all(root) or {} }
	assert rendered(root, fn (mut r web.Request) web.Response {
		return web.view('form', web.nothing).with_error('address.city', 'Required.').with_error('address.city',
			'Too short.')
	}) == '[Required.][]'
	assert rendered(root, fn (mut r web.Request) web.Response {
		return web.view('form', web.nothing)
	}) == '[][]'
}

const errors_page = 'e={{ 1 if errors else 0 }}|fe={{ 1 if form_errors else 0 }}|fl={{ 1 if form_errors.login else 0 }}|fr={{ 1 if form_errors.register else 0 }}|el={% for m in errors.email %}{{ m }};{% endfor %}|en={% for m in errors.name %}{{ m }};{% endfor %}|ei={% for f, ms in errors|items %}{{ f }}={{ ms|length }};{% endfor %}|fle={% for m in form_errors.login.email %}{{ m }};{% endfor %}|flp={% for m in form_errors.login.password %}{{ m }};{% endfor %}|fre={% for m in form_errors.register.email %}{{ m }};{% endfor %}|fli={% for f, ms in form_errors.login|items %}{{ f }}={{ ms|length }};{% endfor %}|len={{ errors|length }}/{{ form_errors|length }}/{{ form_errors.login|length }}|fn={{ error(\'email\', form=\'login\') }}/{{ error(\'email\', form=\'register\') }}'

fn test_errors_and_form_errors_work_without_guards_when_empty_or_partial() {
	root := views_root('safe_errors', {
		'page.html':   errors_page
		'custom.html': '{% for item in errors %}{{ item }};{% endfor %}'
	})
	defer { os.rmdir_all(root) or {} }
	assert rendered(root, fn (mut r web.Request) web.Response {
		return web.view('page', web.nothing)
	}) == 'e=0|fe=0|fl=0|fr=0|el=|en=|ei=|fle=|flp=|fre=|fli=|len=0/0/0|fn=/'
	assert rendered(root, fn (mut r web.Request) web.Response {
		return web.view('page', web.nothing).with_error('email', 'Required.').with_error('email',
			'Invalid.')
	}) == 'e=1|fe=1|fl=0|fr=0|el=Required.;Invalid.;|en=|ei=email=2;|fle=|flp=|fre=|fli=|len=1/1/0|fn=/'
	assert rendered(root, fn (mut r web.Request) web.Response {
		return web.view('page', web.nothing).with_errors('login', validation.Errors([
			validation.FieldError{
				field:    'email'
				messages: ['Bad login.']
			},
		]))
	}) == 'e=0|fe=1|fl=1|fr=0|el=|en=|ei=|fle=Bad login.;|flp=|fre=|fli=email=1;|len=0/1/1|fn=Bad login./'
	assert rendered(root, fn (mut r web.Request) web.Response {
		return web.view('custom', {
			'errors': ['one', 'two']
		})
	}) == 'one;two;'

	// Flashed errors read the same after a redirect.
	c := new(laravel.Options{
		root:   root
		env:    {
			'APP_KEY': view_test_key
		}
		routes: laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.get('/account', fn (mut r web.Request) web.Response {
					return web.view('page', web.nothing)
				})
				route.post('/login', fn (mut r web.Request) web.Response {
					return web.redirect('/account').with_errors('login', validation.Errors([
						validation.FieldError{
							field:    'email'
							messages: ['Wrong password.']
						},
					]))
				})
			}
		}
	}, Setup{})
	c.get('/account').assert_ok().assert_see('e=0|fe=0|fl=0|fr=0|el=|en=|ei=|fle=|flp=|fre=|fli=|len=0/0/0|fn=/')
	// The client follows the redirect to the page, which reads them.
	c.post('/login', {}).assert_redirect('/account').assert_ok().assert_see('e=0|fe=1|fl=1|fr=0|el=|en=|ei=|fle=Wrong password.;|flp=|fre=|fli=email=1;|len=0/1/1|fn=Wrong password./')
}

struct NamedUser {
	name string
}

struct MaybeUser {
	user NamedUser
}

fn test_misspelled_variables_are_errors_but_may_be_checked() {
	root := views_root('undefined', {
		'typo.html':  '{{ nmae }}'
		'reach.html': '{% if user.name %}x{% endif %}'
		'check.html': '{% if user is defined %}{{ user.name }}{% else %}Guest{% endif %}|{% if user %}Hi{% endif %}'
	})
	defer { os.rmdir_all(root) or {} }
	assert rendered(root, fn (mut r web.Request) web.Response {
		return web.view('typo', Greeting{'Taylor'})
	}).contains('undefined')
	assert rendered(root, fn (mut r web.Request) web.Response {
		return web.view('reach', web.nothing)
	}).contains('undefined')
	assert rendered(root, fn (mut r web.Request) web.Response {
		return web.view('check', web.nothing)
	}) == 'Guest|'
	assert rendered(root, fn (mut r web.Request) web.Response {
		return web.view('check', MaybeUser{NamedUser{'Taylor'}})
	}) == 'Taylor|Hi'
}

fn test_views_build_urls_and_link_to_named_routes() {
	root := views_root('urls', {
		'link.html':   '<a href="{{ url("/about") }}">About</a>'
		'routes.html': '{{ route("posts.index") }} {{ route("posts.show", post) }} {{ route("comments.show", post, 2) }} {{ route("posts.index", page=2) }} {{ route("admin.posts.show", post) }}'
		'bad.html':    '{{ route("posts.show", {"title": "x"}) }}'
	})
	defer { os.rmdir_all(root) or {} }
	c := new(laravel.Options{
		root:   root
		env:    {
			'APP_DEBUG': 'true'
			'APP_URL':   'http://localhost'
		}
		routes: laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				noop := fn (mut r web.Request) web.Response {
					return web.text('')
				}
				route.get('/posts', noop).name('posts.index')
				route.get('/posts/{post}', noop).name('posts.show')
				route.get('/posts/{post}/comments/{comment}', noop).name('comments.show')
				route.get('/admin/posts/{post:slug}', noop).name('admin.posts.show')
				route.get('/link', fn (mut r web.Request) web.Response {
					return web.view('link', web.nothing)
				})
				route.get('/routes', fn (mut r web.Request) web.Response {
					return web.view('routes', jinja.from_json('{"post": {"id": 1, "slug": "hello"}}') or {
						panic(err)
					})
				})
				route.get('/bad', fn (mut r web.Request) web.Response {
					return web.view('bad', web.nothing)
				})
			}
		}
	}, Setup{})
	c.get('/link').assert_ok().assert_see('<a href="http://localhost/about">About</a>')
	assert c.get('/routes').body() == 'http://localhost/posts http://localhost/posts/1 http://localhost/posts/1/comments/2 http://localhost/posts?page=2 http://localhost/admin/posts/hello'
	c.get('/bad').assert_status(500).assert_see('uses its `id`, which this one doesn')
}

fn test_views_are_html_responses_and_failures_are_server_errors() {
	root := views_root('responses', {
		'layouts/app.html': layout
		'users/index.html': users_index
		'users/nav.html':   users_nav
	})
	defer { os.rmdir_all(root) or {} }
	c := view_client(root, true, fn (mut r web.Request) web.Response {
		name := r.query_value('name')
		return web.view(if name != '' { name } else { 'users.index' }, UsersPage{
			users: ['Taylor', 'Abigail']
		})
	})
	c.get('/page').assert_ok().assert_header('Content-Type', 'text/html; charset=utf-8').assert_see('<li>Abigail</li>')
	c.get('/page?name=missing').assert_status(500).assert_see('the view `missing` doesn&#39;t exist')
}

fn test_templates_reload_in_debug_mode_only() {
	for debug in [true, false] {
		root := views_root('reload_${debug}', {
			'page.html': 'Before'
		})
		c := view_client(root, debug, fn (mut r web.Request) web.Response {
			return web.view('page', web.nothing)
		})
		assert c.get('/page').body() == 'Before'
		os.write_file(os.join_path(root, 'resources', 'views', 'page.html'), 'After') or {
			panic(err)
		}
		assert c.get('/page').body() == if debug { 'After' } else { 'Before' }
		os.rmdir_all(root) or {}
	}
}

struct Order {
	total int
}

struct OrdersPage {
	orders []Order
}

fn test_the_jinja_the_docs_show_works() {
	root := views_root('jinja', {
		'layouts/base.html': '<title>{% block title %}Laravel{% endblock %}</title>{% block content %}{% endblock %}'
		'components.html':   '{% macro button(label, type="button") %}<button type="{{ type }}">{{ label }}</button>{% endmacro %}{% macro card(title) %}<section><h2>{{ title }}</h2>{{ caller() }}</section>{% endmacro %}'
		'page.html':         '{% extends "layouts.base" %}{% import "components" as ui %}{% block title %}Orders - {{ super() }}{% endblock %}{% block content %}{% set total = orders|map(attribute="total")|sum %}{% for order in orders %}<i class="{{ loop.cycle("odd", "even") }}">{{ loop.index }}</i>{% if loop.index == 2 %}{% break %}{% endif %}{% endfor %}{% for missing in [] %}x{% else %}<p>None</p>{% endfor %}{{ ui.button("Save", type="submit") }}{% call ui.card("Total") %}{{ total }}{% endcall %}{# a comment #}{% endblock %}'
	})
	defer { os.rmdir_all(root) or {} }
	assert rendered(root, fn (mut r web.Request) web.Response {
		return web.view('page', OrdersPage{[Order{5}, Order{7}, Order{9}]})
	}) == '<title>Orders - Laravel</title><i class="odd">1</i><i class="even">2</i><p>None</p><button type="submit">Save</button><section><h2>Total</h2>21</section>'
}

fn test_templates_have_the_csrf_helpers() {
	root := views_root('csrf', {
		'form.html': '<meta name="csrf-token" content="{{ csrf_token() }}"><form>{{ csrf_field() }}</form>'
	})
	defer { os.rmdir_all(root) or {} }
	c := view_client(root, true, fn (mut r web.Request) web.Response {
		token := if r.has_session() {
			mut s := r.session()
			s.token()
		} else {
			''
		}
		html := r.render_view_named('form', web.nothing) or { return web.fail(err) }
		return web.text(token + html)
	})
	body := c.get('/page').assert_ok().body()
	token := body[..40]
	assert body[40..] == '<meta name="csrf-token" content="${token}"><form><input type="hidden" name="_token" value="${token}" autocomplete="off"></form>'
	c.get('/api/page').assert_status(500).assert_see('needs a session')
}

struct AttackData {
	data []string
}

fn test_the_js_filter_is_safe_in_any_attribute_and_script() {
	root := views_root('js', {
		'alpine.html': '<div x-data="{{ data|js }}"></div><div x-data=\'{{ data|js }}\'></div><script>const data = {{ data|js }};</script>'
	})
	defer { os.rmdir_all(root) or {} }
	attack := 'x" onmouseover="alert(1)" y=\' autofocus onfocus=alert(2) </script><script>alert(3)</script> ` \${alert(4)} \\'
	html := rendered(root, fn [attack] (mut r web.Request) web.Response {
		return web.view('alpine', AttackData{[attack]})
	})
	expression := html.all_after('<div x-data="').all_before('"')
	assert html == '<div x-data="${expression}"></div><div x-data=\'${expression}\'></div><script>const data = ${expression};</script>'
	for ch in ['"', "'", '<', '>', '&'] {
		assert !expression.contains(ch), expression
	}
	literal := expression.trim_string_left('JSON.parse(`').trim_string_right('`)')
	assert !literal.contains('`') && !literal.contains('$')
}

struct InputPage {
	nickname ?string
	admin    bool
	guest    bool
}

fn test_none_prints_nothing_and_booleans_print_as_in_html() {
	root := views_root('none', {
		'input.html': '[{{ nickname }}][{{ admin }}][{{ guest }}]'
	})
	defer { os.rmdir_all(root) or {} }
	assert rendered(root, fn (mut r web.Request) web.Response {
		return web.view('input', InputPage{
			admin: true
		})
	}) == '[][true][false]'
}

struct Note {
	note string
}

fn test_the_escape_filter_escapes_as_printing_does() {
	root := views_root('escape', {
		'note.html': '<p title="{{ note }}">{{ note|e }}</p>'
	})
	defer { os.rmdir_all(root) or {} }
	escaped := 'a/b&#039;s &quot;&lt;c&gt;&quot;'
	assert rendered(root, fn (mut r web.Request) web.Response {
		return web.view('note', Note{'a/b\'s "<c>"'})
	}) == '<p title="${escaped}">${escaped}</p>'
}

fn test_view_data_may_share_a_helpers_name() {
	root := views_root('shadow', {
		'link.html':     '<a href="{{ url }}">Docs</a>'
		'both.html':     '{{ url }} {{ url("/") }}'
		'checkout.html': '{{ error("email") }}'
	})
	defer { os.rmdir_all(root) or {} }
	assert rendered(root, fn (mut r web.Request) web.Response {
		return web.view('link', {
			'url': 'https://example.com'
		})
	}) == '<a href="https://example.com">Docs</a>'
	assert rendered(root, fn (mut r web.Request) web.Response {
		return web.view('both', {
			'url': 'https://example.com'
		})
	}).contains('`url` is view data here, which hides the `url()` helper')
	assert rendered(root, fn (mut r web.Request) web.Response {
		return web.view('checkout', {
			'error': 'Payment failed'
		})
	}).contains('`error` is view data here, which hides the `error()` helper')
}

fn test_template_errors_name_the_file_and_line() {
	root := views_root('template_errors', {
		'layouts/base.html': '<main>\n{% block content %}{% endblock %}\n{{ footer }}</main>'
		'page.html':         '{% extends "layouts.base" %}{% block content %}Hi{% endblock %}'
		'notes.html':        'Caf\xe9'
		'includes.html':     '{% include "notes" %}'
	})
	defer { os.rmdir_all(root) or {} }
	layout_path := os.join_path(root, 'resources', 'views', 'layouts', 'base.html')
	c := view_client(root, true, fn (mut r web.Request) web.Response {
		return web.view(r.query_value('name'), web.nothing)
	})
	c.get('/page?name=page').assert_status(500).assert_see('${layout_path}:3)')
	c.get('/page?name=includes').assert_status(500).assert_see('the view `notes` can&#39;t be read')
}

fn test_views_read_the_session() {
	root := views_root('session', {
		'status.html': '{% if session("status") %}[{{ session("status") }}]{% endif %}{{ session("missing") }}'
	})
	defer { os.rmdir_all(root) or {} }
	c := new(laravel.Options{
		root:   root
		env:    {
			'APP_KEY': view_test_key
		}
		routes: laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.get('/status', fn (mut r web.Request) web.Response {
					return web.view('status', web.nothing)
				})
				route.post('/save', fn (mut r web.Request) web.Response {
					return web.redirect('/status').with('status', 'Saved!')
				})
			}
		}
	}, Setup{})
	// The client follows the redirect to the page that shows the flash.
	assert c.post('/save', {}).assert_redirect('/status').body() == '[Saved!]'
	assert c.get('/status').body() == ''
}

fn test_tests_see_which_view_rendered_with_what() {
	root := views_root('assertions', {
		'users/index.html': '{% for user in users %}{{ user }}{% endfor %}'
	})
	defer { os.rmdir_all(root) or {} }
	c := view_client(root, false, fn (mut r web.Request) web.Response {
		return web.view('users.index', UsersPage{
			users: ['Taylor', 'Abigail']
		})
	})
	c.get('/page').assert_view_is('users.index').assert_view_has('users.0', 'Taylor').assert_view_has('users',
		['Taylor', 'Abigail']).assert_view_present('users.1').assert_view_missing('users.2').assert_view_missing('title').assert_view_where('users',
		fn (v jinja.Value) bool {
		return (v.len() or { 0 }) == 2
	})
}

fn test_markup_is_displayed_as_it_is() {
	root := views_root('markup', {
		'post.html': '<h1>{{ title }}</h1>{{ body }}'
	})
	defer { os.rmdir_all(root) or {} }
	assert rendered(root, fn (mut r web.Request) web.Response {
		return web.view('post', {
			'title': '<Hello>'
			'body':  'plain'
		}).with_html('body', '<p>Hi</p>')
	}) == '<h1>&lt;Hello&gt;</h1><p>Hi</p>'
}

fn test_the_views_data_takes_the_place_of_shared_data() {
	root := views_root('shared', {
		'page.html': '{{ app_name }}|{{ support }}|{{ team }}|{{ title }}'
	})
	defer { os.rmdir_all(root) or {} }
	c := new(laravel.Options{
		root:       root
		env:        {
			'APP_NAME': 'Laravel'
		}
		with_views: fn (mut v view.Config, _ &config.Config) {
			v.share('support', 'help@example.com')
			v.share('team', 'Everyone')
			v.share('title', 'Shared')
		}
		routes:     laravel.Routes{
			api: fn (mut route routing.Router, _ &config.Config) {
				route.get('/page', fn (mut r web.Request) web.Response {
					view.share(mut r, 'team', 'Core')
					view.share(mut r, 'title', 'Request')
					return web.view('page', {
						'title': 'Own'
					})
				})
			}
		}
	}, Setup{})
	assert c.get('/api/page').body() == 'Laravel|help@example.com|Core|Own'
}

fn test_configured_filters_and_functions_render() {
	root := views_root('configure', {
		'price.html': '{{ cents|money }} {{ year() }}'
	})
	defer { os.rmdir_all(root) or {} }
	c := new(laravel.Options{
		root:       root
		with_views: fn (mut v view.Config, _ &config.Config) {
			v.jinja(fn (mut env jinja.Environment) {
				env.add_filter('money', fn (mut state jinja.State, args []jinja.Value) !jinja.Value {
					cents := args[0].as_i64() or { 0 }
					return jinja.from_str('$${cents / 100}.${cents % 100:02}')
				})
				env.add_function('year', fn (mut state jinja.State, args []jinja.Value) !jinja.Value {
					return jinja.from_i64(2026)
				})
			})
		}
		routes:     laravel.Routes{
			api: fn (mut route routing.Router, _ &config.Config) {
				route.get('/page', fn (mut r web.Request) web.Response {
					return web.view('price', {
						'cents': 1234
					})
				})
			}
		}
	}, Setup{})
	assert c.get('/api/page').body() == '$12.34 2026'
}

fn test_error_pages_are_the_applications_views_when_it_has_them() {
	root := views_root('error_views', {
		'errors/404.html': '<h1>{{ status }}: {{ message }}</h1>'
		'errors/5xx.html': '<h1>Down: {{ title }}</h1>'
	})
	defer { os.rmdir_all(root) or {} }
	c := new(laravel.Options{
		root:   root
		// Outside debug mode, where errors render the application's views.
		env:    {
			'APP_DEBUG': 'false'
		}
		routes: laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.get('/missing', fn (mut r web.Request) web.Response {
					return web.abort(404)
				})
				route.get('/broken', fn (mut r web.Request) web.Response {
					return web.abort(503)
				})
				route.get('/teapot', fn (mut r web.Request) web.Response {
					return web.abort(418)
				})
			}
		}
	}, Setup{})
	c.get('/missing').assert_status(404).assert_see('<h1>404: Not Found</h1>')
	c.get('/broken').assert_status(503).assert_see('<h1>Down: Service Unavailable</h1>')
	c.get('/teapot').assert_status(418).assert_dont_see('<h1>')
}

fn test_views_in_namespaces_can_be_overridden() {
	root := views_root('namespaces', {
		'vendor/billing/invoice.html': 'Own invoice'
	})
	defer { os.rmdir_all(root) or {} }
	c := new(laravel.Options{
		root:       root
		with_views: fn (mut v view.Config, _ &config.Config) {
			v.namespace('billing', view.Embedded{
				dir:   '/nowhere/billing'
				files: {
					'invoice.html': 'Package invoice'
					'receipt.html': 'Package receipt {% include "billing::invoice" %}'
				}
			})
		}
		routes:     laravel.Routes{
			api: fn (mut route routing.Router, _ &config.Config) {
				route.get('/page', fn (mut r web.Request) web.Response {
					return web.view(r.query_value('name'), web.nothing)
				})
			}
		}
	}, Setup{})
	assert c.get('/api/page?name=billing::receipt').body() == 'Package receipt Own invoice'
	assert view.exists(c.context(), 'billing::invoice')
	assert !view.exists(c.context(), 'billing::missing')
	assert !view.exists(c.context(), 'other::invoice')
}

struct When {
	when jinja.Value
}

fn date_client(name string) (&Client, string) {
	root := views_root('dates_${name}', {
		'date.html':               '{{ when|date }}'
		'formatted.html':          '{{ when|date("%b %-d, %Y %H:%M") }}'
		'elsewhere.html':          '{{ when|date("%H:%M %Z", tz="Asia/Tokyo") }}'
		'for_humans.html':         '{{ when|for_humans }}'
		'compact_for_humans.html': '{{ when|compact_for_humans }}'
	})
	c := new(laravel.Options{
		root:   root
		env:    {
			'APP_DEBUG': 'true'
		}
		routes: laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.get('/{name}', fn (mut r web.Request) web.Response {
					when := jinja.from_json(r.query_value('when')) or { return web.fail(err) }
					return web.view(r.path_value('name'), When{when})
				})
			}
		}
	}, Setup{})
	return c, root
}

fn render_date(c &Client, name string, when string) string {
	return c.get('/${name}?when=${urllib.query_escape(when)}').body()
}

fn test_dates_default_to_utc_and_allow_explicit_display_conversion() {
	c, root := date_client('utc')
	defer { os.rmdir_all(root) or {} }
	late := '"2026-10-06T02:30:00Z"'
	assert render_date(c, 'date', late) == 'October 6, 2026'
	assert render_date(c, 'formatted', late) == 'Oct 6, 2026 02:30'
	assert render_date(c, 'elsewhere', late) == '11:30 JST'
}

fn test_dates_come_as_timestamps_dates_or_unix_seconds() {
	c, root := date_client('forms')
	defer { os.rmdir_all(root) or {} }
	for when in ['"2026-10-05T14:30:00+02:00"', '"2026-10-05T12:30:00-00:00[UTC]"',
		'"2026-10-05T12:30:00"', '"2026-10-05"', '1791210600'] {
		assert render_date(c, 'date', when) == 'October 5, 2026', when
	}
	assert render_date(c, 'date', 'null') == ''
	assert render_date(c, 'date', '"yesterday"').contains('`date` can&#39;t read `yesterday` as a date')
}

fn test_for_humans_is_relative_to_the_applications_time() {
	c, root := date_client('humans')
	defer { os.rmdir_all(root) or {} }
	c.travel_to(time.unix(1791210600 + 180))
	assert render_date(c, 'for_humans', '1791210600') == '3 minutes ago'
	c.travel(2 * 24 * time.hour)
	assert render_date(c, 'for_humans', '1791210600') == '2 days ago'
	c.travel_to(time.new(year: 2026, month: 10, day: 5, hour: 18))
	for when, want in {
		'"2026-10-05"':          'today'
		'"2026-10-04"':          '1 day ago'
		'"2026-10-20"':          'in 2 weeks'
		'"2026-10-05T12:00:00"': '6 hours ago'
	} {
		assert render_date(c, 'for_humans', when) == want, when
	}
}

fn test_compact_for_humans_renders_timestamps_and_calendar_dates() {
	c, root := date_client('compact')
	defer { os.rmdir_all(root) or {} }
	c.travel_to(time.new(year: 2026, month: 10, day: 5, hour: 18))
	for when, want in {
		'"2026-10-05T17:55:30Z"': '4m ago'
		'"2026-10-05T20:45:00Z"': 'in 2h'
		'"2026-10-05"':           'today'
		'"2026-10-20"':           'in 2w'
		'null':                   ''
	} {
		assert render_date(c, 'compact_for_humans', when) == want, when
	}
}

fn test_view_routes_render_a_view_with_its_data() {
	root := views_root('view_route', {
		'about.html': '<h1>About {{ company }}{{ suffix }}</h1>'
	})
	defer { os.rmdir_all(root) or {} }
	c := new(laravel.Options{
		root:       root
		with_views: fn (mut v view.Config, _ &config.Config) {
			v.share('company', 'Laravel')
		}
		routes:     laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.view('/about', 'about', {
					'suffix': '!'
				})
				route.view('/missing', 'missing', web.nothing)
			}
		}
	}, Setup{})
	c.get('/about').assert_ok().assert_view_is('about').assert_see('<h1>About Laravel!</h1>')
	c.post('/about', {}).assert_status(405)
	c.get('/missing').assert_status(500)
}

struct ProfileForm {
	email    string
	password string
}

fn (f &ProfileForm) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.email, rule.required), rule.field(&f.password,
		rule.required))
}

fn test_old_input_fills_forms_again_without_passwords() {
	root := views_root('old_input', {
		'profile.html': '[{{ old("email", "fallback") }}][{{ old("password") }}][{{ old("missing", "x") }}][{{ error("password") }}]'
	})
	defer { os.rmdir_all(root) or {} }
	c := new(laravel.Options{
		root:   root
		env:    {
			'APP_KEY': view_test_key
		}
		routes: laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.get('/profile', fn (mut r web.Request) web.Response {
					return web.view('profile', web.nothing)
				})
				route.post('/profile', fn (mut r web.Request) web.Response {
					r.validate[ProfileForm]() or { return web.fail(err) }
					return web.redirect('/profile')
				})
			}
		}
	}, Setup{})
	assert c.get('/profile').body() == '[fallback][None][x][None]'.replace('None', '')
	res := c.with_header('Referer', 'http://localhost/profile').post('/profile', {
		'email':    'taylor@example.com'
		'password': ''
	})
	// The client follows the redirect back to the form, which reads the old input.
	assert res.assert_redirect('/profile').body() == '[taylor@example.com][][x][The password field is required.]'
}

const button_component = '{% macro button(variant="primary", attrs={}) -%}<button {{ attributes(attrs).merge(type="button", class=["btn", {"btn-primary": variant == "primary", "btn-ghost": variant == "ghost"}]) }}>{{ caller() }}</button>{%- endmacro %}'

fn test_safe_attributes_are_markup_that_cant_end_the_attribute() {
	root := views_root('attributes_safe', {
		'link.html': '<a {{ attributes({"title": title, "data-html": html|safe, "data-attack": attack|safe}) }}></a>'
	})
	defer { os.rmdir_all(root) or {} }
	assert rendered(root, fn (mut r web.Request) web.Response {
		return web.view('link', {
			'title':  '<b>'
			'html':   'a&amp;b'
			'attack': 'x" onclick="alert(1)'
		})
	}) == '<a title="&lt;b&gt;" data-html="a&amp;b" data-attack="x&quot; onclick=&quot;alert(1)"></a>'
}

fn test_attributes_pass_through_components_and_can_be_picked() {
	root := views_root('attributes_methods', {
		'components/button.html':      button_component
		'components/icon_button.html': '{% from "components.button" import button %}{% macro icon_button(icon, attrs={}) -%}{% set attrs = attributes(attrs).merge({"aria-label": icon}, class="icon-button") %}{% call button(attrs=attrs.except("id")) %}<i class="icon-{{ icon }}"></i>{% endcall %}<span {{ attrs.only(["id"]) }}></span>{%- endmacro %}'
		'page.html':                   '{% from "components.icon_button" import icon_button %}{{ icon_button("trash", attrs={"id": "delete", "class": "ml-2"}) }}|{% set attrs = attributes({"id": "a", "hidden": true}) %}{{ attrs.has("id") }} {{ attrs.has("class") }} {{ attrs.get("id") }} {{ attrs.get("hidden") }} [{{ attrs.get("title") }}]|{% if attributes() %}some{% else %}none{% endif %} [{{ attributes(none) }}] [{{ attributes({"class": ["a", none, {"b": false}]})|e }}]'
	})
	defer { os.rmdir_all(root) or {} }
	assert rendered(root, fn (mut r web.Request) web.Response {
		return web.view('page', web.nothing)
	}) == '<button type="button" class="btn btn-primary icon-button ml-2" aria-label="trash"><i class="icon-trash"></i></button><span id="delete"></span>|true false a true []|none [] [class="a"]'
}

fn test_attributes_that_cant_be_displayed_are_template_errors() {
	root := views_root('attributes_errors', {
		'name.html':  '<a {{ attributes({"x onclick": "1"}) }}>'
		'list.html':  '<a {{ attributes({"title": ["a"]}) }}>'
		'plain.html': '<a {{ attributes("title") }}>'
	})
	defer { os.rmdir_all(root) or {} }
	c := view_client(root, true, fn (mut r web.Request) web.Response {
		return web.view(r.query_value('name'), web.nothing)
	})
	for name, message in {
		'name':  '`x onclick` isn&#39;t a valid attribute name'
		'list':  'the attribute `title` is a sequence: only `class` may be a list or map'
		'plain': 'attributes are a map of names and values, not string'
	} {
		c.get('/page?name=${name}').assert_status(500).assert_see(message)
	}
}

struct ShipOrder {
	id       int
	customer string
	can_ship bool
}

struct OrderPage {
	order ShipOrder
	label string
}

fn test_the_component_attribute_guide_is_accurate() {
	root := views_root('attributes_guide', {
		'components/button.html': '{% macro button(variant="primary", attrs={}) -%}
    <button {{ attributes(attrs).merge(type="button", class=["btn", {"btn-primary": variant == "primary", "btn-ghost": variant == "ghost"}]) }}>
        {{ caller() }}
    </button>
{%- endmacro %}

{% macro icon_button(icon, attrs={}) -%}
    {% call button(attrs=attributes(attrs).merge({"aria-label": icon}, class="icon-button")) %}
        <i class="icon-{{ icon }}"></i>
    {% endcall %}
{%- endmacro %}'
		'order.html':             '{% from "components.button" import button, icon_button %}

{% call button(variant="ghost", attrs={
    "class": "mr-2",
    "type": "submit",
    "data-order": order.id,
    "title": "Ship to " ~ order.customer,
    "disabled": not order.can_ship,
    "hidden": order.hidden,
}) %}
    Ship order
{% endcall %}
{{ icon_button("trash", attrs={"class": "ml-2"}) }}
{% call button(attrs={
    "title": "Tom &amp; Jerry"|safe,
    "data-label": ("&times; " ~ label)|safe,
    "data-unmarked": "&times; " ~ label|safe,
}) %}
    Close
{% endcall %}'
	})
	defer { os.rmdir_all(root) or {} }
	html := rendered(root, fn (mut r web.Request) web.Response {
		return web.view('order', OrderPage{
			order: ShipOrder{
				id:       42
				customer: "O'Brien & Sons"
			}
			label: 'Close'
		})
	})
	assert html.fields().join(' ') == '<button type="submit" class="btn btn-ghost mr-2" data-order="42" title="Ship to O&#039;Brien &amp; Sons" disabled> Ship order </button> <button type="button" class="btn btn-primary icon-button ml-2" aria-label="trash"> <i class="icon-trash"></i> </button> <button type="button" class="btn btn-primary" title="Tom &amp; Jerry" data-label="&times; Close" data-unmarked="&amp;times; Close"> Close </button>'
}

fn test_vite_tags_carry_the_requests_csp_nonce() {
	root := views_root('vite', {
		'page.html': '{{ vite("resources/js/app.tsx") }}|{{ vite(["resources/js/app.tsx"]) }}|<script nonce="{{ csp_nonce() }}">ok()</script>'
	})
	defer { os.rmdir_all(root) or {} }
	os.mkdir_all(os.join_path(root, 'public', 'build', '.vite')) or { panic(err) }
	os.write_file(os.join_path(root, 'public', 'build', '.vite', 'manifest.json'), '{"resources/js/app.tsx": {"file": "assets/app-1a2b.js", "css": ["assets/app-3c4d.css"]}}') or {
		panic(err)
	}
	c := view_client(root, false, fn (mut r web.Request) web.Response {
		nonce := r.query_value('nonce')
		if nonce != '' {
			view.use_csp_nonce(mut r, nonce)
		}
		return web.view('page', web.nothing)
	})
	plain := c.get('/page').assert_ok().body()
	parts := plain.split('|')
	assert parts[0] == parts[1]
	assert parts[0].contains('<link rel="stylesheet" href="/build/assets/app-3c4d.css">'), plain
	assert parts[0].contains('<script type="module" src="/build/assets/app-1a2b.js"></script>'), plain
	assert parts[2] == '<script nonce="">ok()</script>'
	with_nonce := c.get('/page?nonce=n0nce').assert_ok().body()
	assert with_nonce.contains('<script type="module" src="/build/assets/app-1a2b.js" nonce="n0nce"></script>'), with_nonce
	assert with_nonce.contains('<script nonce="n0nce">ok()</script>'), with_nonce
}
