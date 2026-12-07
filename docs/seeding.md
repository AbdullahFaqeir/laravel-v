# Database: Seeding

- [Introduction](#introduction)
- [Writing Seeders](#writing-seeders)
    - [Using Model Factories](#using-model-factories)
    - [Calling Additional Seeders](#calling-additional-seeders)
    - [Muting Model Events](#muting-model-events)
- [Running Seeders](#running-seeders)
- [Seeding in Tests](#seeding-in-tests)

<a name="introduction"></a>
## Introduction

Seeders fill your database with data, for development and tests. The
starter's are in `database/seeders`, listed in the order `db:seed` runs
them.

<a name="writing-seeders"></a>
## Writing Seeders

A seeder is a named function of a context:

```v
module seeders

import context
import laravel
import laravel.db

pub const all = [
	laravel.Seeder{
		name: 'users'
		run:  users
	},
]

fn users(ctx context.Context) ! {
	db.table('users').insert(ctx, {
		'name':     'Taylor'
		'email':    'taylor@example.com'
		'password': hash.make(ctx, 'password')!
	})!
}
```

`db:seed` runs every seeder in one transaction, so a seeder that fails
leaves nothing behind.

<a name="using-model-factories"></a>
### Using Model Factories

Seeders usually make their data with [factories](factories.md):

```v
fn users(ctx context.Context) ! {
	factories.user().create_many(ctx, 10)!

	// The test user is made once, so you can run this seeder again.
	if db.table('users').where_eq('email', 'test@example.com').exists(ctx)! {
		return
	}
	factories.user().create_with(ctx, [fn (mut user models.User) {
		user.name = 'Test User'
		user.email = 'test@example.com'
	}])!
}
```

<a name="calling-additional-seeders"></a>
### Calling Additional Seeders

A seeder may run another by name; each runs once in a run, however many
call it:

```v
fn posts(ctx context.Context) ! {
	laravel.call_seeder(ctx, 'users')!
	factories.post().create_many(ctx, 50)!
}
```

<a name="muting-model-events"></a>
### Muting Model Events

Seeding a hundred users shouldn't send a hundred welcome emails.
`event.muted(ctx)` returns a context whose events reach no listener:

```v
factories.user().create_many(event.muted(ctx), 100)!
```

<a name="running-seeders"></a>
## Running Seeders

```sh
v run . db:seed
v run . db:seed users          # one seeder
v run . migrate:fresh --seed   # rebuild the database and seed it
v run . migrate --seeder=users
```

In production `db:seed` asks before it runs; `--force` runs without
asking. A package's seeders run first, and an application's seeder of the
same name takes a package's place.

<a name="seeding-in-tests"></a>
## Seeding in Tests

```v
client := tests.new(laraveltest.Setup{})
client.seed()          // every seeder
client.seed('users')   // some
```

`Setup.seed_once` seeds a server database's test copy once with the
seeders you name and keeps their rows, so every test starts with them.
See [Database Testing](database-testing.md).
