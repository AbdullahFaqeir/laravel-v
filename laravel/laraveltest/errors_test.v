// The error hooks of Options.errors and a provider's app.errors, as the
// Go port's tests of web.Errors, of a package's Errors and of
// laravel.Report check them.
module laraveltest

import context
import laravel
import sync
import laravel.config
import laravel.console
import laravel.db
import laravel.db.sqlite
import laravel.log
import laravel.queue
import laravel.routing
import laravel.validation
import laravel.web

const errors_test_key = 'base64:AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE='

// Lines is what a test writes down: log text, or what a hook saw.
@[heap]
struct Lines {
mut:
	mu    &sync.Mutex = sync.new_mutex()
	items []string
}

fn (mut l Lines) write(buf []u8) !int {
	l.add(buf.bytestr())
	return buf.len
}

fn (mut l Lines) add(line string) {
	l.mu.lock()
	l.items << line
	l.mu.unlock()
}

fn (mut l Lines) all() []string {
	l.mu.lock()
	defer {
		l.mu.unlock()
	}
	return l.items.clone()
}

fn (mut l Lines) text() string {
	return l.all().join('')
}

fn logged_options(logs &Lines) laravel.Options {
	// Outside debug mode, as the Go port's kernel tests run.
	return laravel.Options{
		root:   '/nonexistent-laravel-root'
		env:    {
			'APP_DEBUG': 'false'
		}
		logger: log.new(log.new_context_handler(log.new_text_handler(logs)))
	}
}

fn declined(err IError) bool {
	return err.msg().contains('the card was declined')
}

fn test_the_report_hook_sees_the_server_errors_that_arent_ignored() {
	mut logs := &Lines{}
	mut reported := &Lines{}
	c := new(laravel.Options{
		...logged_options(logs)
		errors: web.Errors{
			ignore: declined
			report: fn [mut reported] (ctx context.Context, err IError) {
				reported.add('${err.msg()} request_id=${log.request_id(ctx) != ''}')
			}
		}
		routes: laravel.Routes{
			api: fn (mut route routing.Router, _ &config.Config) {
				route.get('/broken', fn (mut _ web.Request) web.Response {
					return web.fail(error('the database password is hunter2'))
				})
				route.get('/declined', fn (mut _ web.Request) web.Response {
					return web.fail(error('the card was declined'))
				})
				route.get('/missing', fn (mut _ web.Request) web.Response {
					return web.abort(404)
				})
				route.get('/later', fn (mut _ web.Request) web.Response {
					return web.abort_with(503, 'Back at noon.')
				})
			}
		}
	}, Setup{})

	c.get_json('/api/broken').assert_status(500).assert_see('Server Error').assert_dont_see('hunter2')
	c.get_json('/api/declined').assert_status(500)
	c.get('/api/missing').assert_not_found()
	c.get('/api/later').assert_status(503)

	assert reported.all() == ['the database password is hunter2 request_id=true']
	text := logs.text()
	assert text.contains('hunter2') && text.contains('request_id='), "the error wasn't logged with its request ID:\n${text}"
	assert !text.contains('declined'), 'an ignored error was logged:\n${text}'
}

fn test_error_hooks_render_and_wrap_responses() {
	c := new(laravel.Options{
		root:   '/nonexistent-laravel-root'
		errors: web.Errors{
			render:  fn (_ &web.Request, err IError) ?web.Response {
				if web.status_of(err) == 410 {
					return web.text('It left.').with_status(410)
				}
				return none
			}
			respond: fn (_ &web.Request, res web.Response, _ IError) ?web.Response {
				return res.with_header('X-Error', 'yes')
			}
		}
		routes: laravel.Routes{
			api: fn (mut route routing.Router, _ &config.Config) {
				route.get('/', fn (mut r web.Request) web.Response {
					return web.abort(r.query_value('status').int())
				})
			}
		}
	}, Setup{})

	c.get('/api/?status=410').assert_status(410).assert_header('X-Error', 'yes').assert_see('It left.')
	c.get('/api/?status=404').assert_not_found().assert_header('X-Error', 'yes').assert_see('Not Found')
}

