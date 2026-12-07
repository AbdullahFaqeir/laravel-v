# Differences From the Go and PHP Ports

This framework follows the official Go port
([laravel/go-framework](https://github.com/laravel/go-framework)) for how
an application is put together, and Laravel's PHP framework for names and
behaviour that the Go port doesn't have. V is neither Go nor PHP, so some
things are written differently. This page lists each of them; the guides
use the V forms throughout.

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
  `$embed_file` reads them) where Go has an `fs.FS`.
- A request without a Host header (a test's) starts its URLs at APP_URL,
  where the Go port's test requests have the host example.com.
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
  `database error` with `error.type` `_OTHER`. Some of V's JSON decoding
  errors are plain messages, which a span exports as the application's.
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

- MiniJinja's optional features are Cargo features chosen when it is
  built; here they are settings of an environment.

