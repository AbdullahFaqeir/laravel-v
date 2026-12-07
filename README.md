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
| 2 | Database: drivers, queries, schema, migrations, seeding, pagination | Done, and checked with 137 of the Go port's 138 database tests on four databases; stickiness across requests came with Phase 4's sessions |
| 3 | Models and validation | Done: single models, model queries, hooks, generated keys, every kind of relationship, route binding, model events, encrypted columns, factories and fakers (104 of the Go port's 107 model tests pass on four databases; the other three test Go-only features). Validation: the rules, messages, labels, nested and wildcard fields, database rules, typed request input, and upload types read from their bytes by a port of Go's `mimetype` library |
| 4 | Logging, sessions, cookies, CSRF, auth, authorization, views, Inertia, Vite | Done: application logging (Go's `log/slog`, LOG_CHANNEL's channels, request and command logs, reported errors), cookies, sessions, CSRF protection, auth (with password resets and email verification), authorization, Vite, the template engine (a port of MiniJinja), views, page head metadata and Inertia. Gate met: the starter's login, registration, password reset and email verification pages work end to end |
| 5 | Cache, Redis, queues, events, scheduling, mail, notifications, storage, HTTP client, test fakes | Begun early, because Phase 4's password resets and verification send mail: the cache, rate limiting, mail, signed URLs, the queue (with queued listeners, models carried by key and the context carried into jobs), background work, ticks, chains, batches, debounced jobs, task scheduling, notifications, the HTTP client, AWS signing, storage, the SES mailer, text messages, Slack, Redis, SQS, Laravel Cloud's managed queues and unique jobs, feature flags and the views' reload stream are done. Gate met: queued jobs survive a restart, and every subsystem has its test fake |
| 6 | Extras: broadcasting and WebSockets, search, feature flags, workflows, tracing, social login, Slack, SMS, processes | Begun: feature flags, Slack, SMS, processes, broadcasting, the Reverb WebSocket server, search (with Meilisearch, Typesense and Turbopuffer), workflows, social login and tracing are done; next is checking the guides against the Go and Rust ports |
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
npm install
npm run build            # or npm run dev: Vite, and the server rebuilt on changes
v run . migrate          # creates storage/database.sqlite and its tables
v run . db:seed
v run .                  # serves on http://127.0.0.1:8000
v run . route:list       # or: list, about, migrate:status, inspire
v -W test tests          # feature tests
```

The pages are React components rendered with Inertia
(`resources/js/pages`), as in the Go and Rust starters, and the root view
is `resources/views/app.html`.

Unlike the Go and Rust starters, this one has accounts, as Laravel's React
starter kit does (`handlers/accounts`, `routes/web.v`): log in (five failed
attempts for an email from one address wait a minute), log out, register,
forgot and reset password, email verification, and a dashboard for users
who verified their email. The reset and verification emails are queued;
with `MAIL_MAILER=log` and `QUEUE_CONNECTION=sync` they appear in the log.
`tests/feature/auth_test.v` checks each flow (20 tests). The kit's
settings pages (profile, password, appearance) and password confirmation
aren't here yet.

Build with `-W` (warnings are errors), so a misspelled attribute name fails.

## Tests

`./test.sh` runs everything. The database suites in `dbtests/` always run on
SQLite, and on each server whose URL you set:

```sh
LARAVEL_TEST_POSTGRES_URL=postgres://postgres@127.0.0.1:5432/laravel \
LARAVEL_TEST_MYSQL_URL=mysql://root@127.0.0.1:3306/laravel \
LARAVEL_TEST_MARIADB_URL=mariadb://root@127.0.0.1:3307/laravel ./test.sh
```

`dbtests/suite` holds this port's own checks. The rest of `dbtests/` is
the Go port's database tests, written again in V, each building what the
Go test builds and expecting what it expects: `dbtests/gosuite` (queries,
the builder, pagination, the schema builder, JSON columns, transactions,
times, raw statements, decimals, text types, encrypted values,
concurrency and vectors), and its replica, listener, migration, schema
dump, connection, prepared statement and encryption tests in the files
beside it. All of the Go port's 138 database tests run here but one,
`TestWithinJoinsTheTransactionThatBeganOnTheConnection`, which checks
`*db.DB` handles that V doesn't have: a V query finds its transaction
through its context. The tests of Go's `database/sql` methods run as
the V driver's counterparts. Vector search needs pgvector on PostgreSQL
(`postgresql-16-pgvector`); MariaDB has vectors from 11.7, so on MariaDB
10.11 that test checks nothing.
`laravel/pagination` carries the Go
port's twelve pagination tests the same way.

Two parts are checked against the Go port's code itself, not only its
tests:

- **The schema builder's SQL.** The Go port's blueprint and grammar code
  was run over 49 table definitions on four dialects
  (`laravel/schema/testdata/go_scenarios.go.txt`). The V builder must
  write the same 558 statements, character for character, and refuse the
  same 52 definitions (`go_schema_sql.txt`).
- **Plurals and singulars.** `laravel/str/testdata/pluralize_words.tsv`
  holds 6,418 words with the answers of go-pluralize 0.2.1, the library
  the Go port uses. The V inflector also agreed with it on all 274,137
  words of an English word list.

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
  drops one that broke. `max_lifetime` replaces a connection that has been
  open too long, which spreads connections across replicas again after a
  failover. Named connections, and `init` statements for each new
  connection.
- **Logging and tracing**: a connection's `logger` logs each statement at
  the debug level with its SQL, how long it took and the dialect; an
  application's `logger` option is given to all of its connections.
  `db.quiet(ctx)` leaves a context's statements out. Inside a span, each
  statement is a span, named as the Go port names it, with the SQL's
  comments and literals taken out (see Phase 6: tracing).
- **Streams and cancellation**: `cursor` and `db.stream` read a row at a
  time from the driver. Prepared statements (`db.statement`), several
  result sets from one call (`db.select_sets`), and a context that is
  canceled or past its deadline interrupts the statement on the server.
  Concurrent work in one transaction (`db.concurrent`) takes turns, as in
  the Go port.
- **Types**: decimals (`numeric.Decimal`) keep every digit, civil dates
  (`date.Date`), types with `db_text` and `from_db_text` methods (uuids,
  addresses) are stored as text, and `crypt.Encrypted[T]` columns are
  encrypted with the application's key, in Laravel's payload format.
- **Read replicas**: `DB_READ_HOSTS` lists them and `DB_WRITE_URL` names
  a separate writer. A select outside a transaction runs on a replica;
  writes, transactions, locking reads and the schema builder run on the
  writer. After a request or a command writes, its reads go to the writer
  too (`DB_STICKY=false` turns that off). `db.writer(r)` reads the writer
  for one query, and `db.read_from_writer(r)` for the rest of the request.
- **Time precision**: a connection keeps 6 digits of a second
  (`DB_TIME_PRECISION`, 0 to 6). Queries cut the times they write to it,
  so the database never rounds one into the future, and the schema
  builder's time columns keep the same digits.
- **Listeners**: a connection's `listener` is called after every statement
  that succeeds, with its SQL, how long it took, and the connection's
  name.
- **Raw queries**: `db.select[T]`, `db.select_one[T]`, `db.exec`,
  `db.unprepared`, with `?` placeholders on every database, lists that
  expand (`db.in_list`), and rows of values (`db.tuples`).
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
  `@[laravel.db.Column(name: ..)]`, `@[laravel.db.Skip]`,
  `@[laravel.db.Embed]`, and `@[laravel.db.JsonColumn]` for a list, a map
  or a struct kept in a JSON column. A query that reads whole rows treats
  a field without a column as a mistake.
- **Transactions**: `db.transaction`, savepoints for nested ones,
  `transaction_value`, `transaction_with_attempts` for deadlocks,
  `db.after_commit`, `db.outside`, and `db.begin` to manage one yourself.
  A connection's `statement_savepoints` keeps a PostgreSQL transaction
  usable after a statement fails.
- **Schema builder**: `schema.create`, `alter`, `rename` and `drop`, with
  every column type, modifier, index and foreign key option of the Go
  port: generated columns, comments, checks, full-text, spatial and vector
  indexes, `change()`, `after`, table options, and MySQL's `instant` and
  `lock`. It reads a database too: `schema.tables`, `views`, `columns`,
  `indexes`, `foreign_keys`, `has_index`. SQLite can't make some changes
  to a table, so for those the table is made again with its rows, indexes
  and triggers.
- **Migrations**: forward-only, each in a transaction with its record.
  `migrate` holds a lock in the database, so two deployments at once don't
  run a migration twice, and offers to create a missing database.
  `migrate:status`, `migrate:fresh`, `make:migration`.
- **Schema dumps**: `schema:dump` writes the database's schema and its
  migration records to `database/schema/<connection>-schema.sql` with the
  database's own client (`pg_dump`, `mysqldump` or `sqlite3`), and
  `--prune` deletes the migrations it squashes. `migrate` loads the dump
  into a database that has run no migrations, then runs the ones made
  since; `--schema-path` loads another file, and `--schema-only` runs no
  migrations. The starter's `database/schema/schema.v` embeds the dumps in
  the binary (`laravel.Options.schema`), and `schema:dump` rewrites it to
  list each dump, so a pruned application can build its database without
  the files on disk.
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
  must, and rebuilds it when your source or schema dumps change. Each
  test runs in a transaction that is never committed. `seed_once` seeds
  that copy once with the seeders you name and commits their rows, so
  every test starts with them; on SQLite they run in each test.

### What Phase 2 doesn't have yet

Measured against the Go port's database layer, method by method, two
things waited for later packages, and Phase 4 brought both:

- A person's reads stay on the writer across requests after a write with
  `middleware.PreventStaleDatabaseReads` (after StartSession): for two
  seconds after a request that wrote, by default, the session's requests
  read the default connection from its writer. A write in a transaction
  counts once it commits.
- The application logs to the channels that `LOG_CHANNEL` lists, with
  request logs and reported errors (see "Phase 4: logging"); the `logger`
  option still replaces it.

Not tested: TLS to a database server, PostgreSQL through PgBouncer,
PostGIS's spatial columns (checked by their SQL only) and vectors on
MariaDB 11.7.

## Phase 3: models

A model is a plain struct with an `id` field and a field for each column.
It needs no base struct:

```v
struct Post {
pub mut:
	id         i64
	title      string
	slug       string
	body       ?string
	votes      i64
	status     string @[laravel.db.Default]
	created_at time.Time
	updated_at ?time.Time
}

posts := model.query[Post]().where_gt('votes', 100).latest('id').get(r)!
post := model.find[Post](r, r.path_value('post'))!

mut fresh := Post{title: 'My first post', slug: 'my-first-post'}
model.create(r, mut fresh)!
model.update(r, mut fresh, {'title': 'A better title'})!
```

- **Table**: the struct's name in snake case, made plural (`BlogPost` is
  `blog_posts`), or what a `table_name() string` method returns.
- **Reading**: `model.query[T]()` has every clause of the query builder.
  Each clause checks the column it names against the model's fields and
  qualifies it with the table, so a misspelt column fails with the list
  of the model's columns, and a join can't make a name ambiguous. `find`
  parses a key from text to the type of the `id` field, and a key that
  can't be one is not found.
- **Writing**: `create`, `create_many`, `update`, `save`, `increment`,
  `decrement`, `delete`, `destroy`, `first_or_create`, `update_or_create`,
  `upsert`, `insert_many`, `replicate`, `refresh`, `fresh`. `update` writes
  only the columns whose value changes and reads those back; a write
  reads its row from the writer, not from a read replica.
- **Timestamps** are the fields named `created_at` and `updated_at`. A
  field marked `@[laravel.db.Default]` is left out of an insert when it
  is zero, so the database's default applies, and is then read back.
- **Keys**: the database assigns an integer `id`. A string `id` marked
  `@[laravel.db.Uuid]` gets a version 7 UUID on insert, and one marked
  `@[laravel.db.Ulid]` a ULID.
- **Hooks**: a model with a `creating`, `updating` or `deleting` method
  runs it in a transaction with the write:

  ```v
  fn (mut a Article) creating(ctx context.Context) ! {
  	a.slug = slug(a.title)
  }

  fn (a Article) updating(ctx context.Context, mut values db.Values) ! {
  	if a.locked {
  		return error('the article is locked')
  	}
  }

  fn (a Article) deleting(ctx context.Context) ! {}
  ```

- **`laravel.str`** also has `random`, `password`, `uuid`, `uuid7` and
  `ulid`.

### Relationships

A relationship is a field with an attribute. One related model is an
optional reference, and many are an optional list; `none` is a
relationship that isn't loaded:

```v
struct Post {
pub mut:
	id      i64
	user_id i64
	title   string

	user           ?&User     @[laravel.model.BelongsTo]
	comments       ?[]Comment @[laravel.model.HasMany]
	comments_count ?int       @[laravel.model.WithCount]
	tags           ?[]Tag     @[laravel.model.BelongsToMany]
}

posts := model.query[Post]().with(['user', 'comments.user']).with_count(['comments']).get(r)!
for post in posts {
	author := post.user or { continue }
	println('${post.title} by ${author.name}: ${post.comments_count or { 0 }} comments')
}
```

Reading a relationship's field never runs a query. `with` loads the ones
you name, with one query for each however many models there are, and
JSON leaves out the ones that aren't loaded.

- **Kinds**: `BelongsTo`, `HasOne`, `HasMany`, `BelongsToMany`,
  `HasOneThrough` and `HasManyThrough`, with the Go port's options and
  naming rules: `@[laravel.model.BelongsTo(foreign_key: 'author_id')]`,
  `HasMany(foreign_key: .., local_key: ..)`,
  `BelongsToMany(table: .., parent_column: .., related_column: ..)`,
  `HasOne(of_many: 'latest')` (or `oldest`, `max:column`, `min:column`),
  `HasManyThrough(through: 'environments.deployments')`.
- **Loading**: `with`, `load`, `load_many`; a dot loads a relationship of
  the related models. `model.with_query(query, 'posts', fn)` adds clauses
  to the related models' query, and a limit there counts for each parent.
- **Filtering**: `has`, `doesnt_have`, `where_relation`, `has_count`,
  `order_by_count`; `model.where_has(query, 'posts', fn)`,
  `where_doesnt_have`, `where_has_count`, `model.where_belongs_to(query,
  'user', user)`.
- **Counts and other aggregates**: fields marked `WithCount`,
  `WithSum(of: 'posts.votes')`, `WithAvg`, `WithMin`, `WithMax` and
  `WithExists(of: 'posts')`, filled by `with_count`, `with_sum` and so on,
  or `load_count`... for a model you have.
- **One model's related models**:
  `model.related[Comment, Post](post, 'comments').latest('id').limit(5).get(r)!`.
- **Join tables**: `attach`, `attach_with`, `detach`, `sync`, `sync_with`,
  `toggle`, `update_join_row`. A join-row model reads a related model with
  its row of the join table: a struct that embeds the model and marks a
  struct of the join row's columns,

  ```v
  struct ArticleTag {
  	Tag
  	join Tagging @[laravel.model.Join]
  }
  ```

  and a join row that declares `created_at` and `updated_at` gets them
  stamped.
- **Creating related models**: `create_related`, `create_many_related`,
  `relate`, `associate`, `associated`.
- **Loading what's missing**: `load_missing` and `load_many_missing` load
  only the relationships whose fields are empty; `refresh` reloads the
  ones the model holds.
- **Scopes**: a relationship with `scope: 'popular'` holds the related
  rows that the related model's scope keeps. The related model names its
  scopes in one method:

  ```v
  fn (p Post) scope(name string, q model.Builder[Post]) ?model.Builder[Post] {
  	return match name {
  		'popular' { q.where('votes', '>', 100) }
  		else { none }
  	}
  }
  ```

### Polymorphic relationships

A `MorphTo` field holds one of several models, as an optional sum type
of them. Its columns are the field's name followed by `_type` and `_id`,
and the type column holds each model's morph name: its name in snake
case, or what a `morph_name` method returns.

```v
type Commentable = Post | Video

struct Comment {
pub mut:
	id               i64
	body             string
	commentable_type string
	commentable_id   i64
	commentable      ?Commentable @[laravel.model.MorphTo]
}

struct Post {
pub mut:
	id       i64
	title    string
	comments ?[]Comment @[laravel.model.MorphMany(name: 'commentable')]
	tags     ?[]Tag     @[laravel.model.MorphToMany(name: 'taggable')]
}
```

`MorphOne`, `MorphMany`, `MorphToMany` and `MorphedByMany` read their
rows by the parent's morph name. Loading a `MorphTo` relationship runs one
query for each type of model, `model.with_query` constrains one type,
`has` and `doesnt_have` look in each type's table, and
`model.find_morph[Commentable](r, 'post', key)` finds a model by its
morph name and key.

### Route binding

```v
post := model.from_route[Post](r, 'post')!
comment := model.related[Comment, Post](post, 'comments').from_route(r, 'comment')!
```

`from_route` finds a model by the column a route names after a colon
(`/posts/{post:slug}`), or the column the model's `route_key_name` method
names, or its id. The parameter is read as the column's field type, and
text that can't be one, or a key that finds no row, answers 404. On a
model query it keeps the query's clauses, so a nested route finds only
its parent's own child. `from_route_by` names the column itself.

### Events, encrypted columns and factories

`laravel.event` is the Go port's event package. An event is a plain
struct, and a listener is a function of that one type:

```v
event.dispatch(ctx, events.PostPublished{id: post.id})!

pub fn all() []event.Listener {
	return [event.listen(notify_followers)]
}
```

Listeners are registered with `laravel.Options.listeners`. Inside a
transaction a dispatch waits for the commit, `listen_at_dispatch` runs at
once, and `event.muted(ctx)` dispatches nothing. Model writes dispatch
`model.Created`, `model.Updated` (with the changed columns, `before` and
`after`) and `model.Deleted`. `laravel.eventtest` fakes the dispatcher
in tests and asserts what was dispatched.

A `crypt.Encrypted[T]` field is a column encrypted with the
application's key in Laravel's format; it reads as the plain value,
writes take the plain value, and a column written again moves to the
current key.

`laravel.factory` is the Go port's factories and faker:

```v
pub fn user() factory.Factory[models.User] {
	return factory.new(fn (fake &factory.Faker) models.User {
		return models.User{
			name:     fake.name()
			email:    fake.unique().email()
			password: fake.password()
		}
	})
}

users := factories.user().state(factories.unverified).create_many(ctx, 3)!
posts := factory.has(factories.user(), 'posts', 2, factories.post()).create(ctx)!
```

States, sequences, `for_model`/`for_factory`, `has`, `has_one`,
`attach`, `recycle`, `after_making` and `after_creating` are there. A
seed gives the same values as the Go port's faker: `laravel.pcg` is Go's
`math/rand/v2` generator, and 876 values were compared. Test clients
share one faker (`client.faker()`), and `db:seed` runs with one.
`laravel.hash` hashes passwords with bcrypt as the Go port does
(`BCRYPT_ROUNDS`, 4 rounds in tests).

Where models differ from the Go port's:

- A model query's clauses take a list where the query builder takes any
  number of arguments: `group_by(['status'])`, `select(['id'])`,
  `in_order_of('status', ['draft', 'published'])`,
  `where_raw('votes > ?', [100])`. V 0.5.2 refuses a call chained after a
  method of a generic struct that takes a variable number of arguments.
  For the same reason, a call that takes any number of arguments can't
  be written inside a model query's chain (`db.raw(...)`,
  `db.table('x').select('id')`): put its result in a variable first.
- Sums and other aggregates, `pluck` and `value` are read through
  `column`, which checks the column and writes it with the table as the
  Go port's builder does: `model.query[Post]().column('votes').sum[i64](r)!`.
  A method of a generic struct can't take a type of its own.
  `to_query()` gives the plain query.
- A column that a model's query doesn't have is an error when the query
  runs, where the Go port stops the program when the clause is written.
- A method named like a hook with other parameters is an ordinary method
  and never runs, where the Go port stops the program.
  `model.hooks_of[Article]()` lists the hooks a model has, for a test.
- A key made by the program is a string marked `Uuid` or `Ulid`; V has
  no UUID type for the Go port's unmarked `uuid.UUID` field.
- A struct that spans several columns is passed to a write as
  `db.embed('total', money)`.
- A relationship's field is `?&User` or `?[]Comment`, where Go has a
  pointer or a slice: V's lists have no nil to mean "not loaded".
- A function that takes the related model's type is a function of the
  `model` module, not a method of the query: `model.where_has(query,
  'posts', fn)`, `model.with_query(...)`, `model.related[Comment,
  Post](post, 'comments')`. A V method can't take a type of its own.
- A related model names its relationship scopes in one `scope(name,
  query)` method, where Go names a method for each: V can't call a method
  by a name it learns when the program runs without a cost to every
  build.
- An empty optional column is left out of JSON, where Go writes `null`.
- A `MorphTo` field is a sum type that lists its models, where Go has an
  interface and a list of models in `laravel.Options.Morphs`. A sum type
  has two models or more. V's JSON writes a sum type's value with its
  type's name in `_type`, which the Go port doesn't.

## Phase 3: validation

`laravel.validation` checks input against rules on a struct's fields, as
the Go port's `validation` package does, and its rules live in
`laravel.validation.rule`:

```v
s := SignUp{}
errs := validation.validate(ctx, &s, rule.field(&s.email, rule.required, rule.email),
	rule.field(&s.password, rule.required, rule.password.min(12)),
	rule.field(&s.tags, rule.each(rule.max(20))))!
```

Every rule of the Go port is here, with Laravel's English messages,
labels, `:attribute` replacements, wildcards (`items.*.sku`), nested
structs that bring their own rules, `rule.when` for conditional rules,
`sometimes` fields, and `unique` and `exists` on the database. A V
struct has no reflection, so a compile-time description of its fields
("shape") stands in for Go's `reflect`.

Several parts are ports of the Go libraries the rules rely on, checked
against them case by case:

- **`laravel.regexp`** for `regex` and `not_regex`: Go 1.27's RE2 syntax,
  parser and errors, with a linear-time matcher. 50,355 patterns (Go's own
  regexp tests, RE2's search tests and random patterns) and 1.2 million
  matches agree with Go.
- **`laravel.idna`** for `email` and `url` host names: Go's IDNA and NFC.
  3,557 IDNA and 30,067 NFC cases agree.
- **`laravel.unicode`**: Go 1.27's Unicode 17 tables for letters, case
  mapping and the `alpha` rules.
- **`date_format`** takes Go time layouts (`'02/01/2006'`), through a port
  of `time.Parse` and `Time.Format`; 43,000 cases agree with Go run in UTC.
- **`timezone`** takes the names of Go 1.27's embedded tzdata (2026c).
- **`laravel.numeric`** and **`laravel.date`**: exact decimals and civil
  dates, for `decimal`, `multiple_of` and the date rules.
- **`laravel.mimetype`** for `image`, `mimes`, `extensions` and an
  upload's `content_type()` and `extension()`: gabriel-vasile/mimetype
  1.4.16, the library the Go port uses, with its 203 formats in the same
  tree. 43,603 inputs (its own tests, every string in them, and their
  prefixes) give the same type, extension and answer from every detector
  as Go (`mimetype/testdata`, made by `tools/mimetype/vectors_test.go`),
  and so did 251,002 inputs from 2,914 files of a Linux system and Go's
  test data.

Laravel's own fixtures, as the Go port keeps them, pass in all ten files
(dates, sizes, decimals, membership, shapes, patterns, addresses and
the rule catalog), but for the cases V can't express, which are marked. About
70 of the Go port's rule tests are ported in `rule/rule_test.v`.

Where it differs from the Go port:

- V enums read as their names, as Go's text-marshaled enums do, and a
  database rule passes an enum as its number.
- An empty list reads as null when a struct is checked alone: V's lists
  have no nil.
- `rule.text` is Go's `String` rule, `rule.one_of` is `In` and
  `validation.rules_for` is `For` (`in`, `string` and `for` are V names).
- A field that is an option is named with `rule.field_named('bio', ...)`:
  V can't take the address of an option field.
- The Go tests that expect a panic aren't ported: a V test can't recover
  from one.
- `date_format` and `timezone` behave as Go does on a server whose local
  zone is UTC and that has no zoneinfo files of its own beyond Go's.

### Typed request input

`laravel.web` binds a request's JSON, form or multipart body into a
struct and validates it, as the Go port's `Request.Validate` does:

```v
form := r.validate[StorePost]() or { return web.fail(err) }
filters := r.query[IssueFilters]() or { return web.fail(err) }
```

- `bind`, `validate`, `validate_in` (named error bags) and their `_into`
  forms; `query` keeps a field's default when the query sends it blank or
  invalid, and checks the rules against the defaults it keeps.
- Uploads bind into `?&web.Upload` and `[]&web.Upload` fields;
  multipart parsing is a port of Go 1.27's `mime/multipart`, checked
  against it on 4.3 MB of cases.
- A form's `authorize(mut r)` and `request_rules(mut r)` methods run, its
  own and those of the structs it embeds or holds.
- Transforms are attributes: `email string @[laravel.validation.Lowercase]`;
  the `TrimStrings` and `ConvertEmptyStrings` middleware apply too.
- JSON integers past 2^53 stay exact, and a body's depth, field count and
  key sizes are limited as Go limits them.
- A field marked `@[skip]` or `@[json: '-']` is V's unexported field:
  input never reaches it, but `distinct` and `different` still compare it.
- An alias of a scalar (`type Role = string`) binds and compares as the
  scalar, as Go's defined types do.

The Go port's web validation tests are ported in `web/validate_test.v`
(67 tests, with its upload sniffing test), but for big integers, text
unmarshalers, embedded interfaces and pointers, and panics, which V
doesn't have or can't test.

## Phase 4: logging (started)

`laravel.log` is a port of Go's `log/slog`, which the Go port logs with:
the same levels, attributes, groups, and text and JSON handlers. 3,000
cases run through Go's slog (`tools/slog`) print the same bytes in V.

```v
log.from(r).info(r, 'Order placed.', log.attr('order', order.id), log.group('customer',
	log.attr('id', user.id)))
ctx := log.with(r, log.attr('tenant', 'acme')) // every later line carries tenant=acme
```

The application builds its logger from LOG_CHANNEL as the Go port does:
`stderr`, `stdout`, `daily` (a file a day in `storage/logs`, keeping
LOG_DAILY_DAYS of them) and `laravel-cloud-socket`, with LOG_LEVEL,
LOG_FORMAT and each channel's own LOG_<NAME>_LEVEL and LOG_<NAME>_FORMAT.
JSON lines have UTC times, lowercase levels, `message`, and `log.with`
values under `context`. Every line logged with a request's context carries
its `request_id` (and Laravel Cloud's `cloud_request_id`), and a command's
lines carry `command`. Each request is logged with its status and
duration, as a short line on a local terminal; server errors and failed
commands are reported at the error level with their type; a command's
report is left out of the terminal, where the console prints it.
`Options.logger` replaces the logger and `Options.log_handler` wraps it.
`laravel.terminal` paints console output with the Go port's tones.

Where it differs from the Go port:

- A level for a package (`LOG_LEVEL=info,sms=debug`) applies to a logger
  that names its package with `in_package('app/sms')`: V can't see who
  called a function. Database statements are logged as `laravel/db`.
- A time.Duration is a number to V, so `log.attr` logs it as one; write
  `log.duration(key, d)` for Go's 1.5s.
- A hidden value
  is written as JSON when it's added, so `log.with_hidden` takes a value
  of any type V's JSON writes, and reads back with `log.hidden[T]` as
  strictly as Go's json.Unmarshal reads it. A reported error
  has no `location` or `stack`, which Go reads from its runtime.

## Phase 4: cookies, sessions and CSRF

The web group runs `EncryptCookies`, `StartSession` and
`ValidateCSRFToken`, as the Go port's does.

```v
return web.text('Saved').with_cookie(cookie.forever('theme', 'dark'))
theme := r.cookie_value('theme')

mut s := r.session()
session.put(mut s, 'cart.items', items)
count := session.value[int](mut s, 'cart.count') or { 0 }
return web.back().with('status', 'Profile saved.')
```

- `laravel.cookie` writes and reads cookies as Go's `net/http` does, and
  encrypts them with Laravel's prefix; a response's cookie takes the
  session cookie's path, domain, Secure and SameSite, and one too large
  for a browser fails in debug and testing.
- `laravel.session` keeps values under dot paths, flash data, old input
  without passwords, error bags and the CSRF token. SESSION_DRIVER picks
  the store: `cookie` (the whole session in the encrypted cookie),
  `file` (`storage/framework/sessions`), `database`
  (`session.create_table` makes the table), `redis` (the Redis
  connection SESSION_CONNECTION names) or `memory`, or a store the
  application or a provider adds; SESSION_ENCRYPT encrypts what a store
  keeps, and SESSION_LIFETIME's expired sessions are swept by a lottery.
- `ValidateCSRFToken` passes requests the browser marks same-origin
  (`Sec-Fetch-Site`) and ones that carry the session's token in `_token`,
  `X-CSRF-TOKEN` or `X-XSRF-TOKEN`; it sets the `XSRF-TOKEN` cookie.
- The test client keeps a cookie jar, sends `Sec-Fetch-Site: same-origin`
  as a browser would, and has `with_cookie`, `with_header`,
  `new_browser` and the cookie assertions; a test response holds the
  request it answered, with its session.

The Go port's cookie, session, session store, cookie middleware, session
middleware and CSRF tests are ported, the database store's on four
databases.

## Phase 4: auth and authorization

`auth.Session[User]{}` in the web middleware group (after StartSession)
keeps the logged-in user's ID in the session, with a remember-me cookie;
`auth.via[User](find)` is a request guard that finds the user itself,
such as by an API token:

```v
route.post('/login', fn (mut r web.Request) web.Response {
	form := r.validate[LoginForm]() or { return web.fail(err) }
	auth.attempt(mut r, form.email, form.password, form.remember) or { return web.fail(err) }
	return auth.redirect_intended('/dashboard')
})
u := auth.user[User](r) or { return web.text('guest') }
```

- `attempt`, `login`, `logout`, `validate` (no session needed),
  `check_password`, `update_password` (which ends the user's other
  sessions) and the `current_password` rule. Logging in gives the session
  a new ID, and an outdated password hash is rehashed.
- `Authenticate`, `RedirectIfAuthenticated` and `RequireVerifiedEmail`
  middleware; a guest is a 401 that sends a browser to the `login` route
  and remembers the page it wanted.
- Abilities decide what a user may do: `auth.ability[User](check)` denies
  guests, `auth.guest_ability[User](check)` also asks for them; `authorize`,
  `can`, `allows` and `authorize_for` check one, and `deny`,
  `deny_as_not_found` and `deny_with_status` refuse with a 403, 404 or
  another status. A form's `authorize` runs before its rules.
- `auth.with_user(ctx, user)` for a job or command; the test client's
  `acting_as(user)` and `with_token(token)`.
- `Options.users: [laravel.users[User](ActiveUsers{})]` replaces
  `auth.ModelUsers` for a user type on every route.

- Password resets: `auth.send_reset_link[User](mut r, email)` mails a
  link to the route named `password.reset` (with `{token}`), and
  `auth.reset_password[User](mut r, email, token, password)` sets the
  password and ends the user's other sessions. A link works once, for an
  hour; the cache keeps a keyed hash of its token, and asking again within
  a minute sends nothing. `validate_reset_token` checks a link without
  using it, and `send_reset_link_with` sends an email of your own.
- Email verification: `auth.send_verification_link(r, user)` mails a
  signed link to the route named `verification.verify` (with `{id}` and
  `{hash}`), and `auth.verify_email[User](mut r)` checks it and marks the
  email verified (`ModelUsers` does; another `Users` implements
  `mark_email_as_verified`). Another user's link is
  `auth.InvalidVerificationLink`, a 403.
- The application doesn't start when `password.reset` or
  `verification.verify` lacks a parameter the links fill.

The user type is a `mail.Recipient` (a `mail_address()` method) for the
built-in emails, whose views are `laravel::auth.reset-password` and
`laravel::auth.verify-email`. The Go port's auth tests are ported, with its
reset, verification and throttle tests.

## Phase 4: templates

`laravel/jinja` is a port of MiniJinja 2.24, the Jinja engine the Rust
port renders its views with: the lexer, parser, compiler, VM, every
built-in filter, test and function, template inheritance, includes,
imports, macros, `call` blocks, recursive loops, auto escaping (HTML and
JSON by file name), the three undefined behaviors and the printf-style
`format` filter.

```v
mut env := jinja.new_environment()
env.add_template('hello.html', 'Hello {{ name }}!')!
tmpl := env.get_template('hello.html')!
html := tmpl.render(jinja.from_json('{"name": "<World>"}')!)! // Hello &lt;World&gt;!
```

Filters, tests and functions are V functions of the state and their
arguments; `jinja.string_arg` and friends read arguments as MiniJinja's
typed parameters do, failing on undefined in strict mode.

It is checked against MiniJinja's own tests: all 22 lexer snapshots
(custom syntax, line statements and line comments included) and all 158
template snapshots render byte for byte the same, errors and `debug()`
output included; the six block fragment snapshots; all 191 checks of the
format filter; and 82 of the inline tests of its environment, template,
undefined, macro, filter, test, state, loader and value suites.
MiniJinja's optional features are there too, off by default as the Rust
port leaves them: custom syntax (`env.set_syntax(jinja.SyntaxConfig.builder()...build()!)`),
fuel (`env.set_fuel(10_000)`, then `out_of_fuel`), and Unicode
identifiers with Unicode case folding in sorts (`env.unicode = true`,
from the tables of the crates MiniJinja uses), custom auto-escape
formats for a formatter of the application's
(`jinja.auto_escape_custom('markdown')`), and serde-style
deserialization (`jinja.deserialize[T](value)`, `via_deserialize[T]`
for an argument). MiniJinja's 40 parser and 4 compiler snapshots match
too: the tree and the instructions print as Rust's Debug prints them. Instructions run through a
handler table so that a macro calling itself uses little stack; the
default recursion limit (500) stops runaway recursion with an error
long before the stack ends, under tcc as well as gcc.

## Phase 4: views

Views are Jinja templates in `resources/views`, rendered by `laravel/jinja`
with the Rust port's helpers. A handler returns one with `web.view`; its
data is a struct, whose fields the view reads by name, or a map:

```v
pub fn index(mut r web.Request) web.Response {
	users := model.query[models.User]().order_by('name').get(r) or { return web.fail(err) }
	return web.view('users.index', UsersPage{
		title: 'Users'
		users: users
	})
}
```

- Names use dots for directories (`users.index` is `users/index.html`),
  in `extends`, `include` and `import` too. `view.exists(r, name)` checks
  for one, and `view.render(ctx, name, data)` renders one to a string.
- `Options.views` embeds the views in the binary (a map of paths to
  contents); without it they are read from disk. In debug mode they are
  read from disk on every render, so an edit shows on the next request.
- Helpers: `head()`, `vite(..)`, `vite_react_refresh()`, `csp_nonce()`, `url(..)`,
  `route(name, ..)` (named routes, filled by position, by name or from a
  map's `id`), `attributes(..)` for components, `csrf_token()`,
  `csrf_field()`, `session(..)`, `old(..)` and `error(..)`; the filters
  `js`, `date` (Jiff's strftime, any IANA time zone), `for_humans` and
  `compact_for_humans`; and `app_name` and `app_url`. `errors` and
  `form_errors` need no guards.
- Data shared with every view (`Options.with_views` and `v.share`), with
  a request's views (`view.share(mut r, ..)` in a middleware), markup
  (`.with_html`), fragments (`.fragment('list')`), validation errors given
  to the view itself (`.with_error`, `.with_errors`), `route.view`,
  namespaces for packages' views with `vendor/` overrides, and filters and
  functions of your own (`v.jinja(fn (mut env jinja.Environment) {..})`).
- An application's `errors/404.html`, `errors/4xx.html` or
  `errors/5xx.html` renders its error pages.
- A template that fails names its file and line, and the helper that view
  data of the same name hides.
- Tests: `assert_view_is`, `assert_view_has`, `assert_view_where`,
  `assert_view_present` and `assert_view_missing`.

The Rust port's view tests that apply are ported (`laraveltest/view_test.v`),
with the date tests and the component attribute guide. Not yet: feature
flags in templates, other template engines, and the page that reloads
itself when the server restarts.

## Phase 4: page head metadata

`laravel/head` ports the Go port's `head` package: a page's title,
description, canonical link, robots, Open Graph and Twitter tags, theme
colors, icons, preloads, feeds, links and JSON-LD, built in layers.
`Options.head` sets the defaults and the error pages' head, a router or a
route adds its own with `.with_head(head.Head{..})`, and a handler calls
`head.merge(r, head.Head{..})`. Views render the tags with `head()` (or
`head(title)`), and Inertia pages receive them as their `head` prop and
in the root view's `inertia_head`.

```v
head.merge(r, head.Head{
	title:   post.title
	images:  [head.Image{url: '/images/hero.jpg', alt: post.title}]
	schemas: [head.schema(jsonld.Article{headline: post.title})]
})
```

`head.paginated(posts)` keeps a paginator's page in the canonical link
and adds prev and next links. `laravel/head/jsonld` has the Go port's
schema.org types; `head.schema(value)` takes them, or any struct or map
with a `schema_type()` method. Tests read the head with `assert_title`,
`assert_meta`, `assert_meta_missing`, `assert_link`, `assert_link_missing`
and `assert_schema`. The Go port's head tests are ported
(`laraveltest/head_test.v`).

`laravel/jsontext` writes JSON as Go's `encoding/json` does with
`Deterministic` (a struct's fields in order, a map's keys sorted, Go's
number format, HTML escaping when asked), so the JSON-LD and Inertia's
page object match the Go port's byte for byte.

## Phase 4: Inertia

`laravel/inertia` ports the Go port's Inertia v3 server: `inertia.render`,
`inertia.render_page` for a typed page, `inertia.Middleware` (shared
props, asset versions from Vite's manifest, validation errors with bags,
an error page component, history encryption, the root element's id, all
errors, big integers), partial reloads, and the props `always`,
`optional`, `deferred` (with groups and `rescue`), `merge` (`prepend`,
`append_at`, `prepend_at`, `match_on`), `deep_merge`, `once` (`as`,
`for_duration`, `until`, `fresh`) and `scroll` for infinite scrolling.
Also `inertia.location`, `flash`, `share`, `view_data`,
`encrypt_history`, `clear_history`, `preserve_fragment`,
`preserve_big_integers`, `without_ssr`, server-side rendering
(`INERTIA_SSR`, `INERTIA_SSR_URL`) and `route.inertia(uri, component)`.

```v
pub fn index(mut r web.Request) web.Response {
	return inertia.render('Users/Index', inertia.props({
		'filters': r.query_value('search')
		'users':   inertia.lazy(fn (ctx context.Context) ![]models.User {
			return model.query[models.User]().get(ctx)
		})
		'stats':   inertia.deferred(load_stats, 'reports')
	}))
}
```

The root view is Jinja, with the Rust port's names: `page` (its
`component`, `props`, `url` and `version`), `inertia` (the element the
app mounts in), `inertia_head` and `ssr`, and the view data at the top.
Tests use `assert_inertia`, `assert_prop`, `assert_prop_missing`,
`assert_flash`, `assert_deferred`, `reload_only`, `reload_except`,
`load_deferred_props` and their relatives. The Go port's Inertia tests
are ported (`laraveltest/inertia_test.v`).

## Phase 5 (begun early): cache and rate limiting

`laravel/cache` ports the Go port's cache: `cache.get[T]`, `many`, `put`,
`put_many`, `add`, `compare_and_swap`, `touch`, `increment`,
`increment_or_add`, `pull`, `remember`, `flexible` (stale while it
refreshes in the background), `forget`, `flush`, `prune`, locks
(`cache.lock(name, ttl)` with `acquire`, `block`, `run`, `block_run`,
`refresh`, `refresh_for`, `release`, `force_release`, `restore_lock`),
and memos (`cache.memo()`) that remember reads for the rest of a request,
command or test. `CACHE_STORE` picks the memory, database, failover or
discard store, or one a package registers (`Registrar.cache_store`), and
`cache.use(name)` reaches another; `Options.cache` replaces the default
store. `cache.create_tables` makes the database store's tables, and
`cache:clear` and `cache:prune` are commands. Reads and writes are logged
at the debug level and traced.

```v
count := cache.remember(r, 'users:count', 10 * time.minute, fn (ctx context.Context) !i64 {
	return db.table('users').count(ctx)
})!
```

`laravel/rate` ports the Go port's token-bucket limits: `rate.attempt`,
`check`, `hit` and `clear` with `per_second`, `per_minute`, `per_hour`,
`per_day` or `per`; a refusal is `rate.TooManyAttempts`, which answers 429
with Retry-After and X-RateLimit headers, or `.on(field, message)` for a
form. `middleware.Throttle` limits routes by user, address, key or
globally, with buckets and several limits.

The Go port's cache, lock, memo, failover, rate, throttle and cache
command tests are ported (`dbtests/cache_test.v` runs the store tests on
memory and the four databases; `laravel/rate`, and
`laraveltest/cache_test.v` and `throttle_test.v`). Not yet: the Redis store.

## Phase 5 (begun early): mail and signed URLs

`laravel/mail` ports the Go port's mail with the Rust port's Jinja views.
A mailable is anything with `build() mail.Message`; a `Message` is one
itself:

```v
struct OrderShipped {
	order Order
}

fn (m OrderShipped) build() mail.Message {
	return mail.Message{
		subject: 'Your order has shipped'
		view:    'mails.order-shipped'
		data:    mail.data(m.order)
	}
}

mail.to(customer).cc(mail.addr('sales@acme.test')).send(r, OrderShipped{order})!
```

- The view renders the HTML body, and again with `mail_text` true for the
  markup of the text body, which becomes plain text: paragraphs, links as
  `text: url`, underlined headings, indented quotes, lists and data tables
  as rows. `text` or a `text_view` (which escapes nothing) replaces it.
- Extend `laravel::mail.message` for Laravel's layout, and import
  `laravel::mail.components` for `button`, `panel`, `table`, `subcopy`,
  `header` and `footer`. `MAIL_LOGO_URL` puts a logo in the header. An
  application replaces any of Laravel's views with its own file in
  `resources/views/vendor/laravel/`, on disk or embedded.
- Mail views never see the request they're sent from, so they read the
  application (`url`, `route`), and a helper that needs the session, such
  as `csrf_field()`, fails with a message saying to leave it out.
- `MAIL_MAILER` picks `log` (the default), `resend` (`RESEND_API_KEY`;
  `resend.Template` and `resend.Topic` options), `ses` (Amazon SES's v2
  API, signed with the AWS keys or the SDKs' credential chain;
  `SES_CONFIGURATION_SET`, `AWS_ENDPOINT_URL_SESV2`), `failover` (resend,
  then ses, or `config.mail.failover`), or one a package or the
  application adds (`Registrar.mailer`, `Options.mailers`);
  `mail.use(name)` sends through another. Resend and SES send with the
  application's HTTP client, so `httpclienttest` fakes answer them, and
  put the provider's message ID on the send's span. Addresses are checked
  as Go's `net/mail` reads them, international domains are sent in ASCII,
  and headers, tags and attachments (`attach_data`, `attach_file`,
  `attach_upload`, `attach_disk` for a file on one of the application's
  disks, `attach_files`, `attach_url`, up to 25 MiB together, and inline
  images) are checked before any transport runs. Renders and sends are
  traced.
- `email.mime(ctx)` writes the email as an RFC 5322 message, as SES
  sends it: quoted-printable bodies, base64 attachments, inline images in
  a multipart/related part, and no Bcc header. Its quoted-printable text,
  media types and types by extension match Go's `mime` packages on
  thousands of generated cases.
- `mailtest.new(client.context())` records what is sent:
  `assert_sent[OrderShipped]()`, `assert_sent_matching`,
  `assert_sent_times`, `assert_not_sent`, `assert_nothing_sent`, and
  `sent[M]()` with each mailable and email.

`urls.signed_route`, `temporary_signed_route(_until)` and
`temporary_signed_url(_until)` sign a URL with an HMAC-SHA256 of `APP_KEY`,
as Laravel does, and `urls.verify` or `middleware.ValidateSignature` check
it, with `APP_PREVIOUS_KEYS` too, and ignoring the parameters
`APP_SIGNED_URL_IGNORE` lists. Route URLs drop a trailing slash and
normalize the root, as the Go port's do.

The Go port's mail, mailtest, Resend, signed URL and signature middleware
tests are ported (`laravel/mail`, `laravel/urls`, `laraveltest/mail_test.v`
and `signed_test.v`), and so are its MIME and SES tests (`mail/mime_test.v`,
`laraveltest/ses_test.v`). Queued mail came with the queue. Not yet:
showing an email in a browser.

## Phase 5 (begun early): the queue

`laravel/queue` ports the Go port's queue. A job is a struct with a
`handle(ctx) !` method, listed in `Options.jobs`:

```v
struct ProcessPodcast {
	podcast_id i64
}

fn (j ProcessPodcast) job_options() queue.Options {
	return queue.Options{tries: 3, backoff: [10 * time.second, time.minute]}
}

fn (j ProcessPodcast) handle(ctx context.Context) ! {
	// ...
}

// laravel.Options{jobs: [queue.job[ProcessPodcast]()]}
queue.dispatch(r, ProcessPodcast{podcast_id: 7})!
queue.on_queue('podcasts').delay(time.minute).dispatch(r, job)!
```

- `dispatch`, `dispatch_sync`, `bulk`, and `on_connection`, `on_queue`,
  `delay`, `delay_until`, `on_group` and `deduplication_id`. Inside a
  database transaction a job is queued once it commits.
- `QUEUE_CONNECTION` picks `database` (the default with a database),
  `sync` (runs the job at once and returns its error) or `discard`;
  `Options.queue_connections` and `Registrar.queue_connection` add
  drivers. `queue.create_tables` makes the `jobs` and `failed_jobs`
  tables.
- A job may have `job_options` (tries, backoff, timeout, retry_for,
  max_errors, debounce_for and max_wait, with `debounce_id()`: only the
  latest of quick dispatches runs), `failed(ctx, err)`, `middleware()` and `job_name()`.
  Handle can return `queue.release(delay)`, `queue.delete()` or
  `queue.fail(err)`, and `queue.attempt_of(ctx)` says which attempt runs.
  A panic fails the attempt, a timeout cancels its context, and a 429 with
  Retry-After, such as `rate.TooManyAttempts`, releases the job until the
  limit allows it.
- `v run . queue:work` (with `--queue`, `--concurrency`, `--sleep`,
  `--max-jobs`, `--max-time`, `--stop-when-empty`) claims each job once,
  renews its reservation, logs each retry as a warning and the last
  failure as an error, keeps failed jobs, and dispatches
  `queue.JobProcessed` and `queue.JobFailed` as events. `queue:failed`,
  `queue:retry`, `queue:forget`, `queue:flush`, `queue:clear`,
  `queue:restart`, `queue:pause` and `queue:continue` manage it.
- `queuetest.new(ctx)` records dispatched jobs (`pushed[T]`,
  `assert_pushed`, `assert_pushed_matching`, `assert_pushed_times`,
  `assert_not_pushed`, `assert_nothing_pushed`), `queuetest.attempt` runs
  one attempt and says how it ended, and `queuetest.test_driver` checks a
  driver against the queue's contract.

`mail.queue(ctx, mailable)` and `Mailer.queue` render an email now and
queue it encrypted with `APP_KEY` for a worker to send (`MAIL_QUEUE_CONNECTION`,
`MAIL_QUEUE`, `on_connection`, `on_queue`, `delay`); a provider's permanent
refusal fails it for good, and other errors retry. mailtest records queued
email (`queued[M]`, `assert_queued`...). The password reset and
verification emails are queued, as in the Go port.

A job's fields marked `@[laravel.queue.Model]` hold models (a model, an
option of one, or a list): the queue stores their keys and reads the rows
again, without their relationships, before each attempt, from the default
connection or the one named, `@[laravel.queue.Model(connection: 'reporting')]`.
A job whose model is gone is deleted, or failed for good with
`fail_when_missing_models`; a list leaves out a row that is gone. The fake
returns the dispatched models without their relationships.

A job carries the context that dispatched it: the values of `log.with`,
logged on its lines, and hidden ones, which logs leave out
(`log.with_hidden(ctx, 'impersonator', admin.id)`, read with
`log.hidden[i64](ctx, 'impersonator')`), and its span's `traceparent`,
which the job's span continues. A worker's lines carry the job
and its ID, and not `command=queue:work`.

`laravel.listen_queued(fn (e OrderPlaced) SendReceipt {...})` is a listener
that queues a job for each event (with `.connection(name)` and
`.delay(d)`); its job is listed with the application's jobs, and a job
whose `should_queue()` returns false isn't queued.

Chains and batches follow Laravel's `Bus::chain` and `Bus::batch`. V's
lists hold one type, so each job goes in through `queue.step`, and each
callback through `queue.callback`:

```v
queue.chain(queue.step(ProcessPodcast{id: 7}), queue.step(OptimizePodcast{id: 7}))
	.catch(queue.callback(NotifyFailure{id: 7})).dispatch(r)!

id := queue.batch(queue.step(ImportCsv{part: 1}), queue.step(ImportCsv{part: 2}),
	queue.chain(queue.step(Clean{}), queue.step(Index{})).step())
	.name('Import').then(queue.callback(Done{})).catch(queue.callback(Alert{}))
	.finally(queue.callback(Tidy{})).allow_failures().dispatch(r)!
```

A callback is a type listed with `queue.job` that has `then(ctx, batch)`,
`catch(ctx, batch ?&Batch, err)` or `finally(ctx, batch)` in place of
`handle`. A chain stops at a job that fails for good and calls its catch
callbacks; a batch runs its members at once, calls catch at its first
failure, then once all succeeded and finally once all ended, and a
failure cancels it unless it allows failures. A batch can be a step of a
chain, and a chain a member of a batch. Inside handle,
`queue.attempt_of(ctx)` can `prepend_to_chain`, `append_to_chain`,
`add_to_batch` and `cancel_batch`. Batches keep their progress in the
`job_batches` and `job_batch_jobs` tables, which `queue.create_tables` now
makes too (run `migrate:fresh` on a database made before); `queue.find_batch`,
`cancel_batch`, `retry_batch` and `prune_batches`, and the commands
`queue:retry-batch` and `queue:prune-batches`, manage them. The fake
records chains (`assert_chained`, `assert_pushed_without_chain`) and
batches (`batches`, `assert_batched`, `assert_batch_count`,
`assert_nothing_batched`), and `queuetest.attempt` reports what a job
chained (`assert_chained`, `assert_batch_cancelled`).

The Go port's sync, worker, retry, retry_for, rate limit, backoff, flush,
race, pause, restart, middleware, attempt, fake, queued mail, context,
trace, queued listener, queued model, chain and batch tests are ported
(`laraveltest/queue_test.v`, `laraveltest/queued_models_test.v`), and the
driver contract, worker and batch tests run on all four databases
(`dbtests/queue_test.v`). Not yet: the Redis and SQS drivers.

## Phase 5 (begun early): background work and ticks

`laravel.background(r, fn (ctx context.Context) ! {...})` runs work in a
thread of its own after the request, command or job that starts it has
moved on, with its context's values (request ID, logged values) but not
its cancellation or its transaction. Inside a transaction it starts once
the outermost one commits, and not at all after a rollback. Its error or
panic is reported, with the request's method and path. A command waits
for its background work before it exits; the server and the queue
workers wait when they stop, for up to `SERVER_SHUTDOWN_TIMEOUT`, then
cancel what still runs with `web.ShutdownError` and warn about it.
`Application.wait_background(ctx)` waits for it in a test.

`Options.ticks` lists work that runs again and again in the server, each
queue worker, and each long-running command whose `with_ticks()` returns
true:

```v
laravel.Tick{
	name:            'flush-view-counts'
	every:           10 * time.second
	jitter:          time.second
	run_on_shutdown: true
	when:            fn (h laravel.Host) bool { return h.is_server() }
	run:             fn (ctx context.Context) ! { counts.flush(ctx)! }
}
```

`immediately` runs a tick when its process starts. `laravel.current_host(ctx)`
says which process the work runs in (server, worker with its connection and
queues, or command). A tick's error or panic is reported with
`tick=<name>`, and ticks that can't run (no name, a repeated name, no
interval, a jitter as long as the interval, no run function) stop the
application. The Go port's background and tick tests are ported
(`laraveltest/background_test.v`); its timing tests run on the real clock
with longer intervals, since V has no fake clock for threads, and the
server's shutdown order is checked with a long-running command, which
finishes its ticks the same way.

## Phase 5: task scheduling

`laravel.schedule` ports the Go port's schedule package. `Options.schedule`
(and `Registrar.schedule` for a package) lists the tasks:

```v
schedule: fn (mut s schedule.Schedule) {
	s.command('emails:send Taylor', 'Abigail Otwell').daily_at('13:00').send_output_to('storage/logs/emails.log')
	s.call('prune-sessions', prune_sessions).hourly().without_overlapping()
	s.exec('node', 'scripts/report.js').weekly_on(1, '08:00')
	s.shell('rm -rf storage/tmp/*').daily()
	schedule.job(mut s, PruneUploads{}).on_queue('maintenance').weekly()
	s.call('sync-prices', sync_prices).every_ten_seconds().on_one_runner()
}
```

A task runs on a cron expression (`cron`) or the frequency helpers
(`every_minute` up to `yearly_on`, `days`, `weekdays`, `last_day_of_month`
and the others), in UTC, and on sub-minute repeats (`every_second` to
`every_thirty_seconds`). `environments`, `between`, `unless_between`,
`when` and `skip` decide whether it runs; `without_overlapping`,
`on_one_runner` (locks in the cache) and `blocking` how; `before`,
`after`, `on_success` and `on_failure` run around it. Each run is its own
unit of work, logs with `task=<name>`, and dispatches `TaskStarting`,
`TaskFinished`, `TaskSkipped` and `TaskFailed`. A task that can't run (an
unknown command, a bad time, a scheduler command) stops the application.
`schedule:run` (from cron, every minute) runs the due tasks,
`schedule:work` runs them every minute in the foreground, `schedule:list`
(with `--json`) shows each task's next run, `schedule:clear-cache` releases
overlap locks and `schedule:interrupt` stops the sub-minute repeats of the
running minute. The starter schedules `inspire` hourly.

The Go port's cron, run and application schedule tests are ported
(`schedule/cron_test.v`, `schedule/run_test.v`,
`laraveltest/schedule_test.v`), timed on the real clock with the
application's clock picking each run's minute. A scheduled console command
runs in the scheduler's process; the Go port starts the program again for
it.

## Phase 5: notifications

`laravel.notification` ports the Go port's notification package. A
notification is a type with a `messages` method that builds what one
recipient receives:

```v
struct InvoicePaid {
	invoice int
}

fn (n InvoicePaid) messages(user &models.User) !notification.Messages {
	return notification.Messages{
		mail:     mail.Message{
			subject: 'Invoice #${n.invoice} is paid'
		}
		channels: [notification.Message(discord.Message{
			text: 'Invoice #${n.invoice} is paid'
		})]
	}
}

notification.send(r, InvoicePaid{7}, [customer])!
notification.on_queue('notifications').queue(r, InvoicePaid{7}, [customer])!
notification.send_all(r, WeeklyDigest{}, users)!
notification.send(r, Deployed{}, [notification.routes({
	'mail': notification.Route(mail.addr('ops@example.com'))
})])!
```

Email goes to a recipient's `mail.Recipient` address. Packages add channels
with `notification.channel[N, R, M](name, route, send)`, registered in
`Options.notification_channels` or `Registrar.notification_channels`: `N`
is what a recipient implements to receive it (usually an interface), `R`
its route and `M` the message type, which may check itself with a
`validate` method. Every message for every recipient is built, rendered
and checked before any goes out. Queued email goes through the mail queue;
a package channel's message is written as JSON, encrypted with `APP_KEY`
and sent by the `laravel.notification.deliver` job (three tries, and none
more after an error whose `permanent()` is true), on the channel's
connection and queue unless the notification names others.
`laravel.notificationtest` records notifications in place of sending them
(`assert_sent`, `assert_sent_to`, `assert_sent_times`, `assert_nothing_sent`
and the others), and records queued ones once their transaction commits.

The Go port's notification, notificationtest and queued notification tests
are ported (`notification/notification_test.v`,
`laraveltest/notification_test.v`), the queued ones on SQLite. The
differences: `send` and `queue` take a list of recipients, as V can't infer
a type from variadic arguments; a message no channel sends, or a recipient
that can't receive a channel, fails the send with the Go port's message in
place of a panic; and a fake's assertions panic unless `report_to` gives
them a function. SMS and Slack, the Go port's built-in channels, come with
their packages.

## Phase 5: the HTTP client

`laravel.httpclient` ports the Go port's httpclient package, for calling
other services:

```v
res := httpclient.get(r, 'https://api.github.com/users/taylorotwell')!
user := httpclient.token(token).accept_json().get_json[GitHubUser](ctx, 'https://api.github.com/user')!

github := httpclient.base_url('https://api.github.com').token(token).retry(3, 100 * time.millisecond)
repos := github.url_parameters('owner', owner).get(ctx, '/users/{owner}/repos')!

httpclient.attach('report', httpclient.attach_file('q3.pdf')).form(httpclient.values({
	'quarter': 'Q3'
})).post(ctx, 'https://example.com/reports')!

mut stream := httpclient.token(key).json(payload).stream(ctx, 'POST', url)!
mut events := httpclient.events(stream.body)
```

Every option returns a new client, so one can be kept as a template for an
API. A client has headers, bearer and basic authentication, base URLs
(keeping their query string), query parameters, `{name}` placeholders (one
escaped path segment; `{+name}` as it is), JSON, form, raw, file and
multipart bodies, timeouts for the whole response, for every retry
together and for connecting, retries with backoff that honour
`Retry-After` (seconds, or an HTTP date on the application's clock),
`retry_when`, `ensure_successful`, hooks before each attempt and after
each response, a redirect policy (redirects are followed as Go's client
follows them), typed JSON verbs, streamed responses whose timeout limits
each wait, and server-sent events. Errors are a `ConnectionError` (with
`timed_out`), a `StatusError` (with `permanent`, which queued deliveries
read) or a `DecodeError`; URLs in messages and logs lose their
credentials and query strings. Each attempt logs a debug line and is a
client span that sends its trace context.

Requests go out over the module's own transport, plain or over TLS,
which speaks HTTP/2 when the server chooses it and HTTP/1.1 otherwise,
asks for gzip and undoes it, goes through the proxies the environment
names, keeps idle connections for the next request to a host, and waits
on reads in slices, so a canceled context or a passed timeout ends a
request at once. `Options.http` changes the application's client.
`laravel.httpclienttest` fakes the requests in tests (`respond` with
`*` patterns, `status`, `text`, `json`, `sequence`, `failed_connection`,
`answer_func`, stray requests prevented or allowed, and assertions), and
`laravel.httptest` is a small test server.

The Go port's httpclient and httpclienttest tests are ported (44 tests).
The differences: a streamed attempt's span ends when its headers arrive,
URL parameters are strings, and the fake's assertions panic unless
`report_to` gives them a function.

## Phase 5: AWS signing and credentials

`laravel.aws` is what the S3 disks (and later the SES mailer and SQS
queue) sign their requests with: Signature Version 4 for headers and for
presigned URLs, checked against AWS's published test vectors, and the
credential chain the AWS SDKs use. Keys in the config come first; without
them the chain looks at AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY, the
shared config and credentials files (keys, a role assumed through STS,
SSO logins and `credential_process`), a web identity token, the ECS
container endpoint and the EC2 instance metadata service, and keeps what
it finds until five minutes before it expires. A region comes from the
config, the endpoint, AWS_REGION or AWS_DEFAULT_REGION.

## Phase 5: storage

`laravel.storage` ports the Go port's storage package: disks of files on
the local filesystem, S3-compatible buckets, Laravel Cloud buckets and
read-through disks, configured in `config.filesystems` (FILESYSTEM_DISK
picks the default, the `AWS_*` variables add an `s3` disk, and
LARAVEL_CLOUD_DISK_CONFIG adds Laravel Cloud's buckets):

```v
storage.put(r, 'reports/monthly.csv', report)!
avatar := storage.from(r).disk('public').get(r, 'avatars/1.png')!
link := storage.use('public').url(r, 'avatars/1.png')!
download := storage.temporary_url(r, 'invoices/1.pdf', 5 * time.minute)!
upload := storage.temporary_upload_url(r, 'incoming/video.mp4', time.hour)!

path := form.avatar.store(r, storage.use('public'), 'avatars')!
return web.disk_download(storage.from(r), 'invoices/1.pdf', 'Invoice.pdf')
```

A disk reads, writes and streams files, checks, sizes, dates and types
them, lists files and directories (one level or all), copies and moves
them on a disk or between disks, and decodes JSON files. Paths are
checked, so none leaves its disk, and a local disk refuses symlinks out
of its root and writes through a temporary file it renames into place.
An S3 disk signs its requests, reads ranges as a stream needs them,
uploads a large file in 8 MiB parts and presigns temporary URLs.

The application serves each local disk with a mount at it (`/storage`
for the public disk, `/storage/private/local` for the local one) after
its routes, so a route at the same path wins. A public disk's files
download without a signature; a private disk's need a temporary URL, and
an upload PUTs the file to a temporary upload URL, whatever its content
type, up to the uploads limit. Every signature is checked strictly, with
no ignored parameter. `web.disk_file` and `web.disk_download` answer with
a file, a single byte range, a UTF-8 file name and a sandboxing
Content-Security-Policy; `Upload.store` names a file 40 random characters
and the extension read from its bytes.

In tests, `fake_disks` swaps disks for temporary local ones (S3 and Cloud
disks become local disks mounted at `/<name>`), and `client.disk(name)`
has `assert_exists`, `assert_missing` and `assert_contents`. The Go
port's storage and storage app tests are ported, with a few more of this
port's own (36 tests). Disks' URLs use
APP_URL, as every URL in this port does, where Go's use the request's
host.

## Phase 5: text messages

`laravel.sms` ports the Go port's sms package:

```v
sms.to('+15555550123').send(r, 'Your code is 913642')!
sms.use('alerts').to(user.phone).delay(5 * time.minute).queue(ctx, 'Your order shipped.')!
```

`SMS_SENDER` picks `log` (the default: who a message is to at info, its
text only at debug), `telnyx` (`TELNYX_KEY` or `TELNYX_API_KEY`,
`TELNYX_MESSAGING_PROFILE_ID`), or a sender `config.sms.senders` adds.
Numbers are normalized to E.164 and checked, and a message's number wins
over its sender's, which wins over `SMS_FROM`. Every message has a UUIDv7
that Telnyx gets as its idempotency key, so the attempts of a queued
message send it once. Queued messages are encrypted with `APP_KEY` and
sent by the `laravel.sms.deliver` job (`SMS_QUEUE_CONNECTION`,
`SMS_QUEUE`), which fails for good only when Telnyx refuses for good. A
send is an `sms.send` span with the sender, its driver, the message's ID
and Telnyx's message ID, never the number or text.

Notifications send texts through the `sms` channel: a notifiable with
`sms_number()` gets each `sms.Text` its notification's messages hold.
`smstest.new(client.context())` records what is sent and queued
(`assert_sent`, `assert_sent_times`, `assert_queued`,
`assert_queued_times`, `assert_nothing_sent`). The Go port's sms and
queued sms tests are ported (`laraveltest/sms_test.v`, 17 tests).

## Phase 5: Slack

`laravel.slack` ports the Go port's slack package. Notifications post
Slack messages through the `slack` channel to a notifiable's
`slack_route()`: a channel, posted with the route's bot token (from an
install) or `SLACK_BOT_TOKEN`, or an incoming webhook.

```v
fn (n InvoicePaid) messages(_ Team) !notification.Messages {
	return notification.Messages{
		channels: [notification.Message(slack.Message{
			text:   'Invoice #${n.id} was paid by ${slack.escape(n.customer)}'
			blocks: [slack.Block(slack.Section{
				text:   'Paid *#${n.id}*.'
				fields: [slack.Field{'Amount', n.amount}]
			}), slack.Actions{
				elements: [slack.Element(slack.Button{
					label:  'Refund'
					action: slack.action(Refund{n.id})
					style:  .danger
				})]
			}]
		})]
	}
}
```

Messages have Block Kit blocks (header, section with fields and an
accessory, divider, image, context, actions, and any other block as
JSON), buttons, menus, overflow menus and user and conversation pickers,
and are checked against Slack's limits before anything is sent, with
every problem named. Text from people goes through `slack.escape`;
`mention`, `link` and `date` write Slack's markup (the Go port's
`Markdownf` is string interpolation here). A refusal is a
`slack.RejectedError` that says whether it's `permanent`, and webhooks'
URLs and tokens never show in errors or logs.

An element carries an action: a struct whose fields travel in the
element as JSON and whose `handle(ctx, interaction)` runs when someone
clicks, on a queue worker, with the action's own job options.
`slack.interactions` is the handler Slack calls
(`route.post('/slack/interactions', slack.interactions).raw_body()`): it
checks the request's signature with `SLACK_SIGNING_SECRET` within five
minutes, and queues the action encrypted, response URL and all
(`laravel.slack.action`). The action answers with `interaction.reply`,
`update` or `delete`. List action types in `Options.slack_actions` with
`slack.register[Refund]()`. `slack.authorize_url` and `slack.install` run
Slack's OAuth install. `slacktest.new(client.context())` records posts
and an action's responses. The Go port's slack tests are ported
(`laraveltest/slack_test.v`, 26 tests). A notification's channel failure
is a `notification.ChannelError`, whose `cause` is the channel's own
error.

## Phase 5: Redis

`laravel.redis` is the module's own Redis client (RESP over TCP, a Unix
socket or TLS), with the Go port's connections: each in
`config.redis.connections` (`REDIS_URL` with `REDIS_DB` for `default`,
`REDIS_CACHE_DB` for `cache`) is a client made on its first use, shared by
handlers, commands, jobs and tests, and closed with the application.

```v
mut client := redis.from(r)
views := client.incr(r, 'views')!
client.set(r, 'theme', 'dark', time.minute)!
reply := client.do(r, 'HSET', 'user:1', 'name', 'Taylor')!
replies := client.pipeline(r, [['GET', 'a'], ['GET', 'b']])!
redis.manager(ctx).add('team:acme', config.RedisConnection{url: url})
```

URLs are read as go-redis reads them (`redis://`, `rediss://`, `unix://`,
a database in the path or `?db=`, timeouts in the query). A connection
can be a cluster: the client learns the slots from `CLUSTER SLOTS`,
routes each command by its key's slot (hash tags included) and follows
`MOVED` and `ASK`. Scripts run by their SHA-1 and load themselves when the
server lacks them. Commands, pipelines and transactions are spans named
`SET`, `PIPELINE` and `MULTI`, with the server and database, and a
connection's handshake isn't traced.

