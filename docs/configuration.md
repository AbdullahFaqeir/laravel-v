# Configuration

- [Introduction](#introduction)
- [Environment Configuration](#environment-configuration)
    - [Environment Variable Types](#environment-variable-types)
    - [Retrieving Environment Configuration](#retrieving-environment-configuration)
    - [Determining the Current Environment](#determining-the-current-environment)
- [Accessing Configuration Values](#accessing-configuration-values)
- [Changing Configuration in Code](#changing-configuration-in-code)
- [Your Own Settings](#your-own-settings)
- [Debug Mode](#debug-mode)
- [Maintenance Mode](#maintenance-mode)
- [Common Variables](#common-variables)

<a name="introduction"></a>
## Introduction

Laravel for V reads its configuration from environment variables once,
when the application starts, into a typed `config.Config` struct. There
are no configuration files to publish: every setting has a default, and
the variables you set override it.

Problems are collected rather than thrown one at a time. If `SERVER_PORT`
isn't a number, `DB_STICKY` isn't true or false and a route name is used
twice, the application lists all three and exits before it serves a
request or runs a command:

```text
config: SERVER_PORT is set to "eighty", which isn't a port between 1 and 65535
config: DB_STICKY is set to "maybe", which isn't true or false
routing: the name "users.show" is used by both GET /users/{user} and GET /people/{user}
```

You may get a quick overview of the application's configuration with the
`about` command:

```sh
v run . about
```

<a name="environment-configuration"></a>
## Environment Configuration

The application reads a `.env` file from its root directory (the
directory with its `v.mod`), then lets the process environment override
it. The starter ships a `.env.example` to copy:

```sh
cp .env.example .env
```

Tests read `.env.testing` when it exists and `.env` otherwise, and the
test client sets `APP_ENV=testing` on top.

The `.env` file holds `KEY=VALUE` lines. Comments start with `#`, an
`export` before a name is allowed, and values may be quoted. Double quoted
values understand `\n`, `\"` and `\\` and may span lines. Unquoted and double quoted
values expand `${NAME}` from earlier lines or the process environment
(write `\$` for a dollar sign); single quoted values are taken as they
are:

```ini
APP_NAME="My Application"
MAIL_FROM_NAME="${APP_NAME}"
```

The variables the `.env` file sets are copied into the process
environment when the application starts, for the libraries that read
the environment themselves.

<a name="environment-variable-types"></a>
### Environment Variable Types

Values are read as their setting's type. A value that can't be read is a
startup problem, never a silent fallback:

| Value | Read as |
| --- | --- |
| `true`, `1`, `on`, `yes`, `(true)` | `true` |
| `false`, `0`, `off`, `no`, `(false)` | `false` |
| empty, `null`, `(null)`, `empty`, `(empty)` | unset: the default applies |
| `a, b, c` for a list | `['a', 'b', 'c']` |

<a name="retrieving-environment-configuration"></a>
### Retrieving Environment Configuration

Code that runs while the application starts, such as a service
provider's `register` function, reads variables through `config.Env`.
Its getters record a problem for a value they can't read:

```v
fn register(mut app laravel.Registrar) {
	mut env := app.env()
	key := env.require('STRIPE_KEY') // a problem when it's unset
	retries := env.int('STRIPE_RETRIES', 3)
	sandbox := env.bool('STRIPE_SANDBOX', false)
	regions := env.list('STRIPE_REGIONS')
	_ = key
	_ = retries
	_ = sandbox
	_ = regions
}
```

`env.string(name, fallback)` reads text, `env.lookup(name)` returns an
option, and `env.value[T](name, fallback, parse)` reads any type with a
parsing function of your own, recording `parse`'s error as the problem.

<a name="determining-the-current-environment"></a>
### Determining the Current Environment

`APP_ENV` names the environment: `production` by default, `local` in the
starter's `.env`, and `testing` in tests.

```v
cfg := config.from(r)
if cfg.is_local() {
	// local development
}
if cfg.is_production() {
	// production
}
```

Some behaviour follows the environment. Outside `local` and `testing`,
`TrustHosts` answers a request for an unknown host with a 400, and
`migrate` and `db:seed` ask before they change a production database
(pass `--force` to skip the question).

<a name="accessing-configuration-values"></a>
## Accessing Configuration Values

Every request is a `context.Context` that carries the application, so
handlers, jobs, commands and tests read the configuration with
`config.from`:

```v
fn show(mut r web.Request) web.Response {
	cfg := config.from(r)
	return web.text('${cfg.app.name} runs at ${cfg.app.url}')
}
```

The configuration is grouped as Laravel's `config/*.php` files are:
`app`, `server`, `database`, `hashing`, `log`, `auth`, `session`, `cache`,
`inertia`, `mail`, `queue`, `filesystems`, `sms`, `redis`, `slack`,
`features`, `broadcasting`, `reverb`, `search`, `workflow`, `social`,
`tracing` and `cloud`.

`config.from` panics when the context doesn't carry an application, such
as `context.background()`; `config.lookup(ctx)` returns an option
instead.

<a name="changing-configuration-in-code"></a>
## Changing Configuration in Code

The `configure` option runs after the environment has been read and
before service providers register, so it may change any setting:

```v
pub fn options() laravel.Options {
	return laravel.Options{
		configure: fn (mut cfg config.Config, mut env config.Env) {
			cfg.session.lifetime = 24 * time.hour
			cfg.mail.from_name = 'Billing'
		}
	}
}
```

Service providers set their defaults first, in their own `config`
function, so the application's `configure` has the last word.

<a name="your-own-settings"></a>
## Your Own Settings

An application keeps the settings it builds once in its services,
read in `register` or in the `services` builder from `config.Env`:

```v
pub struct Services {
pub:
	stripe_key string
}

pub fn new(env &config.Env, _ &foundation.App) Services {
	return Services{
		stripe_key: env.string('STRIPE_KEY', '')
	}
}
```

See [Service Container](container.md) for the services an application
shares.

<a name="debug-mode"></a>
## Debug Mode

`APP_DEBUG` decides how much an error shows. With it on, a server error's
page and JSON show its message; with it off, visitors see "Server Error"
and the error is logged with the request's ID. In debug mode views are
read from disk on every render, so an edited view shows without a
rebuild.

> [!WARNING]
> `APP_DEBUG` must be `false` in production, or your application's
> error messages, which can hold secrets, reach your visitors.

<a name="maintenance-mode"></a>
## Maintenance Mode

When your application is in maintenance mode, every request answers with
a 503 page, except the health route. Put it down with the `down` command,
and back up with `up`:

```sh
v run . down --secret="1630542a-246b-4b66-afa1-dd72a4c43515" --retry=60
v run . up
```

`down` takes Laravel's options: `--retry`, `--refresh`, `--secret` (a
path that sets a bypass cookie), `--with-secret`, `--redirect`,
`--render` and `--status`. The state lives in `storage/framework/down` in
Laravel's own format, and `laravel.is_down_for_maintenance(ctx)` reports
it.

<a name="common-variables"></a>
## Common Variables

Each guide lists the variables of its part of the framework. These are
the ones almost every application sets:

| Variable | Default | What it sets |
| --- | --- | --- |
| `APP_NAME` | `Laravel` | The application's name, in pages, emails and cookies |
| `APP_ENV` | `production` | The environment: `local`, `testing`, `production`... |
| `APP_KEY` | | The encryption key, from `key:generate` |
| `APP_PREVIOUS_KEYS` | | Older keys that still decrypt while the key rotates |
| `APP_DEBUG` | `false` | Whether errors show their messages |
| `APP_URL` | `http://localhost` | The root of URLs built outside a request |
| `APP_BASE_PATH` | `.` | Where `public`, `storage` and `resources` live, relative to `.env` |
| `SERVER_HOST` | `127.0.0.1` | The address `serve` listens on |
| `SERVER_PORT` | `8000` | The port `serve` listens on |
| `SERVER_SHUTDOWN_TIMEOUT` | `20` | Seconds a stopping server waits for requests and background work |
| `SERVER_MAX_CONNECTIONS` | `8192` | Connections the server holds open at once; `0` is no limit |
| `SERVER_MAX_FILE_UPLOADS` | `20` | Files one request may upload |
| `SERVER_MAX_INPUT_VARS` | `1000` | Fields one request may send |
| `DATABASE_URL` | | The default database, such as `sqlite:storage/database.sqlite` |
| `LOG_CHANNEL` | `stderr` | Where logs go: `stderr`, `stdout`, `daily`, `laravel-cloud-socket` |
| `LOG_LEVEL` | `info` | The lowest level logged |
| `CACHE_STORE` | `memory` | The cache store: `memory`, `database`, `redis`, `failover`, `discard` |
| `SESSION_DRIVER` | `cookie` | The session store: `cookie`, `file`, `database`, `redis`, `memory` |
| `QUEUE_CONNECTION` | `database` with a database, else `sync` | The queue connection |
| `MAIL_MAILER` | `log` | The mailer: `log`, `resend`, `ses`, `failover` |
| `FILESYSTEM_DISK` | `local` | The default storage disk |
| `BCRYPT_ROUNDS` | `12` | The cost of password hashes |