// old_input_options is an application whose web route /invalid
// fails with invalid input, whose /with-input goes back with the input,
// and whose /old shows the old input at the paths its keys list.
fn old_input_options(dont_flash []string) laravel.Options {
	return laravel.Options{
		root:   '/nonexistent-laravel-root'
		env:    {
			'APP_KEY': errors_test_key
		}
		errors: web.Errors{
			dont_flash: dont_flash
		}
		routes: laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.post('/invalid', fn (mut _ web.Request) web.Response {
					return web.fail(web.InputError{
						fields: [
							validation.FieldError{
								field:    'name'
								messages: ['Taken.']
							},
						]
					})
				})
				route.post('/with-input', fn (mut _ web.Request) web.Response {
					return web.back().with_input()
				})
				route.get('/old', fn (mut r web.Request) web.Response {
					mut s := r.session()
					mut parts := []string{}
					for key in r.query_value('keys').split(',') {
						v := s.old_input(key) or {
							parts << '${key}=none'
							continue
						}
						parts << '${key}=${v.str()}'
					}
					return web.text(parts.join(' '))
				})
			}
		}
	}
}

fn test_dont_flash_keeps_fields_out_of_old_input() {
	for path in ['/invalid', '/with-input'] {
		c := new(old_input_options(['card.number']), Setup{}).without_redirects()
		c.with_header('Sec-Fetch-Site', 'same-origin').post(path, {
			'name':         'Taylor'
			'card[number]': '4242'
			'card[name]':   'T. Otwell'
			'password':     'secret'
		}).assert_status(302)
		c.get('/old?keys=name,card.name,card.number,password').assert_see('name=Taylor card.name=T. Otwell card.number=none password=none')
	}
}

fn test_dont_flash_handles_lists_wildcards_and_nested_passwords() {
	for path in ['/invalid', '/with-input'] {
		c := new(old_input_options(['cards.0.number', 'cards.*.cvv', 'tokens.*']), Setup{}).without_redirects()
		c.with_header('Sec-Fetch-Site', 'same-origin').post(path, {
			'user[email]':                 'taylor@laravel.com'
			'user[password]':              'secret-nested'
			'user[password_confirmation]': 'secret-nested'
			'user[current_password]':      'old-secret'
			'users[0][name]':              'Alice'
			'users[0][password]':          'alice-pass'
			'cards[0][number]':            '4111'
			'cards[0][cvv]':               '123'
			'cards[0][brand]':             'visa'
			'cards[1][number]':            '5500'
			'cards[1][cvv]':               '456'
			'cards[1][brand]':             'mastercard'
			'tokens[0]':                   'tok-a'
			'tokens[1]':                   'tok-b'
		}).assert_status(302)
		c.get('/old?keys=user.email,users.0.name,cards.0.brand,cards.1.number,cards.1.brand').assert_see('user.email=taylor@laravel.com users.0.name=Alice cards.0.brand=visa cards.1.number=5500 cards.1.brand=mastercard')
		excluded := ['user.password', 'user.password_confirmation', 'user.current_password',
			'users.0.password', 'cards.0.number', 'cards.0.cvv', 'cards.1.cvv', 'tokens.0', 'tokens.1']
		c.get('/old?keys=${excluded.join(',')}').assert_see(excluded.map('${it}=none').join(' '))
	}
}

fn errors_package(name string, hooks web.Errors) laravel.ServiceProvider {
	return laravel.ServiceProvider{
		name:     name
		register: fn [hooks] (mut app laravel.Registrar) {
			app.errors(hooks)
		}
	}
}