`CACHE_STORE=redis` keeps values in `REDIS_CACHE_CONNECTION` (cache) and
locks in `REDIS_CACHE_LOCK_CONNECTION` (default), so a flush keeps the
locks; increments, compare-and-swap and locks are Lua scripts.
`SESSION_DRIVER=redis` keeps sessions under the cache prefix, and a
session another request destroyed stays destroyed. The `redis` queue
connection keeps each queue's jobs under one hash tag and moves them with
Lua scripts, and a worker can wait on Redis for a job (`block_for`).

The Go port's redis and redisqueue tests are ported
(`laraveltest/redis_test.v`, 20 tests, with a cluster), and the cache
contract runs on the Redis store too. They need `LARAVEL_TEST_REDIS_URL`,
and the cluster's `LARAVEL_TEST_REDIS_CLUSTER_URL`.

## Phase 5: Amazon SQS and Laravel Cloud's managed queues

`QUEUE_CONNECTION=sqs` keeps jobs on Amazon SQS (`laravel.queue.sqsqueue`),
speaking SQS's JSON protocol signed with Signature Version 4. A queue's
URL is `SQS_PREFIX`, the name and `SQS_SUFFIX` (before `.fifo`), or the
one SQS gives for the name when there's no prefix; a name that's a URL
is used as it is. `AWS_DEFAULT_REGION`, `AWS_ENDPOINT_URL_SQS` and the
AWS keys or credential chain work as for storage and SES.

