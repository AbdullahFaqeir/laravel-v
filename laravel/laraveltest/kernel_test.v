// Tests for the kernel, through the same client applications use.
module laraveltest

import context
import os
import laravel
import laravel.config
import laravel.console
import laravel.crypt
import laravel.foundation
import laravel.routing
import laravel.urls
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

fn services_from(ctx context.Context) &Services {
	return laravel.services_of[Services](ctx) or { panic('no services') }
}

struct Hello {}

fn (h Hello) name() string {
	return 'hello'
}

fn (h Hello) description() string {
	return 'Say hello'
}

fn (h Hello) arguments() []console.Argument {
	return [console.Argument{
		name:        'NAME'
		description: 'Who to greet'
	}]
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
	}).name('home')
	route.get('/posts/{post}', fn (mut r web.Request) web.Response {
		id := r.path_int('post') or { return web.fail(err) }
		return web.json({
			'id': id
		})
	}).name('posts.show')
	route.put('/posts/{post}', fn (mut r web.Request) web.Response {
		return web.text('updated ${r.path_value('post')} to ${r.input('title')}')
	})
	route.post('/posts', fn (mut r web.Request) web.Response {
		return web.redirect_route('posts.show', {
			'post': r.input('id')
		})
	})
	route.get('/lost', fn (mut r web.Request) web.Response {
		return web.redirect_route('no.such.route', {})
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
		// the request itself is the context
		mut s := services_from(r)
		s.calls++
		return web.text('${s.billing.key}:${s.calls}')
	})
	route.post('/small', fn (mut r web.Request) web.Response {
		return web.text('ok ${r.body.len}')
	}).limits(web.Limits{ body: 16 })
	route.post('/raw', fn (mut r web.Request) web.Response {
		return web.text('ok ${r.body.len}')
	}).limits(web.Limits{ body: web.no_limit })
	route.get('/link', fn (mut r web.Request) web.Response {
		link := urls.route(r, 'posts.show', {
			'post': '42'
		}) or { return web.fail(err) }
		return web.text(link)
	})
}

