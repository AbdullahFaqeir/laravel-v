# Directory Structure

- [Introduction](#introduction)
- [The Root Directory](#the-root-directory)
    - [The `bootstrap` Directory](#the-bootstrap-directory)
    - [The `commands` Directory](#the-commands-directory)
    - [The `database` Directory](#the-database-directory)
    - [The `events` and `listeners` Directories](#the-events-and-listeners-directories)
    - [The `handlers` Directory](#the-handlers-directory)
    - [The `jobs` Directory](#the-jobs-directory)
    - [The `models` Directory](#the-models-directory)
    - [The `public` Directory](#the-public-directory)
    - [The `resources` Directory](#the-resources-directory)
    - [The `routes` Directory](#the-routes-directory)
    - [The `services` Directory](#the-services-directory)
    - [The `storage` Directory](#the-storage-directory)
    - [The `tests` Directory](#the-tests-directory)
- [The Framework's Modules](#the-frameworks-modules)

<a name="introduction"></a>
## Introduction

The starter application is meant to be a great starting point for both
large and small applications. Every directory is a V module, so each
part of your application is imported by its directory's name, and V
checks every call between them when it compiles.

The application is described by one value: the `laravel.Options` that
`bootstrap.options()` returns. Nothing is discovered by scanning
directories; your routes, migrations, commands, jobs and listeners are
listed there, which is how both the server and your tests build exactly
the same application.

<a name="the-root-directory"></a>
## The Root Directory

```text
example-app/
├── bootstrap/        the application's Options
├── commands/         console commands and the schedule
├── database/
│   ├── factories/    model factories
│   ├── migrations/   migrations, listed in migrations.v
│   ├── schema/       schema dumps, embedded in the binary
│   └── seeders/      seeders
├── events/           event types
├── handlers/         request handlers, a module per area
├── jobs/             queued jobs
├── listeners/        event listeners
├── models/           models
├── public/           the web root: built assets, favicon.ico
├── resources/
│   ├── css/ js/      the front end that Vite builds
│   └── views/        Jinja views, embedded by resources.v
├── routes/           web.v and api.v
├── services/         the application's shared services
├── storage/          logs, sessions, the local disks, the SQLite database
├── tests/            feature tests
├── .env              your settings, not committed
├── main.v            the entry point
└── v.mod
```

`main.v` does one thing:

```v
module main

import laravel
import bootstrap

fn main() {
	laravel.run(bootstrap.options())
}
```

<a name="the-bootstrap-directory"></a>
### The `bootstrap` Directory

`bootstrap/app.v` returns the application's `laravel.Options`: its
routes, middleware, database drivers, migrations, seeders, listeners,
commands, jobs, schedule, views and services. It is the place to look to
understand what an application is made of. See
[Request Lifecycle](lifecycle.md).

<a name="the-commands-directory"></a>
### The `commands` Directory

Your console commands, listed by `commands.all()`, and the scheduled
tasks in `commands.scheduled`. `make:command` writes a new command here
and adds it to the list. See [Console](console.md) and
[Task Scheduling](scheduling.md).

<a name="the-database-directory"></a>
### The `database` Directory

Migrations, listed in `database/migrations/migrations.v` (which
`make:migration` keeps up to date), seeders, model factories, and the
schema dumps that `schema:dump` writes and `database/schema/schema.v`
embeds in the binary. See [Migrations](migrations.md),
[Seeding](seeding.md) and [Factories](factories.md).

<a name="the-events-and-listeners-directories"></a>
### The `events` and `listeners` Directories

Events are plain structs, and listeners are functions of one event
type, listed by `listeners.all()`. See [Events](events.md).

<a name="the-handlers-directory"></a>
### The `handlers` Directory

Handlers answer requests, as controllers do in Laravel. They are plain
functions grouped into a module per area, such as `handlers/accounts`
for logging in and registering. See [Handlers](handlers.md).

<a name="the-jobs-directory"></a>
### The `jobs` Directory

Queued jobs, listed by `jobs.all()`. `make:job` writes a new job here and
adds it to the list. See [Queues](queues.md).

<a name="the-models-directory"></a>
### The `models` Directory

Your models: plain structs with a field for each column. See
[Models](models.md).

<a name="the-public-directory"></a>
### The `public` Directory

The web root. Its files are served when no route answers a `GET`
request: Vite's build in `public/build`, your favicon and other static
files. Nothing outside it is ever served.

<a name="the-resources-directory"></a>
### The `resources` Directory

The front end that Vite builds (`resources/js`, `resources/css`) and your
views (`resources/views`). `resources/resources.v` embeds the views in
the binary with `$embed_file`, so a deployed binary needs no view files;
in debug mode they are read from disk, so an edit shows at once. See
[Views](views.md) and [Frontend](frontend.md).

<a name="the-routes-directory"></a>
### The `routes` Directory

`routes/web.v` registers the routes that run the `web` middleware group
(sessions, cookies, CSRF protection) and `routes/api.v` the stateless
routes under `/api`. See [Routing](routing.md).

<a name="the-services-directory"></a>
### The `services` Directory

The `Services` struct holds what your application builds once at startup
and shares with every request, such as API clients. Read it with
`services.from(ctx)`. See [Service Container](container.md).

<a name="the-storage-directory"></a>
### The `storage` Directory

What the application writes: logs in `storage/logs`, file sessions in
`storage/framework/sessions`, the maintenance mode file, the local disks
(`storage/app/private` and `storage/app/public`) and the starter's SQLite
database.

<a name="the-tests-directory"></a>
### The `tests` Directory

`tests/tests.v` builds the application for a test with `tests.new`, and
`tests/feature` holds the feature tests. Run them with:

```sh
v -W test tests
```

See [Testing](testing.md).

<a name="the-frameworks-modules"></a>
## The Framework's Modules

The framework is a set of V modules under `laravel/`, each imported by its
path:

| Module | What it is |
| --- | --- |
| `laravel` | Options, the kernel, the console application, background work, ticks, `once` |
| `laravel.web` | Requests, responses, middleware, uploads, streams |
| `laravel.routing` | The router |
| `laravel.middleware` | The built-in middleware |
| `laravel.config` | The configuration |
| `laravel.container` | The service container |
| `laravel.db` | Connections, queries, transactions, the query builder |
| `laravel.db.sqlite`, `.postgres`, `.mysql` | The database drivers |
| `laravel.schema` | The schema builder |
| `laravel.model` | Models and relationships |
| `laravel.factory` | Model factories and the faker |
| `laravel.pagination` | Paginators |
| `laravel.validation`, `laravel.validation.rule` | Validation |
| `laravel.view`, `laravel.jinja` | Views and the Jinja engine |
| `laravel.inertia`, `laravel.vite`, `laravel.head` | The front end |
| `laravel.session`, `laravel.cookie`, `laravel.auth`, `laravel.auth.social` | Sessions, cookies, authentication |
| `laravel.crypt`, `laravel.hash` | Encryption and hashing |
| `laravel.cache`, `laravel.rate`, `laravel.redis` | Caching, rate limiting, Redis |
| `laravel.queue`, `laravel.event`, `laravel.schedule` | Queues, events, scheduling |
| `laravel.mail`, `laravel.notification`, `laravel.sms`, `laravel.slack` | Messages |
| `laravel.storage`, `laravel.httpclient`, `laravel.process` | Files, HTTP calls, processes |
| `laravel.broadcast`, `laravel.reverb` | Broadcasting and the WebSocket server |
| `laravel.search`, `laravel.feature`, `laravel.workflow`, `laravel.tracing` | Search, feature flags, workflows, tracing |
| `laravel.log`, `laravel.console` | Logging and the console |
| `laravel.str`, `laravel.number`, `laravel.date`, `laravel.numeric`, `laravel.task` | Helpers |
| `laravel.laraveltest` and the `*test` modules | The test client and fakes |