```v
queue.on_connection('sqs').on_queue('orders.fifo').on_group('customer-7')
	.dispatch(ctx, ShipOrder{order: 42})!
```

A queue named `*.fifo` keeps each group's jobs in order, with a
deduplication ID per dispatch unless the job gives one, and refuses
delays. A delay longer than SQS's 15 minutes is sent in hops, and a
released job hides at most 12 hours after it was received. A payload
over 1 MiB is an error, or, with `SQS_OVERFLOW_ENABLED=true`, kept in the
cache (`SQS_OVERFLOW_STORE`, the default store otherwise) while the
message carries its key.

On Laravel Cloud, `LARAVEL_CLOUD_MANAGED_QUEUES_CONFIG` adds the `cloud`
connection: SQS queues whose jobs Cloud's agent may hand to a worker of
one queue over its Unix socket, and whose events (queued, started,
processed, released, failed) go to Cloud's socket for its dashboard. A
job that fails for good goes to Cloud, not the `failed_jobs` table, and
`queue:retry https://...` puts back the failed jobs Cloud kept at that
URL, decrypting them with the application's key. The log channel
`laravel-cloud-socket` and the queue events share `laravel.cloud`'s
socket, which reconnects once when Cloud's daemon closed it.

The Go port's sqsqueue tests are ported (`queue/sqsqueue/sqs_test.v`,
13 tests, and `laraveltest/sqs_test.v`, 5 tests, adding `queue:retry`
tests of this port's own). They run on `laravel.sqstest`, a fake SQS that keeps standard and
FIFO queues in memory and checks each request's signature, or on an
emulator such as ElasticMQ named by `LARAVEL_TEST_SQS_URL`. An error
wrapping another has an `unwrap() IError` method, so Cloud's failed-job
event lists each cause.

