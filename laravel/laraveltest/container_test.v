module laraveltest

import context
import laravel
import laravel.config
import laravel.console
import laravel.container
import laravel.db
import laravel.db.sqlite
import laravel.routing
import laravel.schema
import laravel.web

// ---- a package, as its own module would write it

@[heap]
struct Quotes {
	lines []string
}

fn (q &Quotes) all() []string {
	return q.lines
}

interface Greeter {
mut:
	greet(name string) string
}

struct English {}

fn (e English) greet(name string) string {
	return 'Hello, ${name}'
}

@[heap]
struct Recording {
mut:
	greeted []string
}

fn (mut f Recording) greet(name string) string {
	f.greeted << name
	return 'Recorded ${name}'
}

struct AddInspiration {}

fn (a AddInspiration) handle(mut r web.Request, next web.Next) web.Response {
	return next(mut r).with_header('X-Inspired', 'yes')
}

struct QuoteCommand {}

fn (q QuoteCommand) name() string {
	return 'inspire:quote'
}

fn (q QuoteCommand) description() string {
	return 'Print a quote'
}

fn (q QuoteCommand) run(ctx context.Context, mut c console.Console) ! {
	quotes := container.resolve[Quotes](ctx)!
	c.line(quotes.all()[0])
}

fn create_quotes(ctx context.Context) ! {
	schema.create(ctx, 'quotes', fn (mut table schema.Blueprint) {
		table.id()
		table.string('line')
	})!
}

fn create_authors(ctx context.Context) ! {
	schema.create(ctx, 'authors', fn (mut table schema.Blueprint) {
		table.id()
		table.string('name')
	})!
}

fn seed_quotes(ctx context.Context) ! {
	db.table('quotes').insert(ctx, {
		'line': 'Simplicity is the ultimate sophistication.'
	})!
}

fn inspire_routes(mut route routing.Router, _ &config.Config) {
	route.get('/inspire', fn (mut r web.Request) web.Response {
		quotes := container.inject[Quotes](r)
		return web.text(quotes.all().join('\n'))
	}).name('inspire')
	route.get('/greet/{name}', fn (mut r web.Request) web.Response {
		// the handler asks for the contract, and doesn't know who answers
		mut greeter := container.inject_as[Greeter](r)
		return web.text(greeter.greet(r.path_value('name')))
	})
	route.get('/tenant', fn (mut r web.Request) web.Response {
		r.with_value('tenant', context.Any(r.query_value('as')))
		return web.text(container.inject[Tenant](r).name)
	})
	route.get('/missing', fn (mut r web.Request) web.Response {
		return web.text(container.inject[Missing](r).label)
	})
}

@[heap]
struct Tenant {
	name string
}

@[heap]
struct Missing {
	label string
}

fn inspire_provider() laravel.ServiceProvider {
	return laravel.ServiceProvider{
		name:     'inspire'
		config:   fn (mut cfg config.Config, mut env config.Env) {
			// the package's default, which the application may override
			cfg.app.name = env.string('INSPIRE_NAME', 'Inspired')
		}
		register: fn (mut app laravel.Registrar) {
			// The environment is read and checked now, at start-up; the
			// factory runs later, the first time something asks.
			mut env := app.env()
			mut lines := env.list('INSPIRE_QUOTES')
			if lines.len == 0 && !env.bool('INSPIRE_EMPTY', false) {
				lines = ['Stay hungry.', 'Stay foolish.']
			}
			app.singleton[Quotes](fn [lines] (mut app container.Resolver) !&Quotes {
				return &Quotes{
					lines: lines
				}
			})
			app.singleton_as[Greeter](fn (mut app container.Resolver) !Greeter {
				return English{}
			})
			// built for each request that asks, from that request
			app.bind[Tenant](fn (mut app container.Resolver) !&Tenant {
				value := app.context().value('tenant') or { context.Any('nobody') }
				return &Tenant{
					name: if value is string { value } else { 'nobody' }
				}
			})
			app.web_routes(inspire_routes)
			app.middleware(fn (mut m laravel.Middleware, _ &config.Config) {
				m.web << web.Middleware(AddInspiration{})
			})
			app.commands(console.Command(QuoteCommand{}))
			app.migrations([
				db.Migration{
					name: '2026_02_01_000000_create_quotes_table'
					run:  create_quotes
				},
			])
			app.seeders([
				laravel.Seeder{
					name: 'quotes'
					run:  seed_quotes
				},
			])
		}
		boot:     fn (mut app container.Resolver) ! {
			quotes := app.resolve[Quotes]()!
			if quotes.all().len == 0 {
				return error('the package has no quotes: set INSPIRE_QUOTES')
			}
		}
	}
}

