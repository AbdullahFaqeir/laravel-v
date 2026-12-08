<p align="center"><img src="art/banner.svg" width="100%" alt="Expressive web apps, compiled to native code"></p>

<p align="center"><strong>Laravel for V</strong></p>

<p align="center">
The Laravel framework, written in <a href="https://vlang.io">V</a>.
</p>

## About Laravel for V

Laravel is a web application framework with expressive, elegant syntax.
We believe development must be an enjoyable and creative experience to be
truly fulfilling. Laravel takes the pain out of development by easing
common tasks used in many web projects, such as:

- [Simple, fast routing](docs/routing.md), with [middleware](docs/middleware.md) and typed [request input](docs/requests.md).
- A powerful [service container](docs/container.md) and [service providers](docs/providers.md).
- Multiple back-ends for [session](docs/session.md) and [cache](docs/cache.md) storage.
- An expressive [database layer](docs/database.md): a [query builder](docs/queries.md), [migrations](docs/migrations.md) and [models with relationships](docs/models.md).
- Database agnostic [schema migrations](docs/migrations.md) on SQLite, PostgreSQL, MySQL and MariaDB.
- Robust [background job processing](docs/queues.md), [task scheduling](docs/scheduling.md) and durable [workflows](docs/workflows.md).
- Real-time [event broadcasting](docs/broadcasting.md), with the Reverb WebSocket server built in.
- [Jinja views](docs/views.md), or React and Vue pages through [Inertia](docs/inertia.md).
- [Mail](docs/mail.md), [notifications](docs/notifications.md), [SMS](docs/sms.md) and [Slack](docs/slack.md).
- [Authentication](docs/authentication.md), [authorization](docs/authorization.md), [social login](docs/social-login.md) and [feature flags](docs/feature-flags.md).
- A [test client](docs/testing.md) and a fake for every part that reaches the outside world.

Laravel for V is a port of the official Go port of Laravel
([laravel/go-framework](https://github.com/laravel/go-framework)), with
the service container of the Rust port
([laravel/rust-framework](https://github.com/laravel/rust-framework)).
Your application compiles into one fast, self-contained binary, and V's
type checker reads every route, query and template call before it runs.

```v
module routes

import laravel.config
import laravel.model
import laravel.routing
import laravel.web
import models

pub fn web_routes(mut route routing.Router, _ &config.Config) {
	route.get('/posts/{post}', fn (mut r web.Request) web.Response {
		post := model.from_route[models.Post](r, 'post') or { return web.fail(err) }
		return web.view('posts.show', post)
	}).name('posts.show')
}
```

## Getting Started

You need V 0.5.2 (commit `3c1ca71` or later) and the client library of
your database. Link the framework so applications can import it, then
start from the starter application:

```sh
git clone https://github.com/AbdullahFaqeir/laravel-v
cd laravel-v
ln -s "$PWD/laravel" ~/.vmodules/laravel

cp -r starter ~/code/example-app
cd ~/code/example-app
cp .env.example .env
v run . key:generate
npm install && npm run build
v run . migrate
v run .                  # http://127.0.0.1:8000
```

See [Installation](docs/installation.md) for the details.

## Learning Laravel for V

The [documentation](docs/README.md) covers every part of the framework,
in the order of Laravel's own documentation. If you know Laravel, start
with [Differences From the Go and PHP Ports](docs/differences.md), which
lists where V asks for another form.

## Repository Layout

| Directory | What it is |
| --- | --- |
| `laravel/` | The framework (`import laravel`, `laravel.web`, `laravel.db`, ...) |
| `starter/` | A new application, the equivalent of `laravel/laravel` |
| `docs/` | The documentation |
| `dbtests/` | The database tests every supported database must pass |
| `sample/` | A sample package and an application that uses it |
| `spikes/` | Experiments that checked a design against the V compiler first |
| `tools/` | Generators of test vectors and tables, and the docs checkers |

## Testing the Framework

`./test.sh` runs every suite: the framework's tests, the starter's, the
database suites and the sample's. The database suites always run on
SQLite, and on each server whose URL you set:

```sh
LARAVEL_TEST_POSTGRES_URL=postgres://postgres@127.0.0.1:5432/laravel \
LARAVEL_TEST_MYSQL_URL=mysql://root@127.0.0.1:3306/laravel \
LARAVEL_TEST_MARIADB_URL=mariadb://root@127.0.0.1:3307/laravel ./test.sh
```

Much of the framework is checked against the Go and Rust ports
themselves, not only their tests: the schema builder's SQL, the regular
expressions, the template engine's snapshots, JSON, MIME sniffing, the
HTTP/2 client and more. [Porting Notes](docs/porting.md) records what
each part was checked against.

The documentation is checked too:

```sh
python3 tools/docs/check.py   # every V example names real functions, fields and attributes
python3 tools/docs/links.py   # every link reaches its page and heading
```

## Contributing

Contributions are welcome. Build with `-W` (warnings are errors), keep a
change's tests beside it, and run `./test.sh` before you send it. When a
change ports behaviour from the Go or Rust port, port its tests too.

## Security Vulnerabilities

If you discover a security vulnerability within Laravel V, please send an
e-mail to Abdullah Al-Faqeir via [abdullah@devloops.net](mailto:abdullah@devloops.net)
rather than opening a public issue. All security vulnerabilities will be
promptly addressed.

## License

Laravel V is open-sourced software licensed under the [MIT license](LICENSE.md).

It is a port of Laravel and of other open-source projects, whose parts
keep their own licenses: see [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).