## Phase 5: unique jobs

Neither the Go nor the Rust port has unique jobs, so they follow Laravel's
`ShouldBeUnique`. A job with a `unique_id()` method is queued only while no
job of its type with that ID is queued or running:

```v
fn (j UpdateSearchIndex) unique_id() string {
	return j.product.str()
}

fn (j UpdateSearchIndex) job_options() queue.Options {
	return queue.Options{unique_for: time.hour, unique_until_processing: true}
}
```

The dispatch takes a lock in the cache, `laravel_unique_job:<job>:<id>`
(in the store `unique_via` names, or the default one), for `unique_for`, or
until the job ends. A dispatch that finds the lock held queues nothing,
returns an empty ID when it knows at once, and dispatches a
`queue.UniqueJobSkipped` event. The payload keeps the lock's owner, so the
job gives back only its own lock: when it succeeds, fails for good, is
deleted or its models are gone, but not while it's retried or released;
with `unique_until_processing`, as its middleware lets it start. Inside a
transaction the lock is taken when the job is queued, after the commit,
since V's transactions have no rollback hooks. A batch's jobs aren't
unique, a debounced job can't be, and the queue fake skips held jobs too.
`laraveltest/unique_test.v` ports Laravel's UniqueJobTest cases that apply
(11 tests).

