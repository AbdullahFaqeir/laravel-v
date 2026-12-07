# Deployment

- [Introduction](#introduction)
- [Server Requirements](#server-requirements)
- [Building for Production](#building-for-production)
- [Running the Server](#running-the-server)
    - [Behind a Reverse Proxy](#behind-a-reverse-proxy)
    - [Graceful Shutdown](#graceful-shutdown)
    - [Connection Limits](#connection-limits)
- [Running Workers and the Scheduler](#running-workers-and-the-scheduler)
- [Deploying](#deploying)
- [The Health Route](#the-health-route)
- [Debug Mode](#debug-mode)
- [Laravel Cloud](#laravel-cloud)

<a name="introduction"></a>
## Introduction

A Laravel for V application deploys as one binary, with its views and
schema dumps inside it. Put the binary, `public/` and a `.env` (or
environment variables) on a server, and run it.

<a name="server-requirements"></a>
## Server Requirements

- Linux, macOS or another platform V builds for.
- The client library of your database (`libpq`, `libmysqlclient` or
  `libmariadb`; SQLite is built in).

<a name="building-for-production"></a>
## Building for Production

```sh
npm run build
v -prod -o example-app .
```

`-prod` builds with the C compiler's optimizations. Keep the build's
`public/build` beside the binary.

<a name="running-the-server"></a>
## Running the Server

```sh
./example-app                 # serve on SERVER_HOST:SERVER_PORT
./example-app serve --host=0.0.0.0 --port=8080
```

The server is the framework's own, on an event loop with handlers on
threads of their own. Run it under a process manager such as systemd,
which restarts it when it stops.

<a name="behind-a-reverse-proxy"></a>
### Behind a Reverse Proxy

Behind nginx, Caddy or a load balancer, list the proxies the application
should believe, so it knows the visitor's address and scheme:

```v
middleware: fn (mut m laravel.Middleware, _ &config.Config) {
	m.proxies = ['10.0.0.0/8']
}
```

Set `APP_URL` to the public URL; `TrustHosts` refuses requests for other
hosts.

<a name="graceful-shutdown"></a>
### Graceful Shutdown

On `SIGTERM` or Ctrl+C the server stops accepting connections, waits up to
`SERVER_SHUTDOWN_TIMEOUT` seconds (20) for requests, streams and
background work in progress, then cancels what still runs.

<a name="connection-limits"></a>
### Connection Limits

`SERVER_MAX_CONNECTIONS` (8192) caps the connections the server holds
open at once; past it, new connections wait in the kernel's queue until
one closes, as Go's `netutil.LimitListener` does. `0` removes the limit.

<a name="running-workers-and-the-scheduler"></a>
## Running Workers and the Scheduler

Run queue workers under your process manager:

```sh
./example-app queue:work --max-time=3600
```

and the scheduler from cron, every minute:

```text
* * * * * cd /srv/example-app && ./example-app schedule:run >> /dev/null 2>&1
```

<a name="deploying"></a>
## Deploying

A deployment typically:

```sh
./example-app down --retry=60     # optional: maintenance mode
./example-app migrate --force
./example-app queue:restart       # workers stop after their jobs, to run the new code
./example-app schedule:interrupt
./example-app up
```

`migrate` holds a lock, so two deployments at once don't run a migration
twice.

<a name="the-health-route"></a>
## The Health Route

`Routes.health`, `/up` in the starter, answers `GET` with a 200 before
any middleware runs, for load balancers and uptime monitors.

<a name="debug-mode"></a>
## Debug Mode

`APP_DEBUG` must be `false` in production, so error messages stay in the
logs.

<a name="laravel-cloud"></a>
## Laravel Cloud

With `LARAVEL_CLOUD=true` the application trusts Cloud's proxies, listens
on `::` and Cloud's `PORT`, reads `DATABASE_URL` as Cloud writes it, adds
Cloud's buckets as disks (`LARAVEL_CLOUD_DISK_CONFIG`) and its managed
queues as the `cloud` queue connection, and can log to Cloud's socket
(`LOG_CHANNEL=laravel-cloud-socket`).
