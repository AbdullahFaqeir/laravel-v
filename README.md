# Laravel for V

A port of the Laravel framework to the V language. It follows the official
Go port ([laravel/go-framework](https://github.com/laravel/go-framework))
for how an application is put together: one `Options` struct describes the
application, the application travels in a `context.Context`, and commands,
migrations and seeders are explicit lists. It has Laravel's service
container and service providers, built the way the Rust port
([laravel/rust-framework](https://github.com/laravel/rust-framework))
builds them; see "The service container" below.

| Directory | What it is |
| --- | --- |
| `laravel/` | The framework (`import laravel`, `laravel.web`, `laravel.db`, ...) |
| `starter/` | A new application, the equivalent of `laravel/laravel` |
| `dbtests/` | The database tests that every supported database must pass |
| `sample/` | A sample package and an application that uses it, with the service container |
| `spikes/` | Experiments that checked a design against the V compiler first |

## Status

| Phase | What | State |
| --- | --- | --- |
| 0 | Prove V can carry the design | Done |
| 1 | Core kernel: configuration, routing, middleware, errors, console, test client | Done |
| 2 | Database: drivers, queries, schema, migrations, seeding, pagination | Query builder and pagination done, and checked with the Go port's own tests on four databases; schema builder and connection tooling still partial: see "What Phase 2 doesn't have yet" |
| 3 | Models and validation | Not started |
| - | Service container and service providers | Done, in the Rust port's shape |

## Requirements

- V 0.5.2 at commit 3c1ca71 or later (`v version`).
- Link the framework so applications can import it:
  `ln -s "$PWD/laravel" ~/.vmodules/laravel`
- For the database you use, its client library and headers:

| Database | Driver | Debian and Ubuntu | macOS (Homebrew) |
| --- | --- | --- | --- |
| SQLite | `laravel.db.sqlite` | `libsqlite3-dev` | included |
| PostgreSQL | `laravel.db.postgres` | `libpq-dev` | `libpq` |
| MySQL, MariaDB | `laravel.db.mysql` | `libmysqlclient-dev` or `libmariadb-dev` | `mysql-client` or `mariadb-connector-c` |

A program compiles only the drivers it lists, so an application on
PostgreSQL needs only `libpq`.

## Running the starter

```sh
cd starter
cp .env.example .env
v run . migrate          # creates storage/database.sqlite and its tables
v run . db:seed
v run .                  # serves on http://127.0.0.1:8000
v run . route:list       # or: list, about, migrate:status, inspire
v -W test tests          # feature tests
```

Build with `-W` (warnings are errors), so a misspelled attribute name fails.

## Tests

`./test.sh` runs everything. The database suites in `dbtests/` always run on
SQLite, and on each server whose URL you set:

```sh
LARAVEL_TEST_POSTGRES_URL=postgres://postgres@127.0.0.1:5432/laravel \
LARAVEL_TEST_MYSQL_URL=mysql://root@127.0.0.1:3306/laravel \
LARAVEL_TEST_MARIADB_URL=mariadb://root@127.0.0.1:3307/laravel ./test.sh
```

`dbtests/suite` holds this port's own checks. `dbtests/gosuite` holds the
Go port's query, builder and pagination tests written again in V: 57 of
them, each building what the Go test builds and expecting what it expects.
`laravel/pagination` carries the Go port's twelve pagination tests the
same way.

The database suites compile all three drivers, so they need all three
client libraries. The same checks pass on SQLite 3.45, PostgreSQL 16, MySQL
8.0 and MariaDB 10.11, with the MySQL driver built on either MySQL's or
MariaDB's client library.

## Phase 1: the core kernel

- `.env` and environment reading with typed getters. Every invalid or
  missing variable and every routing conflict is listed at startup, and the
  application exits before serving.
- Router with the Go port's rules: literal segments beat `{param}`, which
  beats `{wildcard...}`; two routes that could match the same request stop
  the application; optional `{param?}`; constraints; named routes and URL
  generation; 405 with `Allow`; fallbacks per prefix; files from `public/`.
- Kernel: health route before middleware, request IDs, method spoofing,
  global, web and API middleware, request size limits, panic recovery, and
  JSON or HTML error rendering at every middleware layer.
- Console: `serve`, `list`, `route:list`, `about`, and your own commands.
  A command's result goes to standard output, and what it says about its
  work to standard error.
- `laravel.laraveltest`: an in-process client with response, command and
  database assertions.

## Phase 2: the database

- **Drivers** for SQLite, PostgreSQL, and MySQL and MariaDB. Values are
  always bound, never written into the SQL. Times are stored and read in
  UTC. Failures have the same kind on every database:
  `db.failure_of(err) == .unique_violation`.
- **Connections**: a pool per connection (10 by default,
  `DB_MAX_CONNECTIONS`), opened on first use. The pool checks an idle
  connection before reusing it, closes one that sat for five minutes, and
  drops one that broke. Named connections, and `init` statements for each
  new connection.
- **Raw queries**: `db.select[T]`, `db.select_one[T]`, `db.exec`,
  `db.unprepared`, with `?` placeholders on every database and lists that
  expand.
- **Query builder**: `db.table('posts').where_gt('votes', 100).order_by('id').get[Post](r)!`
  with every clause of the Go port's builder: conditions, subqueries
  (`where_in_sub`, `where_exists`, `where_sub`, `select_sub`, `table_sub`),
  joins by columns, by a function or to a subquery, unions, grouping and
  `having`, `scope`, JSON paths (`options->theme`) in conditions, selects,
  orders and updates, date parts, `where_past` and its relatives read from
  the application's clock, full-text and vector search, `limit_per`,
  locks with `skip_locked` and `no_wait`, typed aggregates
  (`sum[i64]`), upserts, `insert_using`, `returning`, and reads a page or a
  row at a time (`chunk_by_id`, `lazy_by_id`, `chunk`, `cursor`). Queries
  are values: each clause returns a new one.
- **Rows into structs**: by column name, with embedded structs,
  `@[laravel.db.Column(name: ..)]`, `@[laravel.db.Skip]` and
  `@[laravel.db.Embed]`. A query that reads whole rows treats a field
  without a column as a mistake.
- **Transactions**: `db.transaction`, savepoints for nested ones,
  `transaction_value`, `transaction_with_attempts` for deadlocks,
  `db.after_commit`, `db.outside`, and `db.begin` to manage one yourself.
- **Schema builder**: `schema.create`, `alter`, `rename`, `drop`, column
  types and modifiers, indexes and foreign keys, written for each database.
- **Migrations**: forward-only, each in a transaction with its record.
  `migrate` holds a lock in the database, so two deployments at once don't
  run a migration twice, and offers to create a missing database.
  `migrate:status`, `migrate:fresh`, `make:migration`.
- **Seeding**: `db:seed` in one transaction; seeders may call other
  seeders, and each runs once in a run.
- **Pagination**: `paginate`, `simple_paginate` and `cursor_paginate`, in
  Laravel's JSON shape, with `with_query_string`, `appends`, `with_path`
  and `on_each_side`. `r.page(15)` reads the page or the cursor from the
  request.
- **The clock**: `date.now(ctx)` reads the application's clock, which the
  test client stops and moves with `travel`, `travel_to`, `freeze` and
  `travel_back`.
- **Testing**: with `refresh_database`, a test never uses the database
  that `DATABASE_URL` names. On SQLite each client gets a database in
  memory. On PostgreSQL, MySQL and MariaDB each test program borrows a
  numbered copy beside yours, such as `laravel_test_1`, creates it when it
  must, and rebuilds it when your source changes. Each test runs in a
  transaction that is never committed.

### What Phase 2 doesn't have yet

Measured against the Go port's database layer, method by method:

- **Query builder**: every method of the Go builder has its V form, but
  `cursor` and `db.cursor` read the whole result from the driver before
  the loop starts, where the Go port streams it; values that the write
  leaves out (`validation.Sometimes`) wait for the validation package; and
  V has no decimal, uuid or IP address type, so those are read and written
  as text. Vector search is checked by its SQL only: no test server here
  has vectors.
- **Schema builder**: 49 of its 81 table methods. Missing: changing a
  column (`change`), check constraints, comments, generated columns,
  full-text, spatial and vector indexes, and reading a table's indexes and
  foreign keys. On SQLite, a change that needs the table rebuilt is an
  error that says so, where the Go port rebuilds the table.
- **Not started**: read and write connections (replicas), squashing
  migrations (`schema:dump`), `DB_TIME_PRECISION`, query logging and
  listeners, typed JSON columns, seeding a test database once
  (`seed_once`). Seven of the Go port's query tests wait for these, or for
  the schema builder's full-text indexes, check constraints and column
  collations.
- **Not tested**: TLS to a database server, and PostgreSQL through
  PgBouncer.

## The service container

PHP Laravel and the Rust port have a service container; the Go port has a
typed `Services` struct instead. This port has both, each as its port has
it. The container follows the Rust port's source: the same lifetimes, the
same rules and the same start-up order, with its error messages put in V's
names.

Register services while the application starts, in `bootstrap/app.v`:

```v
pub fn options() laravel.Options {
	return laravel.Options{
		// ...
		providers: [inspire.provider]
		register:  register
	}
}

fn register(mut app laravel.Registrar) {
	// Read and check settings now, so a missing one stops the application.
	mut env := app.env()
	key := env.require('STRIPE_KEY')
	// Built the first time something asks, then shared.
	app.singleton[Stripe](fn [key] (mut app container.Resolver) !&Stripe {
		return stripe.new(key)
	})
	// A contract: handlers ask for Geocoder, and tests swap in a fake.
	app.singleton_as[Geocoder](fn (mut app container.Resolver) !Geocoder {
		return Mapbox{}
	})
	// A service that needs another resolves it in its factory.
	app.singleton[Checkout](fn (mut app container.Resolver) !&Checkout {
		return &Checkout{
			stripe: app.resolve[Stripe]()!
		}
	})
}
```

`sample/` holds this as a running application, with a package of its own
and tests that swap its services for fakes.

Use services anywhere the application runs:

```v
pub fn store(mut r web.Request) web.Response {
	checkout := container.inject[Checkout](r) // a failure answers 500
	// ...
}

stripe := container.resolve[Stripe](ctx)! // commands, jobs, your own code
```

| To | Use |
| --- | --- |
| Register a finished value | `app.instance(&Pricing{...})`, `app.instance_as[I](value)` |
| Build once, on first use | `app.singleton[T](factory)`, `app.singleton_as[I](factory)` |
| Build every time, in the request that asks | `app.bind[T](factory)`, `app.bind_as[I](factory)`; the factory reads the request through `app.context()` |
| Build a struct from its `@[laravel.container.Inject]` fields | `app.singleton_struct[T]()`, `app.bind_struct[T]()`, or `app.build[T]()` in a factory |
| Resolve | `container.inject[T](r)` and `inject_as[I](r)` in handlers; `container.resolve[T](ctx)!` and `resolve_as[I](ctx)!` elsewhere |
| Check a service when the application starts | Resolve it in `booted`, or in a provider's `boot` |
| Swap a service in a test | `client.swap(&fake)`, `client.swap_as[I](fake)` |

The rules are the Rust port's. A singleton is built once, however many
threads ask first. Registering a type again replaces the earlier
registration. A resolution fails when the service isn't registered, when it
depends on itself (the error shows the chain, as in `A → B → A`), or when
its factory fails or panics; the next resolution builds it again.

**Service providers** are how a package adds itself to an application:

```v
pub const provider = laravel.ServiceProvider{
	name:     'inspire'
	config:   fn (mut cfg config.Config, mut env config.Env) {} // defaults
	register: fn (mut app laravel.Registrar) {
		app.singleton[Quotes](new_quotes)
		app.web_routes(routes)
		app.commands(console.Command(QuoteCommand{}))
		app.migrations(migrations)
	}
	boot:     fn (mut app container.Resolver) ! {} // start-up checks
}
```

All three functions are optional. The application starts in this order:
each provider's `config`, the application's `configure`, the framework's
own services (the database is one), each provider's `register`, the
application's `register`, the start-up checks, each provider's `boot`, and
the application's `booted`. So the application can replace anything a
package registers, and a boot hook that fails stops the application and
names the provider.

What differs from the Rust port, because of V:

- Rust finds `#[singleton]` and `#[bind]` functions at compile time. V
  can't find functions by attribute, so services are registered by a call.
- Rust resolves a handler's `Inject<T>` arguments. Here a handler calls
  `container.inject[T](r)`.
- A concrete service and an interface need two functions, `resolve` and
  `resolve_as`, because one returns `&T` and the other the interface.
- A provider is a struct of three optional functions, not a trait, as
  migrations, seeders and drivers already are in this port.
- Rust reads the current request from a task-local context. A factory here
  receives it as `app.context()`.
- Rust checks at start-up that every injected service is registered. V
  can't see what a handler will ask for, so resolve what must exist in
  `booted`.
- Typed configuration sections (`Section<T>`) aren't ported yet: read the
  environment in `register`.
- A provider can add routes, middleware, commands, migrations and seeders.
  The Rust port's other builders (views, events, schedule, mail, cache,
  queue) come with those subsystems.

## Differences from the Go port

A few things differ, because of what V allows:

- Route files export `web_routes` and `api_routes`: a function named `web`
  would clash with the `laravel.web` import in the same file.
- `insert(ctx, values)` takes one row, and `insert_many(ctx, rows)` several;
  `db.row({...})` makes a row for a list. `insert_returning` returns one
  row and `insert_many_returning`, `update_returning` and
  `delete_returning` a list, where Go chooses by the type in brackets.
- A subquery in a list has a method of its own (`where_in_sub`), and a
  JSON document is wrapped: `db.json(['en', 'de'])`. V has no overloads.
- Reads a page at a time are pulled, not ranged over:
  `pages.next()!` until it returns no rows, and `rows.next()!` with
  `rows.row`, so an error can't be missed and the loop can change its own
  variables.
- `pagination.transform(page, fn)` for Go's `page.Map(fn)`: a V method
  can't take a type of its own.
- An attribute is written with its module's whole path,
  `@[laravel.db.Skip]` and `@[laravel.container.Inject]`: V 0.5.2 doesn't
  match `db.Skip` to a module that is nested in another.
- V's times carry no zone, so a cursor writes a time in UTC where Go
  keeps the zone it was given in. Either reads the other's.
- When a join brings two columns of one name, the last wins, as in
  Laravel and the Go port.
- `db.in_list(items)` for Go's `db.In`, and `enumeration()` for `Enum()`.
- A single value that may be NULL is read as `db.Value`, since V's
  generics don't take option types: `value.string_or('')`.
- Go passes a `*db.DB` around; here the context carries the database, so
  `db.begin(ctx)` returns the transaction and `tx.context()` its context.
- A test client on a server database ends the clients made before it,
  since V has no hook that runs when a test function returns. Pass
  `keep_clients: true` to use two at once.
- The test database's copy is rebuilt when the application's source
  changes, not when the test binary does: V builds a different binary from
  the same source each time.
- `db.failure_of` also reports `.not_null_violation`, which the Go port
  doesn't distinguish, and `db:wipe` comes from PHP Laravel.
- Or-conditions such as `or_where_in` and `or_where_null` come from PHP
  Laravel.

Notes about the V compiler found along the way are in `spikes/README.md`.