## Phase 5: feature flags

`laravel.feature` ports the Go port's feature package. A feature is a
flag made with `define`, whose function decides its first value for a
scope; the store keeps that value, and later checks read it back:

```v
pub const new_api = feature.define[&User, bool]('new_api', fn (ctx context.Context, user &User) !bool {
	return user.is_staff || lottery.odds(1, 100).draw(ctx)
})

if feature.of(user).active(r, features.new_api)! { ... }
color := feature.of(user).value(r, features.purchase_button)!
```

List the flags in `Options.features` (or `Registrar.features`). A value is
a bool or anything JSON carries, and its zero value is inactive. A nil
reference is a guest, who has a feature only when the flag is
`for_guests`; `with_before` hooks decide without the store. `Global`
features have one value (`feature.active`, `activate`, `all`). `of(scope)`
changes values for one scope (`activate`, `activate_with`, `deactivate`,
`forget`, `all`), `for_everyone()` for every stored one, `load` reads many
scopes at once, `find` and `set` work by name with JSON values, and
`fake`/`fake_using` pin values in tests. Each request, job, command and
test remembers what it read. `FEATURE_STORE` is `database` (the
`features` table, `feature.create_table`) or `memory`, or a package's;
`feature:purge` deletes stored values (`--except=a,b`,
`--except-defined`). `middleware.require_feature(flag)` answers 400 when a
feature is inactive (`for_scope`, `or_else`), checking the logged-in user
by default, and views call `feature('name')` for the application's or the
logged-in user's value.

The Go port's feature tests are ported (`laraveltest/feature_test.v`,
21 tests, and the stores' on four databases in `dbtests/feature_test.v`),
but the one with interface scopes: a V interface can't be nil, so a guest
is a nil reference. A view can't pass a scope of its own, since values
reach views without their types.

## Phase 5: the reload stream

As in the Rust port, while Vite's development server runs in debug mode,
`vite(...)` in a view adds a script that listens on `/_laravel/reload`.
The server answers that path with the process's boot ID and keeps the
stream open (a comment every 15 seconds) until it stops; a page that sees
another ID after a restart dispatches a cancelable `laravel:restarted`
event on the document, then reloads unless a listener prevented it. The
stream takes its connection over from fasthttp's event loop, logs at
debug, and is no route outside debug mode. `laraveltest/reload_test.v`
ports the Rust tests, and checks the stream on a running server.

## Phase 6: processes

`laravel.process` ports the Go port's process package: programs run with
their arguments as given, without a shell (`shell` runs a script with
`sh -c`), in the application's root, with its environment, and are killed
after 60 seconds or when their context ends.

