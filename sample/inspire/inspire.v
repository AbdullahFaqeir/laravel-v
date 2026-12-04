// Module inspire is a sample package: everything it adds to an
// application goes through its service provider.
module inspire

import context
import laravel
import laravel.config
import laravel.console
import laravel.container
import laravel.routing
import laravel.web

// Quotes is the package's service.
@[heap]
pub struct Quotes {
	lines []string
}

pub fn (q &Quotes) all() []string {
	return q.lines
}

struct QuoteCommand {}

fn (q QuoteCommand) name() string {
	return 'inspire:quote'
}

fn (q QuoteCommand) description() string {
	return 'Print the first quote'
}

fn (q QuoteCommand) run(ctx context.Context, mut c console.Console) ! {
	quotes := container.resolve[Quotes](ctx)!
	c.line(quotes.all()[0])
}

fn routes(mut route routing.Router, _ &config.Config) {
	route.get('/inspire', fn (mut r web.Request) web.Response {
		quotes := container.inject[Quotes](r)
		return web.text(quotes.all().join('\n'))
	}).name('inspire')
}

// provider adds the package to an application: list it in the providers
// of your options.
pub const provider = laravel.ServiceProvider{
	name:     'inspire'
	register: fn (mut app laravel.Registrar) {
		mut env := app.env()
		mut lines := env.list('INSPIRE_QUOTES')
		if lines.len == 0 {
			lines = ['Simplicity is the ultimate sophistication.']
		}
		app.singleton[Quotes](fn [lines] (mut app container.Resolver) !&Quotes {
			return &Quotes{
				lines: lines
			}
		})
		app.web_routes(routes)
		app.commands(console.Command(QuoteCommand{}))
	}
	boot:     fn (mut app container.Resolver) ! {
		quotes := app.resolve[Quotes]()!
		if quotes.all().any(it.contains('\n')) {
			return error('a quote has a line break in it')
		}
	}
}
