# Spikes: can V carry Laravel's design?

Each spike tests one part of the planned API against a real V compiler:
V 0.5.2, commit 3c1ca71, built 4 Dec 2026. Run them all with `./run.sh`.
All spikes build with `-W` (warnings are errors).

| Spike | What it proves | Result |
| --- | --- | --- |
| `s1_context_test.v` | The app and a typed `Services` struct ride in `context.Context`; `services_of[T](ctx)`; apps stay isolated | Pass |
| `s1b_checked_any_test.v` | A generic helper can do a checked downcast from `context.Any`, so the wrong type gives `none` with no `unsafe` | Pass |
| `s2_validate_test.v` | `r.validate[T]()` binds form input into a struct and checks pipe rules from typed attributes; reports every error with 422 | Pass |
| `s2b/` | Typed attribute schemas (`@[attribute]`) across modules: `@[model.Table(name: ...)]`, `@[model.HasMany]`, `@[validation.Validate(rules: ...)]` | Pass |
| `s3/db_test.v` | Own SQLite driver over the C API, typed values (NULL, '', blobs, floats stay distinct), query builder, parameter binding, 404 error type | Pass |
| `s3/model_test.v` | `model.query[T]()`, `find`, `create` with timestamps, option fields as NULL, custom tables and columns, has-many eager loading in one extra query | Pass |
| `s4/web_test.v` | Router with params, 404 and 405, groups, named routes, startup checks, middleware, `web.fail`, panic recovery to 500, real server under concurrent load and idle connections | Pass |

## Findings that change the plan

1. **Serve through `fasthttp`, not `net.http`.** On a 2-CPU machine, two idle TCP
   connections made a `net.http` server unreachable until its 30-second header
   timeout: it holds one worker thread per open connection, and has one worker per
   CPU by default. Through `fasthttp` (epoll), a request was answered in 7 ms with
   20 idle connections open, and 200 requests from 32 parallel clients (50 of them
   panicking) all got the right status in 0.6 s.
2. **Write our own database drivers over the C client libraries.** V's
   `db.sqlite` returns every value as a string (NULL reads as '') and binds every
   argument as text. Its typed statement API is private. Our driver in
   `s3/lv/db/sqlite` is about 200 lines.
3. **Use typed attribute schemas, and build with `-W`.** Plain string attributes
   are deprecated. Schemas are checked by the compiler: an unknown field or a
   missing argument is an error. A misspelled attribute *name* is only a warning,
   which `-W` turns into an error. Schema fields cannot have defaults, so optional
   settings are their own attributes (`@[model.HasMany; model.ForeignKey(name: 'x')]`).
4. **Panic recovery works** (`recover()` in a deferred block), so one bad request
   cannot take the server down. A recovering function returns its zero value, so
   the kernel writes the response through a `mut` parameter.

## V compiler problems found, with workarounds

| Problem | Workaround |
| --- | --- |
| A variadic call on a generic struct's method fails to compile when another call is chained after it (`.with('a', 'b').get()`) | `with('comments')` takes one relation; chain calls for more |
| Inside `$for field in T.fields`, `item.id` is rejected ("no field named id") | Read keys into an array before the reflection loop |
| Inside `$for`, a local inferred from a generic call gets the wrong C type (`string` instead of `[]Comment`) | Pass results straight to generic helper functions |
| `sql` can't name a variable or parameter (it is the built-in ORM's keyword), and `it` is magic inside `map`/`filter` | Name them `stmt_sql` and `item`. Keywords are fine as method names (`match`, `select`, `lock`), and `with` isn't a keyword at all |
| `json` module removed | Use `json2` |
| `net.http.Server.stop()` waits up to `accept_timeout` (30 s) | Irrelevant once we serve through `fasthttp`, which has `shutdown(timeout:)` |