```v
res := process.run(r, 'git', ['log', '-1', '--format=%h'])!
res := process.dir('scripts').timeout(2 * time.minute).run(ctx, 'bash', ['import.sh'])!
mut vite := process.start_shell(ctx, 'npm run dev')!
vite.wait_until(ctx, fn (chunk string) bool { return chunk.contains('ready') })
vite.stop(5 * time.second)!
```

Options return new runners (`dir`, `timeout`, `idle_timeout`, `env`,
`unset_env`, `without_inheriting_env`, `input`, `stdout`, `stderr`,
`quietly`, `ensure_successful`). A process leads its own process group, so
`stop` (SIGTERM, then SIGKILL after the grace), `signal`, timeouts and the
end of the context reach what it started; a run doesn't wait for programs
left in the background. Errors are `ExitError`, `TimeoutError`,
`StartError` and `EndedError`, with the end of the output.
`next_chunk`, `chunks` and `wait_until` read the output as it arrives.
`laravel.processtest` fakes the application's processes (`respond` with
`*` patterns, `sequence`, `timed_out`, `failed_to_start`, `AnswerFunc`,
`prevent_stray_processes`, and assertions that list what ran). The Go
port's process and processtest tests are ported
(`process/process_test.v`, 19 tests, and `laraveltest/process_test.v`).

## Phase 6: broadcasting and the Reverb server

`laravel.broadcast` ports the Go port's broadcast package. An event
broadcasts when its type has a `broadcast_on() []broadcast.Channel`
method; dispatching it with `event.dispatch` publishes its JSON to its
channels before its listeners run (inside a transaction, at the commit),
and a failed broadcast doesn't stop them.

```v
fn (e OrderShipped) broadcast_on() []broadcast.Channel {
	return [broadcast.private('orders.${e.order_id}')]
}

event.dispatch(broadcast.to_others(r.ctx), OrderShipped{order_id: 42})!
broadcast.send(ctx, broadcast.private('exports.42'), 'export.progress', {'percent': 75})!
```

Optional methods name it (`broadcast_as`), shape its payload
(`broadcast_with`), skip it (`broadcast_when`), route it (`broadcast_via`,
`broadcast_queue`), publish it at once (`broadcast_now`), or carry new
values of Inertia's live props (`broadcast_props`). Broadcasts go through
the queue as `laravel.broadcast.deliver` jobs, tried three times, failing
for good when the server refuses them for good. Connections are
`reverb` (any server that speaks the Pusher HTTP API, signed with the
application's secret), `log` and `discard`, from `BROADCAST_CONNECTION`
and the `REVERB_*` variables. `to_others` leaves out the tab that sent the
request's `X-Socket-ID`.

`Routes.channels` (and a package's `app.channels`) registers the
callbacks that authorize private and presence channels at POST
`/broadcasting/auth`, behind the web middleware:

```v
channel.private[User]('orders.{order}', fn (mut r web.Request, user &User) !bool {
	return order_of(r)!.user_id == user.id
})
channel.presence[User]('teams.{team}', fn (mut r web.Request, user &User) !broadcast.Member {
	return broadcast.Member{id: user.id.str(), info: jsontext.value({'name': user.name})}
})
```

`inertia.live(value, events...)`, `.live`, `.live_on` and `.throttle` tell
Inertia's client which broadcasts reload a prop. `laravel.broadcasttest`
records broadcasts in tests (`assert_broadcasted`,
`assert_broadcasted_matching`, `named`, and the rest).

`laravel.reverb` is the Reverb server itself, which `reverb:start` runs
(`--host`, `--port`, `--path`, `--debug`): browsers connect with Laravel
Echo or pusher-js over WebSockets (RFC 6455, with its frames read and
written by the module), to public, private, presence and cache channels,
with whispers, pings, rate limits, origin checks and connection limits;
applications publish through the signed HTTP API (`events`,
`batch_events`, `channels`, `users`, `terminate_connections`), and `/up`
answers health checks. `REVERB_SERVER_TLS_CERT` serves `wss://` through
mbedtls. The Go port's tests are ported: `broadcast/broadcast_test.v` (18),
`laraveltest/broadcasting_test.v` (22), `routing/channels_test.v`, `reverb/server_test.v` (27) and
`reverb_test.v`, with the live props' in `laraveltest/inertia_test.v`.

While porting it, two V 0.5 problems showed up and are worked around:
`db.Value` reads and fields are found by type index, since V's comptime
checks take it for `jinja.Value` once both are compiled in (it broke
`pluck[db.Value]`, which scoped relationship writes use), and the Reverb
module's types have names of their own.

## Phase 6: search

`laravel.search` ports the Go port's search package. A model's fields
marked with the `Field` attribute say what its index holds, and the model
is listed in `Options.searchable`:

```v
struct Post {
	id         i64
	user_id    i64       @[laravel.search.Field('filterable')]
	title      string    @[laravel.search.Field('text,weight=3')]
	body       string    @[laravel.search.Field('fulltext')]
	published  bool      @[laravel.search.Field('filterable')]
	created_at time.Time @[laravel.search.Field('filterable,sortable')]
	updated_at time.Time
}

searchable: [search.searchable[models.Post]()]

posts := search.query[models.Post](r.query('q')).where_eq('published', true).paginate(r, r.page(15))!
```

The options are `text`, `prefix`, `fulltext`, `weight=N`, `filterable`
and `sortable`; a mistake in one, a filter or an order on a field that
isn't marked, and a method with the wrong signature are named when the
application starts or the search runs. The builder takes the model
builder's filters (`where_eq` to `where_not_in`, `when`), orders,
`limit`, `with`, the engine's own `options`, and `semantic`, `hybrid`,
`min_similarity` and `weights`; its terminals are `get`, `first`, `keys`,
`raw`, `paginate` and `simple_paginate`. Optional methods name the index
(`search_index`), keep some rows out of it (`search_indexed`), embed the
model's text (`search_embedding_dimensions`, `search_embedding_input`,
with `Options.search_embedder`), say when an update needs a sync
(`search_needs_reindex`), or make the document it holds
(`search_document`, listed with `search.searchable_document[Post,
PostDocument]()`).

`SEARCH_ENGINE` picks the engine: `database` (the default, which runs
the search as a query of the model's table, with `like`, full-text
matches ranked by relevance on PostgreSQL, MySQL and MariaDB, and
semantic and hybrid searches through pgvector or MariaDB's vectors, the
hybrid ones fused by reciprocal rank), `meilisearch`, `typesense`,
`turbopuffer`, `discard`, or one in `Options.search_engines` (or a
package's `app.search_engine`). The engines that keep an index are synced
after each model write commits, under the row's cache lock or, with
`SEARCH_QUEUE`, through debounced `laravel.search.sync` jobs; `search.muted`
skips that, and `search.sync`/`search.sync_query` sync rows by hand.
`search:import` (`--fresh`), `search:flush`, `search:index` and
`search:delete-index` manage the indexes. The settings are in
`config.search`, from the Go port's variables.

The Go port's tests are ported to `dbtests/search_test.v`, which runs them
on SQLite, PostgreSQL, MySQL and MariaDB, the semantic ones on PostgreSQL
with pgvector (and on MariaDB 11.7 or later), and the engines' against
fakes of their APIs: search_test (22), filter_test (3 of 4),
semantic_test (6) and engines_test (11), with config_test's. The live
tests (the fourth filter test among them), which need the services
themselves, aren't ported.

Porting it showed that `model.Builder.scope` dropped the eager loads a
scope added; it keeps them now, as Go's `Scope` does.

## Phase 6: workflows

`laravel.workflow` ports the Go port's durable workflows: processes that
span hours or days and survive sleeps, webhooks, deploys and worker
restarts. A workflow is a struct whose fields hold its input, with a
`handle` method, listed in `Options.workflows`:

```v
struct Checkout {
	order_id i64
}

fn (c Checkout) handle(mut run workflow.Run) !string {
	receipt := workflow.step[Receipt](mut run, 'charge card', c.charge, tries: 5)!
	run.sleep(24 * time.hour)!
	decided := workflow.wait_within(mut run, decision(c.order_id), 3 * 24 * time.hour)!
	if !decided.ok {
		return 'expired'
	}
	run.do('ship', c.ship)!
	return receipt.id
}

workflows: [workflow.define_with_output[Checkout, string]()]

id := workflow.on_queue('workflows').attribute('order', '42').start(ctx, Checkout{order_id: 42})!
```

Each advance runs as a `laravel.workflow.advance` job that calls
`handle` from the top: operations its journal holds return what they
returned, and the first one it doesn't runs. A sleep, a wait, an inbox
read and a step's retry suspend the run by returning a
`workflow.Suspended`, which `handle` passes on with `!`. Steps retry with
their backoff (`tries`, `backoff`, `timeout`, `workflow.fatal`,
`retry_after`, `retry_at`), a step that runs out of tries returns a
`StepFailedError` the workflow can compensate for, and `workflow.task`
runs steps side by side. Tokens (`workflow.token[T]`, `new_token`) are
resumed with `workflow.resume`, a signed `resume_url` or `webhook_url`
(answered by `/_workflow/resume`, outside the web middleware, or through
a route of your own with `workflow.accept`), and an inbox reads every
value sent to its token. `start_once`, `claim_token`, `delay`,
`delay_until` and `purge_when_finished` shape a start, which waits for
the transaction it's made in. Runs dispatch `RunCompleted`, `RunFailed`
and `RunCancelled`, call a `failed` method, keep the context's log values,
tag their log lines with `workflow`, `workflow_run`, `step` and
`attempt`, and are traced. `WORKFLOW_STORE` picks the store (`database`,
`memory`, or a package's `app.workflow_store`; memory in tests),
`DB_WORKFLOW_CONNECTION` its connection, and `workflow.create_tables`
makes the database store's five tables. `workflow:list`,
`workflow:show`, `workflow:retry`, `workflow:cancel`, `workflow:recover`
and `workflow:prune` manage the runs.

`laravel.workflowtest` fakes starts (`workflowtest.new`), drives a run
step by step (`workflowtest.start`, `advance`, `resume`, with replaced
steps and claimed tokens) with its assertions, and checks a store of
your own with `store_contract`. The Go port's workflows_test.go is ported
to `laraveltest/workflow_test.v` and, for the database store,
`dbtests/workflow_test.v`, which runs on SQLite, PostgreSQL, MySQL and
MariaDB; its tests of the startup problems and of the framework tables'
migrations (migrations_helpers_test.go) are ported with them.

## Phase 6: social login

`laravel.auth.social` ports the Go port's social login: Google and
Microsoft through OpenID Connect, GitHub (and GitHub Enterprise Server
through `GITHUB_URL`) through OAuth, and the `social.OAuth2` providers an
application lists in `Options.social_providers` or a package adds with
`app.social_provider`, which read the profile with `social.user_info` or a
function of their own:

```v
route.get('/auth/{provider}/redirect', fn (mut r web.Request) web.Response {
	return social.redirect(mut r, r.path_value('provider'))
})
route.get('/auth/{provider}/callback', fn (mut r web.Request) web.Response {
	profile := social.user(mut r, r.path_value('provider')) or { return web.fail(err) }
	// Find or create the user by profile.provider and profile.id, then
	// log them in.
})
```

A login keeps its state and PKCE verifier in the session, so its
callback works once; a cancelled login is a 403 (`social.denied`), a
callback that matches no login a 403 (`social.invalid_state`), an
unconfigured provider a 404 with a warning naming the variables to set,
and a provider that fails or can't be trusted (another audience or
issuer, no subject) a reported 502 (`social.ProviderError`). Tokens
expire by the application's clock, and their `str` redacts them.
`redirect_with` adds scopes and parameters. The credentials come from
`GOOGLE_*`, `GITHUB_*` and `MICROSOFT_*` (`config.social`).
`client.fake_social` and `client.fake_social_denied` fake a login in
tests. The Go port's social_test.go and drivers_test.go are ported to
`laraveltest/social_test.v`, with the providers' endpoints faked through
`httpclienttest`.

## Phase 6: tasks, once, numbers and quotes

`laravel.task` ports the Go port's task package: `task.run` runs
functions at the same time and cancels the others at the first error,
`both` returns two values, `new_group` collects a changing set,
`map_items` and `each` work through a list with a limit on how many run
at once, `first` races functions, `timeout` bounds one (a
`task.TimeoutError` answers 504), `sleep` pauses until the context ends,
and `start` begins work that `wait` collects later. Each function keeps
the caller's context, runs as work of its own in the caller's
transaction, and returns a panic as a `web.PanicError`.

`laravel.once[T](work)` and `laravel.once_for[K, T](work)` run work at
most once in each unit of work (a request, a job's try, a command, a
scheduled task, a test client's context), share the first call among
calls at the same time, forget a call that panicked or whose context
ended, and panic, in place of waiting forever, when a value needs
itself. `laravel.number` formats numbers (`format`, `currency`,
`cents`, `file_size`, `abbreviate`, `percentage`, `ordinal`), and
`laravel.inspiring` holds the quotes the starter's `inspire` prints.
The Go port's task_test.go, once_test.go, number_test.go and
inspiring_test.go are ported; the task tests that ran on Go's fake clock
run on the real one, with margins.

## Default middleware, maintenance mode and generators

The global middleware is the Go port's now: `SecurityHeaders`
(X-Frame-Options and X-Content-Type-Options), `TrustHosts` (a 400 for a
Host that isn't APP_URL's or one of `hosts`, outside local and testing),
`HandleCORS` (CORS for `api/*` by default, with the rules of the rs/cors
library the Go port uses, ported), `PreventRequestsDuringMaintenance`,
`SpoofMethods`, `TrimStrings` and `ConvertEmptyStrings`. `CacheHeaders`
sets Cache-Control and ETags on a route. `down` (`--retry`, `--refresh`,
`--secret`, `--with-secret`, `--redirect`, `--render`, `--status`) and
`up` write and remove `storage/framework/down` in Laravel Classic's
format, with its signed bypass cookie, and
`laravel.is_down_for_maintenance` reads it. `make:command` and
`make:job` write a command or a job, in V, and add it to the `all()`
list of `commands/commands.v` or `jobs/jobs.v`, which the starter
registers; `vendor:publish` copies a namespace's views into
`resources/views/vendor`. A test client runs in the testing environment
unless it names another, as the Go port's does. The Go port's tests of
these middleware, of maintenance mode and of the generators are ported.

## Error hooks, session stores and the query listener

`Options.errors` is the Go port's `web.Errors`: `ignore` keeps a server
error out of the log and the report hook, `report` sends each server
error that is logged elsewhere (an error tracker, say), `render` gives an
error a response of its own, `respond` sees every error response,
defaults included, and `dont_flash` keeps input fields (`card.number`,
`cards.*.cvv`) out of old input beside the password fields. A provider
adds its own with `app.errors`, combined as the Go port combines a
package's: every ignore and report hook runs, the application's render
comes first and its respond last. The hooks reach every report: a
request's, `laravel.report(ctx, err)` (the Go port's `laravel.Report`)
and `web.report`, a failed job, scheduled task (a command that exits
with a status is only logged), command or background work, a search
index sync and work after a commit; a client error (4xx) is never
reported, as in the Go port. `Options.session_stores` and
`app.session_store` add session stores for SESSION_DRIVER to name (a
provider can't take a built-in driver's name or another provider's), and
`Options.query_listener` runs after every query on every connection. The
Go port's tests of these are ported (`laraveltest/errors_test.v`,
`laraveltest/stores_test.v`), with Inertia's test of a respond hook that
sends an expired form back.

## What a provider adds beside its services

A provider's register now has the rest of the Go port's `Registrar`:
`app.assets('inspire', files)` publishes a package's files at
`/vendor/inspire/` (served after the public directory, with a hash in
`?id=` that lets a browser keep a file for a year, an ETag and a 304 for
one it has), which views link with `vendor_asset('inspire',
'inspire.css')` and code with `assets.url(ctx, ...)`, and which the
application replaces with its own copy in `public/vendor/inspire/`;
`app.bare_routes` (and `Routes.bare`) adds routes without the web or api
middleware, such as webhooks; `app.ticks` adds ticks beside
`Options.ticks`; and `app.log_handler` wraps the log handler, inside
`Options.log_handler`, which sees each record first. The database's
logger, made before providers register, writes through their handlers
too. A provider's mistakes stop the application as in the Go port: an
asset namespace without files, or another package's; a mailer, queue
connection or search engine without a name, or another package's; and a
cache, session, feature or workflow store with a built-in store's name
or another package's. A misspelled SESSION_DRIVER lists the packages'
drivers, as the other stores' settings do. The Go port's package tests
of these are ported (`laraveltest/packages_test.v`).

## Trusted proxies and Laravel Cloud

`Middleware.proxies` lists the reverse proxies (addresses, networks such
as `10.0.0.0/8`, or `*`) whose `X-Forwarded-For`, `-Proto` and `-Host`
headers a request believes, as the Go port's: the visitor's address is
the last one in the chain that isn't a trusted proxy (with `*`, only the
calling proxy is trusted), and the forwarded headers from anyone else
are removed. A Host that could mislead the URLs built from it
(`example.com:@evil.com`) becomes localhost. `laravel.netip` reads
addresses and networks as Go's `net/netip` does. LARAVEL_CLOUD
(`config.app.cloud`) trusts Cloud's proxies, listens on `::` and Cloud's
PORT unless SERVER_HOST or SERVER_PORT say otherwise, and reads
DATABASE_URL's credentials as Cloud writes them (`+` for a space). The
Go port's tests of these are ported (`laraveltest/proxies_test.v`,
`config/cloud_test.v`, `netip/netip_test.v`).

