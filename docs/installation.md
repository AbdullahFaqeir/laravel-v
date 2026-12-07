# Installation

- [Meet Laravel for V](#meet-laravel-for-v)
    - [Why Laravel for V?](#why-laravel-for-v)
- [Creating an Application](#creating-an-application)
    - [Installing V](#installing-v)
    - [Linking the Framework](#linking-the-framework)
    - [Database Client Libraries](#database-client-libraries)
    - [Creating the Application](#creating-the-application)
- [Running the Application](#running-the-application)
- [Initial Configuration](#initial-configuration)
    - [Environment Based Configuration](#environment-based-configuration)
    - [Databases and Migrations](#databases-and-migrations)
- [Next Steps](#next-steps)

<a name="meet-laravel-for-v"></a>
## Meet Laravel for V

Laravel is a web application framework with expressive, elegant syntax.
Laravel for V brings it to the [V language](https://vlang.io): routing,
middleware, sessions, validation, an expressive database layer with
models and relationships, queues, mail, notifications, a Jinja template
engine, Inertia pages, a test client and much more, compiled into one
fast, self-contained binary.

It is a port of the official Go port of Laravel
([laravel/go-framework](https://github.com/laravel/go-framework)), with
the service container of the Rust port
([laravel/rust-framework](https://github.com/laravel/rust-framework)),
so code written for those reads naturally here, and much of what you know
from Laravel in PHP carries over.

<a name="why-laravel-for-v"></a>
### Why Laravel for V?

- **One binary.** Your application, its views and its schema dumps
  compile into one executable that starts in milliseconds.
- **Types all the way down.** Request input binds into structs, rows scan
  into structs, and a misspelt column, a wrong route name or a missing
  setting is reported before the first request is served.
- **Batteries included.** Everything a modern web application needs is in
  the box, with test fakes for each part.

<a name="creating-an-application"></a>
## Creating an Application

<a name="installing-v"></a>
### Installing V

Laravel for V needs V 0.5.2 at commit `3c1ca71` or later. Check yours
with:

```sh
v version
```

If you don't have V yet, follow the
[installation guide](https://github.com/vlang/v#installing-v-from-source).

<a name="linking-the-framework"></a>
### Linking the Framework

The framework lives in the `laravel/` directory of this repository.
Link it into V's module directory so applications can `import laravel`:

```sh
git clone https://github.com/AbdullahFaqeir/laravel-v
cd laravel-v
mkdir -p ~/.vmodules
ln -s "$PWD/laravel" ~/.vmodules/laravel
```

<a name="database-client-libraries"></a>
### Database Client Libraries

An application compiles only the database drivers it lists, so install
the client library of the database you use:

| Database | Driver | Debian and Ubuntu | macOS (Homebrew) |
| --- | --- | --- | --- |
| SQLite | `laravel.db.sqlite` | `libsqlite3-dev` | included |
| PostgreSQL | `laravel.db.postgres` | `libpq-dev` | `libpq` |
| MySQL, MariaDB | `laravel.db.mysql` | `libmysqlclient-dev` or `libmariadb-dev` | `mysql-client` or `mariadb-connector-c` |

<a name="creating-the-application"></a>
### Creating the Application

The `starter/` directory is a new application, the equivalent of
`laravel/laravel`. Copy it to start your own:

```sh
cp -r starter ~/code/example-app
cd ~/code/example-app
cp .env.example .env
v run . key:generate
```

`key:generate` writes a random `APP_KEY` into `.env`; the application
encrypts cookies, sessions and queued jobs with it.

The starter's pages are React components rendered through
[Inertia](inertia.md), so install its JavaScript dependencies and build
them once:

```sh
npm install
npm run build
```

<a name="running-the-application"></a>
## Running the Application

Run the application's migrations, then serve it:

```sh
v run . migrate          # creates storage/database.sqlite and its tables
v run . db:seed          # adds test@example.com, password "password"
v run .                  # serves on http://127.0.0.1:8000
```

Running the application without a command serves it. Every other
command is a sub-command of the same binary, just as Artisan is in
Laravel:

```sh
v run . list             # every command
v run . route:list       # every route
v run . about            # the application's settings
```

During development, `npm run dev` runs Vite's development server and
rebuilds and restarts the V server whenever a `.v`, `.html`, `.sql` or
`.env` file changes. Pages reload by themselves after a restart (see
[the reload stream](frontend.md#the-reload-stream)).

For production, build an optimized binary:

```sh
v -prod -o example-app .
./example-app migrate --force
./example-app
```

> [!NOTE]
> Build with `-W` while developing (`v -W run .`): warnings become errors,
> so a misspelt attribute name fails the build instead of being ignored.

<a name="initial-configuration"></a>
## Initial Configuration

<a name="environment-based-configuration"></a>
### Environment Based Configuration

Laravel for V is configured through environment variables, which the
`.env` file in your application's root sets during development. Every
variable has a sensible default, and every invalid or missing value is
listed at once when the application starts, before it serves a request.
See [Configuration](configuration.md) for the full list.

> [!WARNING]
> Your `.env` file should not be committed to source control, since each
> developer and server may need its own settings, and it holds secrets.

<a name="databases-and-migrations"></a>
### Databases and Migrations

The starter uses SQLite, with its database in `storage/database.sqlite`.
To use PostgreSQL, MySQL or MariaDB instead, list its driver in
`bootstrap/app.v` and set `DATABASE_URL`:

```v
import laravel.db.postgres

// in options():
//	drivers: [postgres.driver]
```

```ini
DATABASE_URL=postgres://laravel:secret@127.0.0.1:5432/laravel
```

`migrate` offers to create a database that doesn't exist yet. See
[Database: Getting Started](database.md).

<a name="next-steps"></a>
## Next Steps

Now that you have an application, you may be wondering what to learn
next. We recommend reading these pages first:

- [Configuration](configuration.md)
- [Directory Structure](structure.md)
- [Request Lifecycle](lifecycle.md)
- [Routing](routing.md)
- [Handlers](handlers.md)
- [Views](views.md) or [Inertia](inertia.md)
- [Models](models.md)
