// Tests for the kernel, through the same client applications use.
module laraveltest

import context
import laravel
import laravel.config
import laravel.console
import laravel.foundation
import laravel.routing
import laravel.web

struct Billing {
	key string
}

struct Services {
mut:
	billing Billing
	calls   int
}

fn new_services(env &config.Env, _ &foundation.App) Services {
	return Services{
		billing: Billing{
			key: env.string('STRIPE_KEY', '')
		}
	}
}

struct Hello {}

fn (h Hello) name() string {
	return 'hello'
}

fn (h Hello) description() string {
	return 'Say hello'
}

fn (h Hello) run(ctx context.Context, mut c console.Console) ! {
	who := if c.args.len > 0 { c.args[0] } else { 'world' }
	if who == 'nobody' {
		return error('nobody to greet')
	}
	app := foundation.app_from(ctx) or { return error('no app in context') }
	c.line('Hello, ${who}, from ${app.config.app.name}')
}

struct Stamp {
	value string
}

fn (s Stamp) handle(mut r web.Request, next web.Next) web.Response {
	return next(mut r).with_header('X-Stamp', s.value)
}

fn web_routes(mut route routing.Router, _ &config.Config) {
	route.get('/', fn (mut r web.Request) web.Response {
		return web.text('home')
	}).named('home')
	route.get('/posts/{post}', fn (mut r web.Request) web.Response {
		id := r.param_int('post') or { return web.fail(err) }
		return web.json({
			'id': id
		})
	}).named('posts.show')
	route.put('/posts/{post}', fn (mut r web.Request) web.Response {
		return web.text('updated ${r.param('post')} to ${r.input('title')}')
	})
	route.get('/boom', fn (mut r web.Request) web.Response {
		items := [1]
		return web.text(items[r.path.len].str())
	})
	route.get('/broken', fn (mut r web.Request) web.Response {
		return web.fail(error('database password is hunter2'))
	})
	route.get('/forbidden', fn (mut r web.Request) web.Response {
		return web.abort_with(403, 'Not your <post>')
	})
	route.get('/billing', fn (mut r web.Request) web.Response {
		mut s := laravel.services_of[Services](r.ctx) or { return web.abort(500) }
		s.calls++
		return web.text('${s.billing.key}:${s.calls}')
	})
}

fn api_routes(mut route routing.Router, _ &config.Config) {
	route.get('/version', fn (mut r web.Request) web.Response {
		return web.json({
			'laravel': laravel.version
		})
	})
}

fn options() laravel.Options {
	return laravel.Options{
		root:       '/nonexistent-laravel-root'
		routes:     laravel.Routes{
			web:    web_routes
			api:    api_routes
			health: '/up'
		}
		middleware: fn (mut m laravel.Middleware, cfg &config.Config) {
			m.web << web.Middleware(Stamp{'web'})
			m.api << web.Middleware(Stamp{'api'})
		}
		commands:   [console.Command(Hello{})]
		services:   laravel.build_services(new_services)
		env:        {
			'APP_ENV':  'testing'
			'APP_NAME': 'Demo'
		}
	}
}

fn test_routes_groups_and_json() {
	c := new(options())
	c.get('/').assert_ok().assert_see('home').assert_header('X-Stamp', 'web')
	c.get_json('/api/version').assert_ok().assert_json({
		'laravel': laravel.version
	}).assert_header('X-Stamp', 'api')
	c.get('/posts/7').assert_ok().assert_json({
		'id': 7
	})
	c.get('/posts/7/').assert_ok()
	head := c.request('HEAD', '/posts/7').assert_ok()
	assert head.body() == ''
	assert c.app.url('posts.show', {
		'post': '7'
	})! == '/posts/7'
}

fn test_health_route_runs_before_middleware() {
	c := new(options())
	res := c.get('/up').assert_ok().assert_see('Application up')
	assert res.header('X-Stamp') == ''
}

fn test_not_found_method_not_allowed_and_bad_params() {
	c := new(options())
	c.get('/missing').assert_not_found().assert_see('Not Found')
	c.get_json('/missing').assert_not_found().assert_json({
		'message': 'Not Found'
	})
	c.request('DELETE', '/posts/1').assert_status(405).assert_header('Allow', 'GET, PUT, HEAD')
	c.get('/posts/hello').assert_not_found()
}

fn test_method_spoofing() {
	c := new(options())
	c.post('/posts/3', {
		'_method': 'PUT'
		'title':   'New title'
	}).assert_ok().assert_see('updated 3 to New title')
}

fn test_errors_hide_details_unless_debug() {
	c := new(options())
	c.get('/boom').assert_status(500).assert_see('Server Error').assert_dont_see('index')
	c.get_json('/broken').assert_status(500).assert_json({
		'message': 'Server Error'
	})
	c.get('/forbidden').assert_status(403).assert_see('Not your &lt;post&gt;')

	debug := new(options(), env: {
		'APP_DEBUG': 'true'
	})
	debug.get_json('/broken').assert_status(500).assert_json({
		'message': 'database password is hunter2'
		'error':   'MessageError'
	})
	// the app keeps serving after a panic
	c.get('/').assert_ok()
}

fn test_services_are_built_once_per_app() {
	a := new(options(), env: {
		'STRIPE_KEY': 'sk_a'
	})
	b := new(options(), env: {
		'STRIPE_KEY': 'sk_b'
	})
	a.get('/billing').assert_see('sk_a:1')
	a.get('/billing').assert_see('sk_a:2')
	b.get('/billing').assert_see('sk_b:1')
}

fn test_startup_problems_are_reported_together() {
	opts := laravel.Options{
		...options()
		routes: laravel.Routes{
			web: fn (mut route routing.Router, cfg &config.Config) {
				route.get('/a/{x}', fn (mut r web.Request) web.Response {
					return web.text('')
				})
				route.get('/a/{y}', fn (mut r web.Request) web.Response {
					return web.text('')
				})
			}
		}
		env:    {
			'APP_DEBUG':   'maybe'
			'SERVER_PORT': 'abc'
		}
	}
	laravel.new(opts) or {
		msg := err.msg()
		assert msg.contains('APP_DEBUG is set to "maybe"')
		assert msg.contains('SERVER_PORT is set to "abc"')
		assert msg.contains('GET /a/{y} conflicts with GET /a/{x}')
		return
	}
	assert false, 'expected startup to fail'
}

fn test_commands() {
	c := new(options())
	c.command('hello', 'Taylor').assert_successful().assert_output_contains('Hello, Taylor, from Demo')
	c.command('hello', 'nobody').assert_failed()
	c.command('nope').assert_failed()
	c.command('list').assert_successful().assert_output_contains('route:list')
	c.command('route:list').assert_successful().assert_output_contains('/api/version')
}