fn api_routes(mut route routing.Router, _ &config.Config) {
	route.get('/version', fn (mut r web.Request) web.Response {
		return web.json({
			'laravel': laravel.version
		})
	})
	route.post('/echo', fn (mut r web.Request) web.Response {
		return web.json({
			'name': r.input('name')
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
		middleware: fn (mut m laravel.Middleware, _ &config.Config) {
			m.web << web.Middleware(Stamp{'web'})
			m.api << web.Middleware(Stamp{'api'})
		}
		commands:   [console.Command(Hello{})]
		services:   laravel.build_services(new_services)
		env:        {
			'APP_ENV':  'testing'
			'APP_NAME': 'Demo'
			'APP_URL':  'https://demo.test'
		}
	}
}

fn test_routes_groups_and_json() {
	c := new(options())
	c.get('/').assert_ok().assert_see('home').assert_header('X-Stamp', 'web')
	c.get_json('/api/version').assert_ok().assert_exact_json({
		'laravel': laravel.version
	}).assert_header('X-Stamp', 'api')
	c.get('/posts/7').assert_ok().assert_exact_json({
		'id': 7
	})
	c.get('/posts/7/').assert_ok()
	head := c.request('HEAD', '/posts/7').assert_ok()
	assert head.body() == ''
	c.post_json('/api/echo', {
		'name': 'Taylor'
	}).assert_ok().assert_exact_json({
		'name': 'Taylor'
	})
}

fn test_urls_and_route_redirects() {
	c := new(options())
	assert urls.route(c.context(), 'posts.show', {
		'post': '7'
	})! == 'https://demo.test/posts/7'
	c.get('/link').assert_ok().assert_see('https://demo.test/posts/42')
	c.post('/posts', {
		'id': '9'
	}).assert_redirect('https://demo.test/posts/9')
	// a redirect to a route that doesn't exist is a server error
	c.get('/lost').assert_status(500)
}

fn test_health_route_runs_before_middleware() {
	c := new(options())
	res := c.get('/up').assert_ok().assert_see('Application up')
	assert res.header('X-Stamp') == ''
}

fn test_request_ids() {
	c := new(options())
	generated := c.get('/').header('X-Request-Id')
	assert generated.len == 32
	assert c.get('/').header('X-Request-Id') != generated
	kept := c.request('GET', '/', headers: {
		'X-Request-Id': 'lb-12345'
	})
	assert kept.header('X-Request-Id') == 'lb-12345'
	// an ID that could forge a log line is replaced
	forged := c.request('GET', '/', headers: {
		'X-Request-Id': 'a b'
	})
	assert forged.header('X-Request-Id') != 'a b'
}

fn test_not_found_method_not_allowed_and_bad_params() {
	c := new(options())
	c.get('/missing').assert_not_found().assert_see('Not Found')
	c.get_json('/missing').assert_not_found().assert_exact_json({
		'message': 'Not Found'
	})
	c.request('DELETE', '/posts/1').assert_status(405).assert_header('Allow', 'GET, HEAD, PUT')
	c.get('/posts/hello').assert_not_found()
	c.get('/posts/%zz').assert_status(400)
}

fn test_api_routes_answer_errors_as_json_without_an_accept_header() {
	c := new(options())
	c.request('DELETE', '/api/version').assert_status(405).assert_exact_json({
		'message': 'Method Not Allowed'
	})
	c.request('POST', '/api/echo',
		headers: {
			'Content-Type': 'application/json'
		}
		body:    '{"name":'
	).assert_status(400).assert_exact_json({
		'message': 'The request body is not valid JSON.'
	})
}

fn test_request_limits() {
	c := new(options())
	big := 'x'.repeat(3 << 20)
	// the default body limit is 2 MiB
	c.request('POST', '/api/echo', body: big).assert_status(413).assert_exact_json({
		'message': 'The POST data is too large.'
	})
	c.request('POST', '/small', body: 'x'.repeat(16)).assert_ok().assert_see('ok 16')
	c.request('POST', '/small', body: 'x'.repeat(17)).assert_status(413)
	c.request('POST', '/raw', body: big).assert_ok()
	// a route without a limit lifts the server's cap
	assert c.app.table.largest_body() == 0
}

fn test_method_spoofing() {
	c := new(options())
	c.post('/posts/3', {
		'_method': 'PUT'
		'title':   'New title'
	}).assert_ok().assert_see('updated 3 to New title')
	c.request('POST', '/posts/3?_method=put').assert_ok().assert_see('updated 3')
	c.request('POST', '/posts/3', headers: {
		'X-HTTP-Method-Override': 'PUT'
	}).assert_ok()
	c.put('/posts/3', {
		'title': 'Direct'
	}).assert_ok().assert_see('updated 3 to Direct')
	c.delete('/posts/3').assert_status(405)
}

fn test_errors_hide_details_unless_debug() {
	c := new(laravel.Options{
		...options()
		env: {
			'APP_DEBUG': 'false'
		}
	})
	c.get('/boom').assert_status(500).assert_see('Server Error').assert_dont_see('index')
	c.get_json('/broken').assert_status(500).assert_exact_json({
		'message': 'Server Error'
	})
	c.get('/forbidden').assert_status(403).assert_see('Not your &lt;post&gt;')

	debug := new(options(), env: {
		'APP_DEBUG': 'true'
	})
	debug.get_json('/broken').assert_status(500).assert_exact_json({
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
			web: fn (mut route routing.Router, _ &config.Config) {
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
		assert msg.contains('GET /a/{x} and GET /a/{y} answer the same requests')
		return
	}
	assert false, 'expected startup to fail'
}

fn test_commands() {
	c := new(options())
	c.command('hello Taylor').assert_successful().assert_output_contains('Hello, Taylor, from Demo')
	c.command('hello "Taylor Otwell"').assert_successful().assert_output_contains('Hello, Taylor Otwell, from Demo')
	c.command('hello nobody').assert_failed()
	c.command('nope').assert_failed().assert_error_output_contains('unknown command `nope`')
	c.command('list').assert_successful().assert_output_contains('route:list')
	c.command('route:list').assert_successful().assert_output_contains('/api/version').assert_output_contains('posts.show')
	c.command_args(['serve', '--port=99999']).assert_failed()
}

fn test_public_files_and_root_discovery() {
	root := os.join_path(os.temp_dir(), 'lv_app_${os.getpid()}')
	os.mkdir_all(os.join_path(root, 'public', 'docs'))!
	os.mkdir_all(os.join_path(root, 'deep', 'er'))!
	defer {
		os.rmdir_all(root) or {}
	}
	os.write_file(os.join_path(root, 'v.mod'), "Module {\n\tname: 'x'\n}\n")!
	os.write_file(os.join_path(root, '.env'), 'APP_NAME="From Dotenv"\nLV_EXPORT_NEW=from_file\nLV_EXPORT_KEPT=from_file\n')!
	os.setenv('LV_EXPORT_KEPT', 'from_process', true)
	os.write_file(os.join_path(root, 'public', 'robots.txt'), 'User-agent: *\n')!
	os.write_file(os.join_path(root, 'public', 'docs', 'index.html'), '<h1>Docs</h1>')!
	os.write_file(os.join_path(root, 'secret.txt'), 'top secret')!

	c := new(laravel.Options{
		...options()
		root: root
		env:  {
			'APP_ENV': 'testing'
		}
	})
	assert c.app.config().app.name == 'From Dotenv'
	c.app.export_dotenv()
	assert os.getenv('LV_EXPORT_NEW') == 'from_file'
	assert os.getenv('LV_EXPORT_KEPT') == 'from_process'
	os.unsetenv('LV_EXPORT_NEW')
	os.unsetenv('LV_EXPORT_KEPT')
	c.get('/robots.txt').assert_ok().assert_see('User-agent').assert_header('Content-Type',
		'text/plain; charset=utf-8')
	// a directory answers with its index.html, behind a trailing slash
	c.get('/docs').assert_redirect('/docs/')
	c.get('/docs/').assert_ok().assert_see('<h1>Docs</h1>')
	// nothing outside public/ is ever served
	c.get('/../secret.txt').assert_not_found()
	c.get('/%2e%2e/secret.txt').assert_not_found()
	c.get('/docs/../../secret.txt').assert_not_found()
	// routes still win over files, and POST never reads a file
	c.request('POST', '/robots.txt').assert_not_found()

	// the root is found from a subdirectory by walking up to v.mod
	before := os.getwd()
	os.chdir(os.join_path(root, 'deep', 'er'))!
	found := laravel.find_root()
	os.chdir(before)!
	assert os.real_path(found) == os.real_path(root)
}

// Ported from the Go port's command_test.go: key:generate sets the key in
// .env.

fn key_app(dir string, key string) &Client {
	return new(laravel.Options{
		root:      dir
		configure: fn [key] (mut cfg config.Config, mut _ config.Env) {
			cfg.app.key = key
		}
	})
}

fn test_key_generate_sets_the_key_in_dotenv() {
	for name, t in {
		'replacing an empty key':     ['APP_NAME=Laravel\nAPP_KEY=\nAPP_ENV=local\n', '',
			'APP_NAME=Laravel\nAPP_KEY={key}\nAPP_ENV=local\n']
		'adding the line':            ['APP_NAME=Laravel', '', 'APP_NAME=Laravel\nAPP_KEY={key}\n']
		'starting from .env.example': ['', 'APP_KEY=\nMY_APP_KEY=kept\n',
			'APP_KEY={key}\nMY_APP_KEY=kept\n']
		'with no file':               ['', '', 'APP_KEY={key}\n']
	} {
		dir := os.join_path(os.vtmp_dir(), 'laravel_key_${os.getpid()}_${name.replace(' ', '_')}')
		os.mkdir_all(dir)!
		defer {
			os.rmdir_all(dir) or {}
		}
		if t[0] != '' {
			os.write_file(os.join_path(dir, '.env'), t[0])!
		}
		if t[1] != '' {
			os.write_file(os.join_path(dir, '.env.example'), t[1])!
		}
		c := key_app(dir, '')
		result := c.command('key:generate').assert_successful()
		assert result.stdout == '', name
		assert result.stderr.contains('Application key set.'), name
		key := config.from_env(mut config.read_env(dir)).app.key
		crypt.new(key, .aes_256_cbc)!
		assert os.read_file(os.join_path(dir, '.env'))! == t[2].replace('{key}', key), name
	}
}

fn test_key_generate_keeps_an_existing_key_unless_forced() {
	dir := os.join_path(os.vtmp_dir(), 'laravel_key_kept_${os.getpid()}')
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	env_file := os.join_path(dir, '.env')
	os.write_file(env_file, 'APP_KEY=base64:old\n')!
	c := key_app(dir, 'base64:old')
	c.command('key:generate').assert_failed().assert_error_output_contains('--force')
	shown := c.command('key:generate --show').assert_successful()
	assert shown.stdout.starts_with('base64:'), shown.stdout
	assert os.read_file(env_file)! == 'APP_KEY=base64:old\n'
	c.command('key:generate --force').assert_successful()
	assert os.read_file(env_file)! != 'APP_KEY=base64:old\n'
}