## Phase 6: tracing

`laravel.tracing` is an OpenTelemetry SDK written in V: spans with W3C
trace and span IDs, the standard samplers (`OTEL_TRACES_SAMPLER` and
`OTEL_TRACES_SAMPLER_ARG`), a batch processor that exports in the
background, and an OTLP exporter that sends protobuf over HTTP to
`OTEL_EXPORTER_OTLP_ENDPOINT` (with `/v1/traces`) or
`OTEL_EXPORTER_OTLP_TRACES_ENDPOINT`, with the `OTEL_EXPORTER_OTLP_*HEADERS`,
`OTEL_SERVICE_NAME` and `OTEL_RESOURCE_ATTRIBUTES` of the Go port's
guide. Without an endpoint the application starts no spans;
`OTEL_SDK_DISABLED=true` turns it off. An export that fails is logged as
a warning, and closing the application exports what waits.
`Options.tracer` replaces the exporter, as Go's `TracerProvider`:
`tracing.with_syncer(tracing.new_memory_exporter())` keeps each span as
it ends, for tests.

Requests (`GET /users/{user}`, or `HTTP` for a method outside the
standard ones), commands but long-running ones, job attempts, scheduled
tasks, ticks, background work, workflow runs and steps are spans, and
inside them outgoing requests (one span per attempt, each with its own
`traceparent`), statements and `BEGIN`, `COMMIT` and `ROLLBACK`, cache
operations, Redis commands, pipelines and transactions, `mail.render`,
`mail.send` and `sms.send`. An incoming `traceparent` is continued; a job
continues the span that dispatched it, and the next job of a chain the
job before it; a scheduled command runs beneath its task; and a program
or shell task gets `TRACEPARENT` and `TRACESTATE`, which a command that
starts at the top continues.

```v
ctx, mut span := tracing.start(r, 'PopularPosts', tracing.int_attr('user.id', user.id))
posts := popular_posts(ctx, user)!
span.end(none)
```

`tracing.start` is a child of the span the context holds, or a trace of
its own in a long-running command. A span ends with its error, or
`none`: `end` alone marks a span as failed, with the `error.type` and
description that the error's summary gives. The framework's errors
summarize themselves without what they could quote (`database error
42P01`, `redis error WRONGTYPE`, `HTTP 404`, `timeout`, `cache decode
failed`, `Resend rejected the email with HTTP 422`, `JSON error`), also
when the application wraps them in an error with `unwrap`; another error
is `_OTHER` with its message. A statement's `db.query.text` has its
literals replaced, an outgoing URL's query values are `REDACTED`, and
spans never hold bound values, command arguments, cached values,
addresses, subjects, bodies, phone numbers or texts.

Lines logged inside a span are its events, once each: the application's
as they're written, and the framework's with only IDs, counts,
durations, statuses and names, and their errors as summaries; the log
mail and SMS transports' previews stay in the logs. JSON lines, and a
handler wrapped in `web.log_handler`, add `trace_id` and `span_id`.
`console.exit(3)` ends a command with that status, without a report.

The Go port's tracing_test.go and tracing_policy_test.go are ported to
`laraveltest/tracing_test.v` and `laraveltest/tracing_policy_test.v`,
with the leak test on SQLite (and Redis when it's set), and the
conformance table's PostgreSQL, MySQL and Redis rows when their URLs
are set.

## Phase 6 gate: strings and dates

Checking the guides against the Go port's API found helpers that were
missing. `laravel.str` now has the Go port's text helpers: `title`,
`headline`, `slug` and `slug_with`, `limit` and `words` (with `_with`
endings), `squish`, `after`, `after_last`, `before`, `before_last`,
`between`, `between_first`, `take`, `start`, `finish`, `replace_last`,
`replace_start`, `replace_end`, `swap`, `resembles`, `word_count`,
`excerpt`, `word_wrap`, `pad_start`, `pad_end`, `pad_both`, `mask`,
`deduplicate`, `digits`, `split_upper` and `ascii`, counting characters
rather than bytes. `laravel.date` has the calendar helpers: `is_past`,
`is_future`, `is_today`, `is_tomorrow`, `is_yesterday`, `is_weekend`,
`is_weekday`, `is_same_day`, `is_between`, `start_of_day`, `end_of_day`,
`start_of_week`, `first_of_month`, `last_of_month`, `add_months`,
`add_years`, `today_in` and `duration_for_humans`. The Go port's
str_test.go and calendar tests are ported.

## Phase 6 gate: the test client

The test client follows redirects to the same host, as the Go port's
does: up to 10, a 301, 302 or 303 with a GET and a 307 or 308 only for a
GET or HEAD, keeping the responses it passed in `redirects`.
`assert_redirect`, `assert_redirect_contains`, `assert_redirect_to_route`,
`assert_redirect_to_signed_route` and `assert_redirect_back` (with
`client.from(page)`) check the response to the request the test sent,
and the assertions after them check the page it reached;
`client.without_redirects()` returns redirects as they are. A status
assertion on a followed redirect says so.

Responses gained the Go port's other assertions: every status
(`assert_created`, `assert_unprocessable`, `assert_too_many_requests`,
`assert_successful`, `assert_client_error`...), `assert_header_present`,
`assert_header_contains`, `assert_download`, `assert_see_in_order`,
`assert_see_html`, the session's (`assert_session_has`,
`assert_session_where`, `assert_session_has_input`...), who is logged in
(`assert_authenticated`, `assert_authenticated_as`, `assert_guest`), the
error a response was rendered from and the errors a request reported
(`assert_error`, `assert_error_where`, `assert_reported`,
`assert_reported_where`, `assert_nothing_reported`), `assert_renders`,
`assert_inertia_matches`, `prop[T]`, `flash[T]` and `json[T]`. JSON has
`assert_similar_json`, `assert_json_path_where`,
`assert_json_missing_path`, `assert_json_count`, `assert_json_fragment`,
`assert_json_missing`, `assert_json_structure` and
`assert_exact_json_structure`, and `assert_json_matches` checks a body
with fluent assertions (`has`, `missing`, `equals`, `where`, `contains`,
`count`, `scope`, `first`, `each`, `etc`) that must check every key. A
failed assertion says what the response was: the redirects followed, its
status, its body, its validation errors and the error it was rendered
from.

The client gained `with_ip`, `with_session`, `put_json`, `patch_json`,
`delete_json`, `post_body`, `put_body`, `patch_body`, `route`,
`signed_route`, `temporary_signed_route`, `tick`, `attempt`,
`on_connection`, and `assert_reported` and `assert_nothing_reported` for
what the application reported anywhere in the test; `fake_file` and
`fake_image` make uploads, and `Setup.queue` and `Setup.lottery` name the
default queue and decide lottery draws (`Options.lottery`). A test's
application gets the Go port's test defaults for what the environment
doesn't set: debug on, memory cache, sessions, feature flags and
workflows, the sync queue, the log mailer and texter, no broadcasting,
no tracing export and bcrypt's fewest rounds. The Go port's webtest
tests and its laraveltest session, tick and queue tests are ported to
`laraveltest/webtest_test.v`.

## Phase 6 gate: streamed responses and files

`web.stream` writes a body after the handler returns, each write sent at
once; `web.stream_json` and `web.JsonStream` send a JSON array an item
at a time, under a key if given; `web.events`, `web.stream_events` and
`web.EventStream` send server-sent events, with a comment every 15
seconds while quiet and a `</stream>` end event (or `end`, or none).
An event's data is text, a `web.partial` view rendered with the
request's helpers, or JSON (`web.event_data`, `web.event`). A write
fails with `ClientGone` once the client leaves, which stops a stream
cleanly; any other failure is reported and cuts the connection, and a
client that leaves, or a server that stops, cancels an event stream's
request. The server sends a stream in chunks on a connection it hands
over to a thread, and waits for open streams for the shutdown timeout;
the test client makes the body as the server would, and panics, as the
Go port's does, when the body fails part way.

`web.file` and `web.download` serve a local file as Go's
`http.ServeContent` does (checked against 1,500 of its answers from Go
1.24): Last-Modified, the If-* preconditions, one range or several in
a `multipart/byteranges` body, 416 and its text, and the type from the
extension or from the first bytes (`mime.detect_content_type`, Go's
sniffing, checked on 468 inputs), sent with its length and without
holding the file in memory. Public files go the same way.
`web.attachment` and `web.stream_download` send a download as it is
read or made, and `web.proxy` passes an `httpclient.Stream` on without
the headers of one connection or Set-Cookie. `on_finish` cleanups run
in order once the response has been sent, the test client's too.

Requests gained `accepts`, `prefers`, `hostname`, `peek_body`,
`json[T]`, `full_url_with_query`, `full_url_without_query` and
`has_valid_signature`; `full_url` keeps the path's slash, as Go's
`FullURL` does (`http://example.com/?q=shoes`). Responses gained
`web.created`, `with_query` and `with_fragment`, and a redirect to a
location with a line break is a 500. The test client sees
`Content-Length`, which no 204 or 304 has.

## Phase 6 gate: the console

`laravel.console` is the Go port's console package. A console writes
results to standard output and messages to standard error, and has a
verbosity (`quiet`, `normal`, `verbose`, `very_verbose`, `debug`) that
`verbose`, `very_verbose` and `debug` lines follow; `error` writes even
when quiet. `table` draws a bordered table that wraps to the terminal,
`markup` renders `<fg=...;bg=...;options=...>` tags with ANSI names,
Tailwind shades (the Tailwind palette, MIT) or hex colors, at the depth
of color the terminal has, and `escape` makes dynamic text safe for it.
`note`, `new_line`, `paint` and `console.usage` (a usage error) are
there too.

Prompts: `ask`, `secret`, `confirm`, `choice`, `multi_choice`, and the
generic `select_one` and `multi_select` over `Item[T]`, with `default`,
`defaults`, `required`, `placeholder`, `hint`, `searchable`, `validate`,
`suggest`, `suggest_func` and `multiline`. On a terminal they draw in
raw mode (menus for the arrow keys and Space, suggestions for Tab, a
multiline editor), off one they read lines and take a choice's number,
with nobody to answer they take their defaults, and an `Answerer`, such
as a test's script, answers them itself. A context that ends, or a
trapped SIGINT or SIGTERM on `signals`, stops a prompt with status 130
and restores the terminal. Progress: `progress`, `spinner`,
`progress_group`, `spin` and `progress_each`, which redraw in place on
a terminal with the command's other output, and the log's lines, above
them, and write only their last message elsewhere. The Go port's console
tests are ported, its pseudo-terminal tests included (on a pty the test
opens).

Built-in commands print their listings as the Go port's do: columns
without a border, all but the first wrapping to the terminal.

## Phase 6 gate: commands

The command line runs as the Go port's does. A command declares its
options on `console.Flags` (`bool_var`, `string_var`, `int_var`,
`float_var`, `duration_var`, `func_var`), its arguments through
`WithArguments`, its aliases through `Aliased` and the signals it traps
through `Trapping`, and reads its options with `flag_bool`,
`flag_string`, `flag_int`, `flag_float` and `flag_duration`. Every
command takes `-q`, `-v` (counted: `-vv`, `-vvv`, `--verbose=N`), `-n`
and `-h`, before or after its name. A mistake on the command line, and
`console.usage` from a command, exit with status 2 and print the
mistake, the usage line and ``For more information, try `--help`.``;
`console.exit(code)` chooses the status. `help`, `list` and
`<command> --help` print Go's help, with each option's default.
Commands that can't be added (a Laravel name, a duplicate, a name with
a space, an alias that is another command's name, an option every
command has) stop the application with Go's messages. A trapped signal
reaches the command on `c.signals` in place of ending its context;
another ends the context, and a second one ends the process. A panic in
a command is reported as its error.

`route:list` prints Go's table and JSON, with the health route first
and `--method`, `--name`, `--path`, `--handler`, `--json` and
`--middleware` (or `-v`). `laraveltest`'s `command` and `command_args`
take `answer` and `signal`, and a recording client keeps the mistakes
of the script (a question asked out of order, an answer left over, a
signal not received). The Go port's command tests are ported.

## Phase 6 gate: the rest of the gate