| A closure that captures a value of a generic type inside a generic function needs the type listed (found in Phase 2) | Write `fn [factory] [T](...)`, with the generic list after the captures |
| A smart cast doesn't survive `unsafe { v }`: after `if v is &T { x := unsafe { v } }`, `x` is still the interface in C | Return the cast value from a small function |
| A function in `module main` named like a C library function, such as `mysql_options`, fails to compile | Give it another name; functions in other modules are prefixed |
| Two builds of the same source give different binaries: the debug information holds a temporary path | Hash the source, not the binary, to tell whether something changed |
| Inside `$for`, `shape_of[field.typ]` can't be taken as a function value | Pass a pointer to the field to a helper and call the builder directly |
| `&s.field` is refused for an option field, even in `unsafe` | Name the field (`field_named('bio', ...)`) |
| A smart cast inside a `return match` expression's branch miscompiles (`string__str(value)`) | Use a statement `match` with a `return` in each branch |
| A `match` expression whose branches mix a const struct and an interface value miscompiles | Choose in a function that returns from each branch |
| Struct fields named `max_int` or `min_int` collide with C macros | Rename the field and keep the JSON name with `@[json]` |
| `&SumType(vcalloc(..))` miscompiles | Box the value in a struct |
| `rune` is unsigned, so `rune(-1) < 0` is false | Use `i32` where -1 means "none" |
| `!?T` (a result of an option) isn't allowed, nor `IError` in a multi-return | Return `(T, bool)` |
| `C.strtod` reads 0 without its header | `#include <stdlib.h>` |
| Escaped names such as `m.@in` don't work across modules | Name them otherwise (`one_of`, `rules_for`) |
| A map value read from a `const` must be cloned | `.clone()` it |
| A test's `@VMODROOT` is the test's module root, not the repository's | Use `@DIR` for test data |
| With a selective import (`import laravel.validation { Value }`), `x is map[string]Value` is true for every variant | Import the module and write `validation.Value` |
| A method `e.lookup(name)` with an `or` block miscompiles once a module in the build has a function `lookup` that returns two values | Give one of them another name |
| An option of a fixed array (`?[2]T`) doesn't compile in generic code | Use a list or an option of a struct |

These should be reported upstream to vlang/v with minimal reproductions.

- **A struct field named `new` anywhere in a program breaks a generic call
  whose argument is a function named `new`**: with `model.Change` holding
  a field `new`, `laravel.build_services(services.new)` in the starter
  left `laravel__build_services` undefined at link time. The field is now
  `after` (and `old` is `before`).
