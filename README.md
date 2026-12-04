# Laravel for V

A port of the Laravel framework to the V language, modelled on the official
Go port ([laravel/go-framework](https://github.com/laravel/go-framework)):
one `Options` struct describes the application, the application travels in a
`context.Context`, and there are no globals, no service container and no
facades.

| Directory | What it is |
| --- | --- |
| `laravel/` | The framework (`import laravel`, `laravel.web`, `laravel.routing`, ...) |
| `starter/` | A new application, the equivalent of `laravel/laravel` |
| `spikes/` | Phase 0 experiments that checked the design against the V compiler |

Status: **Phase 1 (core kernel) done.** See the roadmap in the study doc.

## Requirements

- V 0.5.2 at commit 3c1ca71 or later (`v version`)
- Link the framework so applications can import it:
  `ln -s "$PWD/laravel" ~/.vmodules/laravel`

## Running the starter

```sh
cd starter
cp .env.example .env
v run .                  # serves on http://127.0.0.1:8000
v run . route:list       # or: list, about, inspire
v -W test tests          # feature tests
```

Build with `-W` (warnings are errors) so a misspelled attribute name fails.

## Tests

`./test.sh` runs the framework, starter and spike suites.

## What Phase 1 includes

- `.env` and environment reading with typed getters; every invalid or missing
  variable and every routing conflict is listed at startup, and the app exits
  before serving.
- Router: `{param}` segments, prefixes, groups, named routes and URL generation,
  405 with `Allow`, HEAD answered by GET routes, fallback route, files from
  `public/`.
- Kernel: health route before middleware, request IDs, trailing-slash
  removal, method spoofing (`_method`), global/web/api middleware, panic
  recovery to 500, JSON or HTML error rendering (details only with `APP_DEBUG`).
- Services built once per application and read with `services.from(ctx)`.
- Console: `serve`, `list`, `route:list`, `about`, and your own commands.
- Serving on `fasthttp` (epoll) with graceful shutdown on SIGINT/SIGTERM.
- `laravel.laraveltest`: an in-process client with `assert_ok`, `assert_json`,
  `assert_see`, command assertions and more; each test builds its own app.

## Differences from the Go port so far

- Route files export `web_routes` and `api_routes`: a function named `web`
  would clash with the `laravel.web` import in the same file.
- Eager loading will be `with_('relation')`, since `with` is a V keyword.
- Attributes are typed schemas, such as `@[model.HasMany]`, instead of
  string tags.