- Routing: `resource` and `singleton` register the conventional routes,
  `domain('{account}.example.com')` routes by host (more specific domains
  first, the domain's parameters read with `path_value`), `timeout` limits
  a router's or a route's time to answer (30 seconds by default, a 503
  past it, the request's context ended with the cause), `static` serves a
  directory, and `handle('POST /path', h)` mounts a handler that reads the
  body itself. `route:list` shows domains and fallbacks. A path under the
  API prefix that no route answers is a JSON 404 from the API group's own
  fallback, after any of the application's. `web.within` is the Go port's
  `Handler.Within`.
- URLs built in a request start at the scheme and host the request
  arrived at, and at APP_URL elsewhere, as the Go port's request scope; a
  named route with a domain is built on that host, and signatures verify
  against the same root.
- `APP_BASE_PATH` (relative to the directory of `.env`) is where public,
  storage, views, migrations, logs and the rest resolve;
  `cfg.app.public_path(...)` and `cfg.app.storage_path(...)` join onto it.
- Redis: `publish`, `subscribe` and `psubscribe` (a subscription on a
  connection of its own that connects again and subscribes again when it
  is lost), hashes, lists, sets and sorted sets (`zadd`,
  `zrange_by_score` with `ZRangeBy` and the others). The Redis cache store
  is a `cache.ManyStore`, so `many` and `put_many` take one round trip.
- The middleware option's `m.replace(middleware.TrimStrings{except: ['name']})`
  and `m.remove(middleware.ValidateCSRFToken{})` change a default
  middleware, by its type, in whichever groups have it (`web.replace_in`
  and `web.remove_from` do it for one list).
- `db.transaction_value_with_attempts`, and a transaction that retries
  stops when its context ends.
- `HttpError`'s message carries its cause when it has no message of its
  own ("Service Unavailable: routing: GET /quick took longer than 1ms to
  answer"), and `unwrap` returns it.

## After the gate: the transport, password confirmation, settings and Jinja

- The HTTP client's transport does what Go's `http.Transport` does for
  the Go port. It asks for gzip and reads the body decompressed (Go's
  `compress/flate` and `gzip` reader are ported as `laravel.flate`, and
  checked against 436 vectors Go produced), unless the request asks for
  an encoding or a range itself. It takes its proxies from `http_proxy`,
  `https_proxy` and `no_proxy` as `http.ProxyFromEnvironment` does (an
  HTTP proxy forwards http:// requests and tunnels https:// ones with
  CONNECT, through an https:// proxy as well, with TLS inside its TLS;
  SOCKS5 works for both); `Pool.use_proxies` sets them instead. Over TLS
  it offers h2 and speaks HTTP/2 when the server chooses it, ported from
  Go's bundled HTTP/2 client: the requests to a host run as concurrent
  streams on one connection, with Go's settings, header encoding, flow
  control both ways, streamed request bodies, resets and GOAWAY, error
  texts, and retries of streams the server refused or never took. Idle
  connections are kept as Go's DefaultTransport keeps them (2 a host,
  100 in all, 90 seconds). `Incoming.proto` says which protocol
  answered; `Pool.use_root_cas` sets the certificates TLS trusts.
- `auth.RequirePassword` is the `password.confirm` middleware: a JSON
  request that hasn't confirmed its password in the last
  `AUTH_PASSWORD_TIMEOUT` seconds (three hours by default) gets a 423, and
  any other goes to the confirmation page and comes back after.
  `auth.confirm_password` records a confirmation.
- The starter has the Laravel starter kit's settings pages: profile
  (name, email, deleting the account), password (behind password
  confirmation) and appearance (light, dark or system, kept in a cookie
  the server reads so the first paint is right).
- Jinja's custom syntax, fuel and Unicode identifiers (see the templates
  section).

## Differences from the Go port

A few things differ, because of what V allows:

- An Inertia prop is an `inertia.Value`: a string, number, bool or list,
  nested `inertia.Props`, an `inertia.Func`, a `Prop`, or any other value
  through `inertia.value(v)`. `inertia.props({..})` gives a map literal of
  mixed types its type. A typed function is a prop through `inertia.func`
  or `inertia.lazy`. Go's `Defer` and `For` are `deferred` and
  `for_duration` (`defer` and `for` are V keywords).
- An Inertia page's nested map filters by path on partial reloads when it
  is `inertia.Props`; a struct or a V map given through `inertia.value`
  goes whole, as Go's structs do.
- A cache store's `get` returns the bytes and whether it found them, and
  `compare_and_swap` takes `old ?[]u8`, where Go uses nil slices. A
  background refresh runs in a thread of its own; `cache.wait(ctx)` waits
  for them, and commands do before they exit.
- Error pages name a status as the Go port does: "Server Error" for a 500,
  "Unprocessable Content" for a 422.
- A job is listed with `queue.job[T]()`, which finds its optional methods
  at compile time, where Go reads them by reflection. A job's name is its
  type's name with its module, such as `jobs.ProcessPodcast`. Its fields
  are written by `jsontext` and read back by `json2`.
- A driver's `reserve` returns the job and true, or `queue.no_job()`.
- An email's `mailable_name` is
  the type's name without its module, such as `OrderShipped`: V names an
  interface's concrete type that way. A transport names its provider for
  its span with a `provider()` method, as `resend.Transport` does.
- `Message.data` is a view's data, made with `mail.data(value)`, since a
  struct field can't be generic. A text view is an `.html` file rendered
  without escaping, where Go uses a `.txt` text/template.
- `urls.verify` takes the path and query the client sent, such as
  `r.raw_path` and `r.raw_query`; the errors are `urls.InvalidSignature`
  and `urls.ExpiredSignature`.
- The built-in emails go through the user's `mail_address()` method,
  where Go's generic functions constrain the user type to a
  `mail.Recipient`.

- V's event listeners take one type each, so `event.dispatch` checks at
  compile time whether an event is a `broadcast.Event`, where the Go port
  listens with the broadcaster for the interface. `broadcast_with` and
  `broadcast_props` return a `jinja.Value` (from `jsontext.value`), where
  Go returns `any`.
- A presence channel's callback returns a `broadcast.Member` without an
  id to refuse the subscription, where Go's returns nil.
- The `laravel.broadcast.deliver` job holds its message as a string of
  JSON, since V's decoder can't keep a payload's bytes in an object.

- An ability is a struct made by `auth.ability` or `auth.guest_ability`,
  where Go has two function types; a guest is `none`.
- A `Users[U]` provider implements all four methods (it can keep a
  `ModelUsers` field for the ones it doesn't change): V doesn't find a
  generic interface's methods through an embedded struct. Two providers
  for one user type are named by their places in `Options.users`, since
  V can't name the type inside a generic interface.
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
- A field marked `@[laravel.db.JsonColumn]` takes the place of Go's
  `db.JSON[T]` wrapper, so the field keeps its own type.
- `schema.create(ctx, ...)` and its relatives are functions of the
  `schema` module, where Go has `conn.Schema().Create(...)`. `schema.tables`
  returns each table's name and schema as the Go port does;
  `schema.table_names` and `schema.column_names` return the names alone,
  as PHP Laravel's `getTableListing` and `getColumnListing` do.
- A table lock is `.no_lock`, `.shared` or `.exclusive` (`lock` and `none`
  are V keywords).
- A connection is opened on first use, so a URL that the driver can't
  read fails at the first query, not when the application starts.
- A listener's query has `statement` where Go has `SQL` (`sql` is a V
  keyword).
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
- Search marks fields with `@[laravel.search.Field('text,weight=3')]`
  for Go's `search:"text,weight=3"` tag, and lists models with
  `search.searchable[T]()` or `search.searchable_document[T, D]()` in
  place of zero values found by reflection. Filters take `db.Value`s
  (`where_in` a `[]db.Value`, so Go's "takes a slice" error can't
  happen), `options` takes `map[string]jinja.Value`, and `search.sync`
  takes a list of models where `search.sync_query` takes a model query.
  Messages name models by V's type names, so `SearchPost` rather than
  `search_test.post`, and name V's methods. A sync job holds each key as
  its JSON text, since V's decoder can't keep raw JSON, and the
  Meilisearch filter of a null value is `null`.
- A workflow suspends by returning a `workflow.Suspended` error, which
  `handle` must pass on, where the Go port ends the goroutine. Workflows
  are listed with `workflow.define[W]()` or
  `workflow.define_with_output[W, T]()`, and the operations that take a
  type are functions of the run: `workflow.step[T](mut run, ..)`,
  `workflow.task[T]` (Go's `Run.Go`), `wait_for`, `wait_within` (which
  returns a `Waited[T]` with `ok`), `inbox`, `new_token`. `Token[T]` is
  a struct holding the name, since V has no generic string type. Options
  are `@[params]` fields (`tries: 3`, `name: 'grace period'`, `expires:
  time.hour`, `through: 'route'`), `workflowtest` takes its options as
  `steps` and `tokens`, and its fake matches workflows by their
  registered names. A start that claims an owned token returns the
  `TokenOwnedError` itself, with the workflow in its message, for Go's
  wrapped one. Console filters are written `--status=failed`, a repeated
  `--attribute=` is kept in order, and a usage error exits with 1. The
  database store runs outside the context's transaction, as Go's runs on
  its own connection.
- Social login's providers are named by strings (`social.google`,
  `'gitlab'`). It calls the providers through the application's HTTP
  client, with a 15 second timeout, where the Go port uses a client of
  its own, so `httpclienttest` fakes them. A provider's `user` function
  returns a `Profile` rather than a pointer, so Go's test of a nil
  profile has no counterpart. Registration problems name the service
  provider that made them. A failed login's error is checked where the
  test's route sees it, since the test client doesn't keep reports.
- `go` and `map` are V keywords, so `task.Go`, `Group.Go` and `task.Map`
  are `task.start`, `Group.start` and `task.map_items`. `once_for` tells
  keys apart by their text, and a `web.PanicError` holds the panic's
  message without its stack.
- The generators write V: a command is a struct with `name`,
  `description` and `run`, listed as `console.Command(PrunePosts{})`,
  and a job is listed as `queue.job[ProcessPodcast]()`; a job in another
  module, such as `orders.Fulfill`, is listed by the module's name,
  which jobs.v imports. Laravel's views are published from the `laravel`
  namespace (`vendor:publish laravel mail.layout`), where the Go port
  has `mail` and `auth`.
- A hook of `web.Errors` that returns no response returns `none` (Go's
  `nil`), and the report hook of an error reported with a context
  derived from a request receives that context, where the Go port gives
  it the request.
- A package's assets and views are maps of file paths to contents (as
  `$embed_file` reads them) where Go has an `fs.FS`, and its asset
  responses don't answer range requests, which Go's `http.ServeContent`
  does.
- SERVER_MAX_CONNECTIONS isn't read: V's fasthttp server has no limit on
  connections. A request without a Host header (a test's) starts its
  URLs at APP_URL, where the Go port's test requests have the host
  example.com.
- Tracing is the framework's own OpenTelemetry SDK, as V has no
  OpenTelemetry module: attributes are typed values (`tracing.str_attr`,
  `int_attr`, `bool_attr`, `strings_attr`) where Go's `tracing.Start`
  takes key-value pairs, and a span is ended with its error,
  `span.end(err)`, where Go's code calls `telemetry.End`. The
  framework's lines are told by their logger's package (`laravel/db`),
  where Go reads the caller's; a line of any other logger is the
  application's, so a library's lines export as the application's do.
- A statement's span ends when the statement returns, with its rows
  read, where Go's lasts until the rows close. SQLite's errors have no
  code, as with Go's SQLite driver, so a failed statement there is
  `database error` with `error.type` `_OTHER`. V's JSON writer writes
  what it can't encode, so a JSON response doesn't fail, and some of V's
  JSON decoding errors are plain messages, which a span exports as the
  application's.
- The date module's calendar helpers read a time's calendar in UTC, as
  its `for_humans` and `diff_in_days` do, since V's times have no
  location; `date.zoned(t, loc).wall` gives a zone's wall clock to work
  on, and `date.to_utc` turns the result back. `excerpt` returns none
  for Go's false.
- A failed test assertion panics, as V's tests stop at a failure, where
  Go's reports it and goes on. Expected JSON is written as V values
  compared as their JSON; a structure for `assert_json_structure` is
  written as JSON (`'{"data": {"*": ["id"]}}'`), since a V list can't
  mix names and maps. `assert_error` and `assert_reported` match an
  error of the target's type with its message, through the errors it
  wraps, for Go's errors.Is; `with_session` takes `json2.Any` values.
  Route parameters are a map (`{'order': '42'}`).
- A stream's producer takes a `StreamWriter` and returns an error,
  and a JSON stream's items are sent with `send(item)!`, where Go uses
  iterators; `web.events` takes Go's yield style. A closure copies the
  request, so a producer that watches for cancellation keeps `&r`.
  `web.proxy` takes an `httpclient.Stream`. A stream's connection
  closes when its body ends. Request bodies are held in memory, so
  `peek_body` can't fail, and an empty body is "The request body is
  empty." for `json[T]`.
- Prompt options are functions, as Go's are, but `default`, `defaults`
  and `validate` keep the type of their value and check it against the
  prompt's answers when it is asked (Go's take `any`). `select` is a V
  keyword, so Go's `Select` and `MultiSelect` are `select_one` and
  `multi_select`; a check returns an error with `!`.

- A command declares its options on `console.Flags` and reads their
  values with `c.flag_bool('admin')` and the like, where Go binds them
  to the command's fields through a `flag.FlagSet`; `c.options` holds
  only the options given. V can't name a function, so `route:list`
  shows a handler as `Closure` unless the route is a view, a redirect
  or an Inertia page, and middleware by its short type name (there is
  no fuller name at `-vv`). A signal prints by Go's names through
  `console.signal_name`.

- Handlers run on a thread of their own under a route's timeout, as Go
  runs them on a goroutine; the request is a copy until the handler
  answers in time. A request's context in `web.within` ends with the
  timeout's cause as its `err()`. Go's `Handle` takes an `http.Handler`;
  V's takes a `web.Handler` that reads `r.body` itself.
- `zadd` takes a list of members where go-redis takes them variadic: V
  drops a method whose variadic parameter is a struct. The Redis client
  has typed methods for the common commands; `do` runs any other.
- `db.Query.chunk`'s callback forms are `row_pages` and `row_pages_by_id`
  (pages of rows a caller turns into values), and the paginators' are
  `paginate_with`, `simple_paginate_with` and `cursor_paginate_with`.
  `WithMorphs` and `WhereGroupOn` aren't needed: a V morph is a sum type,
  not a runtime registry. Mail's `AttachFS` is `attach_files`, `IsText` is
  the `mail_text` view global, and queued mail goes through the
  application's queue rather than a `QueueFunc`. Pagination's `NewSimple`
  and `Map` are `simple` and `transform`; `NewSequence` is `sequence`;
  `FakeDisk` is `Setup.fake_disks`.

- The proxy variables are read when a pool is made, where Go reads them
  once per process.
- MiniJinja's optional features are Cargo features chosen when it is
  built; here they are settings of an environment.

Notes about the V compiler found along the way are in `spikes/README.md`.