- Inside a module of the framework, `import rand` finds a sibling module
  named `rand` before V's own, so a framework module may not be called
  `rand` (or any other name of V's library that a sibling imports). Go's
  PCG port is `laravel.pcg`.
- `$embed_file('x')` reads the file at run time in a build without
  `-prod`, from the path it had at compile time; `-prod` embeds it.
- A local variable can't be named like a function of its module
  (`count`, `shown`), or V gives a "shadows a function" notice.

## The service container (`container/`)

PHP Laravel and the Rust port have a service container, and so does this
port: `laravel.container`, built after this spike. Before planning it,
`container/container_test.v` checked what the design needs from V. Every
check passes with `-W`:

| Check | Result |
| --- | --- |
| Services keyed by their type (`typeof[T]().idx`), registered and resolved through generics | Pass |
| `instance` (a finished value), `singleton` (built on first use, then shared), `bind` (built every time) | Pass |
| Contracts: an interface registered under its own type, kept in a box on the heap, and replaced by registering again, as a test's fake would | Pass |
| A service that isn't registered, and a factory that fails, are errors; the failed factory runs again on the next resolution | Pass |
| A service that depends on itself is an error that shows the chain (`A -> B -> A`), found without global state | Pass |
| Sixteen threads asking for a singleton first build it once and get the same one | Pass |
| A struct is built from its `@[Inject]` fields at compile time | Pass |

Two things V can't do, which shape the plan: it has no runtime reflection, so
nothing can be built from a constructor's parameter types as in PHP, and no
way to find every function that carries an attribute, so services are listed
by providers or by the application, not discovered.

## Not covered yet

- Typed columns generated from models (we use string column names, as in Go).
- Templates, sessions, queues and the rest: Phase 3 and later.
- A pointer to a field whose type is an alias (`type Role = string`) has
  the alias's type index when passed straight to a generic function, but
  the base type's index when reached through a comptime selector
  (`&s.$(field.name)`). `$for field` gives the alias's index as
  `field.typ`. Validation keys a field by both.
- `$if T is $alias` with `$if T.unaliased_typ is string` reaches the type
  an alias names.
- `&s.$(field.name)` on a function field gives the function pointer, not
  the field's address (even through a nil probe, so it crashes). Guard
  with `$if field.typ is $function`; shapes work the offset out from the
  previous field's end.
- Two embedded structs that both define a method leave it unpromoted, and
  `$if T is Iface` then still holds but `dst.method()` fails to compile.
  Calling through the interface (`Iface(dst).method()`) compiles. A
  `$for method in T.methods` loop that calls `dst.$method(...)` also
  works, but made the checker run out of memory on other test programs.
- A struct's field of an interface type can carry another type number
  (`field.typ`) than `typeof[I]().idx` gives where the interface is
  registered, once the program grows. The container finds an injected
  interface by its name.
- A struct with a field and a method of the same name (`parent` and
  `parent()`) passes the checker, but assigning the field
  (`c.parent = m`) makes C that doesn't compile: V takes the method's
  closure. Give the field another name.
- `is` is a keyword, so a method can't be named `is` (`is_type` in
  `laravel.mimetype`).
- A const may hold a reference built by a function
  (`const root = t_root()`), as mimetype's detection tree does.
- `mut b := given` on an immutable slice parameter, and reslicing a
  `mut` slice into another variable, are notices about aliasing or an
  implicit clone; `unsafe { given }` keeps the alias without a copy when
  only the bounds move.
- A struct field of a function type that returns a result of another
  module's interface (`fn (next log.Handler, env &config.Env) !log.Handler`)
  can make C that declares the result type before the interface, in a
  program that doesn't import that module itself. `laravel.Options.log_handler`
  returns the handler without an error.
- `$if T is time.Duration` holds for every i64, since Duration is an alias:
  check the plain integer types first, and take durations through their
  own function.
- A sum type named `Value` with another module's `Value` among its
  variants (`pub type Value = jinja.Value | Func | ...`) confuses the two:
  `Value(jinja.none_value)` builds a value whose tag is another variant's,
  so `is Func` holds and calling it crashes. `laravel.inertia` wraps the
  other module's value in a struct of its own (`Json`).
- A sum type can hold a struct that holds the sum type when the field is
  a list (`value []Value`), which needs no pointer.
- `http.fetch` with `max_retries: 0` makes no attempt at all; one attempt
  is `max_retries: 1`.
- In a generic struct's method, a field named `run` read into a local
  (`mut owner := t.run`) gets a function's type in C, which crashes or
  doesn't compile, even after renaming the local: V seems to find a
  function called `run` first. `laravel.workflow` names such fields
  `owner`, and moves field updates through a pointer into non-generic
  methods (`task_started`, `inbox_read`).
- In a struct with a field and a generic method of the same name
  (`started` and `started[W]()`), `f.started[W]()` indexes the field:
  the C doesn't compile. Give the field another name.
- A function that returns `(?&T, []string)` built in an or-block can
  make C that doesn't compile; returning `!&T` works.
- A method whose variadic parameter is a struct (`zadd(..., members ...Z)`)
  is left out of the C: calls to it don't compile ("invalid initializer").
  Take a list.
- `context.with_cancel_cause` on a context that isn't a cancel context
  spawns a thread that waits for the parent to end, which never happens
  for a background context: one thread per call. A request's timeout uses
  a small context of its own instead.
- `min` isn't a builtin function; write the comparison.