fn package_options() laravel.Options {
	return laravel.Options{
		providers:  [inspire_provider()]
		drivers:    [sqlite.driver]
		migrations: [
			db.Migration{
				name: '2026_01_01_000000_create_authors_table'
				run:  create_authors
			},
		]
		env:        {
			'APP_ENV':   'testing'
			'APP_DEBUG': 'true'
		}
	}
}

fn test_a_package_adds_its_services_routes_middleware_commands_and_migrations() {
	c := new(package_options(), refresh_database: true)
	// its route, with its middleware, answered by its service
	c.get('/inspire').assert_ok().assert_see('Stay hungry.\nStay foolish.').assert_header('X-Inspired',
		'yes')
	c.get('/greet/Taylor').assert_ok().assert_see('Hello, Taylor')
	// its configuration default
	assert c.app.config().app.name == 'Inspired'
	// its command resolves the same service
	c.command('inspire:quote').assert_successful().assert_output_contains('Stay hungry.')
	c.command('list').assert_output_contains('inspire:quote')
	// its migrations ran with the application's, and its seeder is listed
	assert schema.has_table(c.context(), 'quotes')! && schema.has_table(c.context(), 'authors')!
	c.command('migrate:status').assert_output_contains('2026_01_01_000000_create_authors_table').assert_output_contains('2026_02_01_000000_create_quotes_table')
	c.seed('quotes')
	c.assert_database_count('quotes', 1)
	// the framework's own database is a service too
	assert c.app.container().services() == ['date.Clock', 'db.Database', 'laraveltest.Greeter',
		'laraveltest.Quotes', 'laraveltest.Tenant']
}

fn test_the_application_runs_after_every_provider_and_can_replace_what_one_registers() {
	opts := laravel.Options{
		...package_options()
		configure:  fn (mut cfg config.Config, mut env config.Env) {
			assert cfg.app.name == 'Inspired'
			cfg.app.name = 'Mine'
		}
		register:   fn (mut app laravel.Registrar) {
			assert app.is_bound[Quotes]()
			assert app.config().app.name == 'Mine'
			app.instance(&Quotes{
				lines: ['Mine now.']
			})
		}
		middleware: fn (mut m laravel.Middleware, _ &config.Config) {
			// remove what the package added
			m.web = m.web.filter(it !is AddInspiration)
		}
	}
	c := new(opts)
	assert c.app.config().app.name == 'Mine'
	res := c.get('/inspire').assert_ok().assert_see('Mine now.')
	assert res.header('X-Inspired') == ''
}

fn test_a_test_swaps_a_service_for_a_fake_without_touching_the_handler() {
	c := new(package_options())
	c.get('/greet/Taylor').assert_see('Hello, Taylor')
	mut fake := &Recording{}
	c.swap_as[Greeter](fake)
	c.get('/greet/Abigail').assert_ok().assert_see('Recorded Abigail')
	c.get('/greet/Jess').assert_see('Recorded Jess')
	assert fake.greeted == ['Abigail', 'Jess']
	quotes := c.swap(&Quotes{
		lines: ['A fake quote.']
	})
	c.get('/inspire').assert_see('A fake quote.')
	c.command('inspire:quote').assert_output_contains('A fake quote.')
	assert quotes.all().len == 1
}

fn test_a_bound_service_is_built_from_the_request_that_asks() {
	c := new(package_options())
	c.get('/tenant?as=acme').assert_see('acme')
	c.get('/tenant?as=globex').assert_see('globex')
}

fn test_a_service_nobody_registered_fails_the_request() {
	c := new(package_options())
	// with APP_DEBUG the page says why; the apostrophe is escaped in HTML
	c.get('/missing').assert_status(500).assert_see('injecting `laraveltest.Missing` failed').assert_see('no `laraveltest.Missing` service')
	// as JSON, the message is as it was written
	c.get_json('/missing').assert_status(500).assert_see("there's no `laraveltest.Missing` service")
	// the server carries on
	c.get('/inspire').assert_ok()
}

