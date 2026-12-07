# Testing: Getting Started

- [Introduction](#introduction)
- [Environment](#environment)
- [Creating Tests](#creating-tests)
- [Running Tests](#running-tests)
- [The Test Client](#the-test-client)
- [Test Defaults](#test-defaults)

<a name="introduction"></a>
## Introduction

Laravel for V is built with testing in mind. Tests are V's own: functions
named `test_*` in files ending `_test.v`, run by `v test`. The framework
adds `laravel.laraveltest`, a client that builds your application in the
test's process and sends it requests, runs its commands, and asserts on
what came back, without a server or a browser.

The starter's tests are in `tests/feature`, and `tests/tests.v` builds
the application for them.

<a name="environment"></a>
## Environment

A test client reads `.env.testing` when it exists, and `.env` otherwise,
and runs in the `testing` environment. `tests.new` gives each test a
database of its own, built by your migrations (see
[Database Testing](database-testing.md)), and settings may be changed per
test:

```v
client := tests.new(laraveltest.Setup{
	env: {
		'MAIL_MAILER': 'log'
	}
})
```

<a name="creating-tests"></a>
## Creating Tests

A test is a function in a `_test.v` file:

```v
module main

import laravel.laraveltest
import tests

fn test_the_application_returns_a_successful_response() {
	client := tests.new(laraveltest.Setup{})

	client.get('/').assert_ok()
}
```

A failed assertion panics with what the response was: its status, its
body, the redirects it followed, its validation errors and the error it
was rendered from.

<a name="running-tests"></a>
## Running Tests

```sh
v -W test tests
v -W test tests/feature/auth_test.v
```

`-W` turns warnings into errors. The framework's own suite runs with
`./test.sh` in this repository.

<a name="the-test-client"></a>
## The Test Client

`laraveltest.new(options, setup)` builds a client from your application's
options; the starter's `tests.new` wraps it with the testing settings:

```v
pub fn new(setup laraveltest.Setup) &laraveltest.Client {
	mut env := {
		'APP_ENV':   'testing'
		'APP_DEBUG': 'true'
	}
	for k, v in setup.env {
		env[k] = v
	}
	return laraveltest.new(bootstrap.options(), env: env, refresh_database: true)
}
```

| Setup | What it does |
| --- | --- |
| `env` | Variables over `.env.testing` |
| `refresh_database` | A database of the test's own, in a transaction never committed |
| `seed_once` | Seeders whose rows every test starts with |
| `fake_disks` | Storage disks replaced by temporary local ones |
| `queue` | A default queue connection in place of `sync` |
| `lottery` | How lottery draws come out |
| `keep_clients` | Keep earlier clients open on a server database |

`client.context()` is a context of the application, for code a test calls
directly, and `client.app` the application itself.

<a name="test-defaults"></a>
## Test Defaults

What the environment doesn't set takes the Go port's test defaults: debug
on, the memory cache, sessions, feature flags and workflows, the `sync`
queue, the `log` mailer and texter, no broadcasting, no trace export and
bcrypt's fewest rounds.

Next: [HTTP Tests](http-tests.md), [Console Tests](console-tests.md),
[Database Testing](database-testing.md) and [Mocking](mocking.md).
