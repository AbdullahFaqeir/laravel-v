# Database Testing

- [Introduction](#introduction)
    - [Resetting the Database After Each Test](#resetting-the-database-after-each-test)
- [Model Factories](#model-factories)
- [Running Seeders](#running-seeders)
- [Available Assertions](#available-assertions)
- [Testing on Server Databases](#testing-on-server-databases)

<a name="introduction"></a>
## Introduction

Laravel for V makes testing database-driven applications easier: each
test gets a database of its own, factories make the rows it needs, and
assertions check what it wrote.

<a name="resetting-the-database-after-each-test"></a>
### Resetting the Database After Each Test

With `refresh_database`, which the starter's `tests.new` sets, a test
never touches the database `DATABASE_URL` names. On SQLite each client
gets a database in memory, built by your migrations. On PostgreSQL, MySQL
and MariaDB each test program borrows a numbered copy beside yours, such
as `laravel_test_1`, creating it when it must and rebuilding it when your
source or schema dumps change. Each test runs in a transaction that is
never committed, so what it writes is gone when it ends.

<a name="model-factories"></a>
## Model Factories

```v
fn test_models_can_be_instantiated() {
	client := tests.new(laraveltest.Setup{})
	user := client.create(factories.user())
	posts := client.create_many(3, factories.post())

	client.acting_as(user).get('/posts').assert_see(posts[0].title)
}
```

See [Model Factories](factories.md).

<a name="running-seeders"></a>
## Running Seeders

```v
client.seed()
client.seed('users', 'posts')
```

`Setup.seed_once` seeds the test database once with the seeders you
name and keeps their rows, so every test starts with them; on SQLite they
run for each client.

<a name="available-assertions"></a>
## Available Assertions

```v
client.assert_database_has('users', {
	'email': 'sally@example.com'
})
client.assert_database_missing('users', {
	'email': 'sally@example.com'
})
client.assert_database_count('users', 5)
client.assert_database_empty('sessions')
client.assert_model_exists(user)
client.assert_model_missing(user)
```

<a name="testing-on-server-databases"></a>
## Testing on Server Databases

Set `DATABASE_URL` in `.env.testing` to run your tests on PostgreSQL,
MySQL or MariaDB. A client on a server database ends the clients made
before it, since V has no hook that runs when a test function returns;
pass `keep_clients: true` to use two at once.