fn test_a_providers_errors_apply_before_the_applications() {
	mut reports := &Lines{}
	billing := errors_package('billing', web.Errors{
		ignore:  declined
		report:  fn [mut reports] (_ context.Context, _ IError) {
			reports.add('package')
		}
		render:  fn (_ &web.Request, err IError) ?web.Response {
			if declined(err) {
				return web.text('declined by the package').with_status(402)
			}
			return none
		}
		respond: fn (_ &web.Request, res web.Response, _ IError) ?web.Response {
			return res.with_header('X-Handled-By', 'package')
		}
	})
	c := new(laravel.Options{
		root:      '/nonexistent-laravel-root'
		providers: [billing]
		routes:    laravel.Routes{
			api: fn (mut route routing.Router, _ &config.Config) {
				route.get('/checkout', fn (mut _ web.Request) web.Response {
					return web.fail(error('the card was declined'))
				})
				route.get('/renew', fn (mut _ web.Request) web.Response {
					return web.fail(error('renewing: the card was declined'))
				})
				route.get('/broken', fn (mut _ web.Request) web.Response {
					return web.fail(error('broken'))
				})
			}
		}
		errors:    web.Errors{
			report:  fn [mut reports] (_ context.Context, _ IError) {
				reports.add('application')
			}
			render:  fn (r &web.Request, _ IError) ?web.Response {
				if r.path == '/api/renew' {
					return web.text('declined by the application').with_status(402)
				}
				return none
			}
			respond: fn (_ &web.Request, res web.Response, _ IError) ?web.Response {
				return res.with_header('X-Handled-By', res.header.get_custom('X-Handled-By') or {
					''
				} + ', application')
			}
		}
	}, Setup{})

	c.get('/api/checkout').assert_status(402).assert_see('declined by the package').assert_header('X-Handled-By',
		'package, application')
	assert reports.all().len == 0, 'an ignored error was reported'
	c.get('/api/renew').assert_see('declined by the application')
	c.get('/api/broken').assert_status(500)

	assert reports.all() == ['package', 'application'], 'the report hooks ran ${reports.all()}, want them for the one error that isn\'t ignored'
}

fn test_a_providers_respond_returning_none_keeps_the_response_for_later_hooks() {
	first := errors_package('first', web.Errors{
		respond: fn (_ &web.Request, res web.Response, _ IError) ?web.Response {
			return res.with_header('X-First', 'yes')
		}
	})
	passthrough := errors_package('passthrough', web.Errors{
		respond: fn (_ &web.Request, _ web.Response, _ IError) ?web.Response {
			return none
		}
	})
	c := new(laravel.Options{
		root:      '/nonexistent-laravel-root'
		providers: [first, passthrough]
		routes:    laravel.Routes{
			api: fn (mut route routing.Router, _ &config.Config) {
				route.get('/boom', fn (mut _ web.Request) web.Response {
					return web.abort(404)
				})
			}
		}
		errors:    web.Errors{
			respond: fn (_ &web.Request, res web.Response, _ IError) ?web.Response {
				return res.with_header('X-App', 'yes')
			}
		}
	}, Setup{})

	c.get('/api/boom').assert_not_found().assert_header('X-First', 'yes').assert_header('X-App',
		'yes')
}

struct FailingCommand {}

fn (f FailingCommand) name() string {
	return 'reports:send'
}

fn (f FailingCommand) description() string {
	return 'Send the reports'
}

fn (f FailingCommand) run(ctx context.Context, mut c console.Console) ! {
	return error('the report service is down')
}

struct FailingJob {
	what string
}

fn (j FailingJob) handle(_ context.Context) ! {
	return error('${j.what} failed')
}

fn test_report_reaches_the_hook_from_a_job_a_command_and_background_work() {
	mut logs := &Lines{}
	mut reported := &Lines{}
	c := new(laravel.Options{
		...logged_options(logs)
		env:        {
			'QUEUE_CONNECTION': 'database'
		}
		drivers:    [sqlite.driver]
		jobs:       [queue.job[FailingJob]()]
		migrations: [
			db.Migration{
				name: '0001_01_01_000002_create_jobs_table'
				run:  queue.create_tables
			},
		]
		commands:   [console.Command(FailingCommand{})]
		errors:     web.Errors{
			report: fn [mut reported] (_ context.Context, err IError) {
				reported.add(err.msg())
			}
		}
	}, refresh_database: true)
	ctx := c.context()

	laravel.report(ctx, error('the search index is down'))
	// A guest isn't a server error, so it isn't reported.
	laravel.report(ctx, web.HttpError{
		status: 401
	})
	assert reported.all() == ['the search index is down']

	c.command('reports:send').assert_failed()
	assert reported.all().last() == 'the report service is down'

	queue.dispatch(ctx, FailingJob{
		what: 'the import'
	})!
	c.command('queue:work --stop-when-empty').assert_successful()
	assert reported.all().last() == 'the import failed'

	laravel.background(ctx, fn (_ context.Context) ! {
		return error('the webhook answered 502')
	})
	c.app.wait_background(context.background())!
	assert reported.all().last() == 'the webhook answered 502'
	assert reported.all().len == 4, 'reported ${reported.all()}'
	assert logs.text().contains('the import failed'), 'the job\'s failure wasn\'t logged:\n${logs.text()}'
}