fn startup(opts laravel.Options) string {
	laravel.new(opts) or { return err.msg() }
	return ''
}

@[heap]
struct Order {
mut:
	steps []string
}

fn test_start_up_order_and_boot_failures() {
	mut order := &Order{}
	first := laravel.ServiceProvider{
		name:     'first'
		config:   fn [mut order] (mut cfg config.Config, mut env config.Env) {
			order.steps << 'first.config'
		}
		register: fn [mut order] (mut app laravel.Registrar) {
			order.steps << 'first.register'
			app.singleton[Quotes](fn [mut order] (mut app container.Resolver) !&Quotes {
				order.steps << 'building Quotes'
				return &Quotes{
					lines: ['one']
				}
			})
		}
		boot:     fn [mut order] (mut app container.Resolver) ! {
			order.steps << 'first.boot'
		}
	}
	second := laravel.ServiceProvider{
		name:     'second'
		config:   fn [mut order] (mut cfg config.Config, mut env config.Env) {
			order.steps << 'second.config'
		}
		register: fn [mut order] (mut app laravel.Registrar) {
			order.steps << 'second.register'
		}
		boot:     fn [mut order] (mut app container.Resolver) ! {
			order.steps << 'second.boot'
		}
	}
	opts := laravel.Options{
		providers: [first, second]
		configure: fn [mut order] (mut cfg config.Config, mut env config.Env) {
			order.steps << 'configure'
		}
		register:  fn [mut order] (mut app laravel.Registrar) {
			order.steps << 'register'
		}
		booted:    fn [mut order] (mut app container.Resolver) ! {
			order.steps << 'booted'
			// resolving here builds the service before anything is served
			app.resolve[Quotes]()!
		}
		env:       {
			'APP_ENV': 'testing'
		}
	}
	assert startup(opts) == ''
	assert order.steps == ['first.config', 'second.config', 'configure', 'first.register',
		'second.register', 'register', 'first.boot', 'second.boot', 'booted', 'building Quotes']

	// a boot hook that fails stops the application, and names the provider
	failing := laravel.ServiceProvider{
		name: 'search'
		boot: fn (mut app container.Resolver) ! {
			app.resolve[Missing]()!
		}
	}
	assert startup(laravel.Options{ providers: [failing] }).starts_with("The application could not start:\n  - booting `search` failed: there's no `laraveltest.Missing` service")
	// the package's own check, and an environment variable that register
	// read wrongly, both stop the application
	assert startup(laravel.Options{
		providers: [inspire_provider()]
		env:       {
			'INSPIRE_EMPTY': 'true'
		}
	}) == 'The application could not start:\n  - booting `inspire` failed: the package has no quotes: set INSPIRE_QUOTES'
	assert startup(laravel.Options{
		providers: [inspire_provider()]
		env:       {
			'INSPIRE_EMPTY': 'perhaps'
		}
	}).contains('INSPIRE_EMPTY')
	panicking := laravel.ServiceProvider{
		name: 'broken'
		boot: fn (mut app container.Resolver) ! {
			panic('index out of range')
		}
	}
	assert startup(laravel.Options{ providers: [panicking] }) == 'The application could not start:\n  - booting `broken` failed: it panicked: index out of range'
	assert startup(laravel.Options{
		booted: fn (mut app container.Resolver) ! {
			return error('the payment key is missing')
		}
	}) == 'The application could not start:\n  - booting the application failed: the payment key is missing'

	// mistakes in the list
	listed := startup(laravel.Options{
		providers: [laravel.ServiceProvider{}, first, first]
	})
	assert listed.contains('providers: every service provider needs a name')
	assert listed.contains('providers: `first` is listed twice')
}

fn test_an_application_seeder_takes_the_place_of_a_package_seeder_with_its_name() {
	opts := laravel.Options{
		...package_options()
		seeders: [
			laravel.Seeder{
				name: 'quotes'
				run:  fn (ctx context.Context) ! {
					db.table('quotes').insert_many(ctx, [db.row({
						'line': 'one'
					}), db.row({
						'line': 'two'
					})])!
				}
			},
		]
	}
	c := new(opts, refresh_database: true)
	c.seed()
	c.assert_database_count('quotes', 2)
}
