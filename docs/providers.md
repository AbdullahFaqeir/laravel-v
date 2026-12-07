# Service Providers

- [Introduction](#introduction)
- [Writing Service Providers](#writing-service-providers)
    - [The Config Function](#the-config-function)
    - [The Register Function](#the-register-function)
    - [The Boot Function](#the-boot-function)
- [Registering Providers](#registering-providers)
- [What a Provider Can Add](#what-a-provider-can-add)
- [Publishing Views and Assets](#publishing-views-and-assets)

<a name="introduction"></a>
## Introduction

Service providers are how a package adds itself to an application: its
services, routes, middleware, commands, migrations, views, jobs, and
anything else. A package exposes one `laravel.ServiceProvider`, and an
application lists it in its options.

The application's own `configure` and `register` options work exactly
as a provider's functions do, and run after every provider, so an
application can always replace what a package registered.

<a name="writing-service-providers"></a>
## Writing Service Providers

A provider is a value with a name and up to three functions:

```v
module inspire

import laravel
import laravel.container

pub const provider = laravel.ServiceProvider{
	name:     'inspire'
	config:   fn (mut cfg config.Config, mut env config.Env) {}
	register: fn (mut app laravel.Registrar) {
		app.singleton[Quotes](new_quotes)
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
```

The `name` identifies the provider in error messages. Every function is
optional.

<a name="the-config-function"></a>
### The Config Function

`config` runs on every provider first, to set the package's defaults in
the configuration. The application's own `configure` runs afterwards, so
its settings win.

<a name="the-register-function"></a>
### The Register Function

`register` registers the package's services and everything else it adds.
The configuration is final by then, and `app.env()` reads the package's
own settings; one that is missing or invalid stops the application with
the other startup problems:

```v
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
}
```

Nothing is built yet while `register` runs: a service that needs another
resolves it in its factory, not here. See
[Service Container](container.md).

<a name="the-boot-function"></a>
### The Boot Function

`boot` runs once when the application starts, after every provider has
registered, before it serves a request or runs a command. Use it to
check the package's setup: an error stops the application and names the
provider.

<a name="registering-providers"></a>
## Registering Providers

List the providers of the packages your application uses in its options.
They run in the order they are listed:

```v
pub fn options() laravel.Options {
	return laravel.Options{
		providers: [inspire.provider, billing.provider]
		register:  register
	}
}
```

<a name="what-a-provider-can-add"></a>
## What a Provider Can Add

The `laravel.Registrar` that `register` receives has a method for each
kind of thing a package adds:

| Method | Adds |
| --- | --- |
| `singleton`, `bind`, `instance` and their `_as` and `_struct` forms | Services |
| `web_routes`, `api_routes`, `bare_routes` | Routes with the web group, the api group, or neither |
| `middleware` | Changes to the middleware groups |
| `channels` | Broadcast channel authorization |
| `commands` | Console commands |
| `migrations` | Migrations, run with the application's in name order |
| `seeders` | Seeders; an application's seeder of the same name takes a package's place |
| `schedule` | Scheduled tasks |
| `listeners` | Event listeners |
| `jobs` | Job types |
| `views` | View namespaces, shared data, filters and functions |
| `assets` | Files served at `/vendor/<namespace>/` |
| `ticks` | Recurring work in the server and workers |
| `log_handler` | A wrapper around the log handler |
| `errors` | Error reporting and rendering hooks |
| `cache_store`, `session_store`, `feature_store` | Stores, by name |
| `mailer`, `queue_connection`, `search_engine` | Drivers, by name |
| `notification_channels`, `slack_actions`, `features` | Notification channels, Slack actions, feature flags |
| `social_provider` | A social login provider |

A provider's mistakes stop the application, as in the Go port: a driver
without a name, a store that takes a built-in store's name or another
package's, an asset namespace without files.

<a name="publishing-views-and-assets"></a>
## Publishing Views and Assets

A package's views live in a namespace (`inspire::quote`). An application
replaces one with its own file in `resources/views/vendor/<namespace>/`,
and `vendor:publish` copies a namespace's views there to start from:

```sh
v run . vendor:publish inspire
```

A package's assets, registered with `app.assets('inspire', files)`, are
served at `/vendor/inspire/` with a content hash that lets browsers keep
them for a year. Views link them with `vendor_asset('inspire',
'inspire.css')`, and an application replaces one with its own copy in
`public/vendor/inspire/`.
