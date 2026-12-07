# Database: Getting Started

- [Introduction](#introduction)
    - [Configuration](#configuration)
    - [Read and Write Connections](#read-and-write-connections)
- [Running SQL Queries](#running-sql-queries)
    - [Using Multiple Database Connections](#using-multiple-database-connections)
    - [Streaming Results](#streaming-results)
    - [Listening for Query Events](#listening-for-query-events)
- [Database Transactions](#database-transactions)
- [Errors](#errors)
- [Inspecting Your Databases](#inspecting-your-databases)

<a name="introduction"></a>
## Introduction

Laravel for V interacts with SQLite, PostgreSQL, MySQL and MariaDB using
raw SQL, the [query builder](queries.md) and [models](models.md). Values
are always bound, never written into the SQL; times are stored and read in
UTC; and a failure has the same kind on every database.

<a name="configuration"></a>
### Configuration

An application lists the drivers it compiles in, and `DATABASE_URL`
picks one by its scheme:

```v
import laravel.db.sqlite
import laravel.db.postgres

laravel.Options{
	drivers: [sqlite.driver, postgres.driver]
}
```

```ini
DATABASE_URL=sqlite:storage/database.sqlite
DATABASE_URL=sqlite::memory:
DATABASE_URL=postgres://user:secret@127.0.0.1:5432/app
DATABASE_URL=mysql://user:secret@127.0.0.1:3306/app
DATABASE_URL=mariadb://user:secret@127.0.0.1:3306/app
```

| Variable | Default | What it sets |
| --- | --- | --- |
| `DB_MAX_CONNECTIONS` | `10` | Connections in the pool |
| `DB_TIME_PRECISION` | `6` | Digits of a second kept in times, 0 to 6 |
| `DB_CONNECTION` | | A named connection to use by default |

The pool opens connections on first use, checks an idle one before
reusing it, closes one that sat for five minutes, and drops one that
broke.

<a name="read-and-write-connections"></a>
### Read and Write Connections

`DB_READ_HOSTS` lists read replicas, and `DB_WRITE_URL` names a separate
writer. A select outside a transaction runs on a replica; writes,
transactions, locking reads and the schema builder run on the writer.
After a request or a command writes, its reads go to the writer too
(`DB_STICKY=false` turns that off), so it reads its own writes.

```v
user := db.table('users').where_eq('id', 1).first[User](db.writer(r))! // this query from the writer
db.read_from_writer(r) // every query for the rest of the request
```

<a name="running-sql-queries"></a>
## Running SQL Queries

```v
struct User {
	id    i64
	name  string
	email string
}

users := db.select[User](r, 'select * from users where active = ?', true)!
user := db.select_one[User](r, 'select * from users where id = ?', 1)!

affected := db.exec(r, 'update users set votes = 100 where name = ?', 'Anita')!
db.exec(r, 'insert into users (id, name) values (?, ?)', 1, 'Marc')!
db.unprepared(r, 'drop table if exists sessions')!
```

Placeholders are `?` on every database. Rows scan into a struct's fields
by column name; `@[laravel.db.Column(name: 'full_name')]` names another
column, `@[laravel.db.Skip]` skips a field, and a field without a column
is an error, so a typo can't go unnoticed. `db.in_list(ids)` expands into
a list:

```v
users := db.select[User](r, 'select * from users where id in ?', db.in_list([1, 2, 3]))!
```

<a name="using-multiple-database-connections"></a>
### Using Multiple Database Connections

Add named connections in `configure`:

```v
configure: fn (mut cfg config.Config, mut env config.Env) {
	cfg.database.connections['reporting'] = config.Connection{
		url: env.string('REPORTING_DATABASE_URL', '')
	}
}
```

and reach one through a context:

```v
reporting := db.connection(r, 'reporting')
totals := db.select[Total](reporting, 'select * from daily_totals')!
```

<a name="streaming-results"></a>
### Streaming Results

`db.stream` and `cursor` read a row at a time from the driver, for
results too large for memory:

```v
mut rows := db.cursor[User](r, 'select * from users')!
for rows.next()! {
	process(rows.row)
}
```

A context that is canceled or past its deadline interrupts the statement
on the server, so a visitor who leaves stops their query.

<a name="listening-for-query-events"></a>
### Listening for Query Events

`query_listener` runs after every statement that succeeds, on every
connection, such as to log slow queries:

```v
laravel.Options{
	query_listener: fn (ctx context.Context, q db.ExecutedQuery) {
		if q.duration > time.second {
			log.from(ctx).warn(ctx, 'Slow query.', log.attr('sql', q.statement))
		}
	}
}
```

`LOG_LEVEL=info,db=debug` logs every statement with its SQL and duration.

<a name="database-transactions"></a>
## Database Transactions

```v
db.transaction(r, fn (ctx context.Context) ! {
	db.exec(ctx, 'update users set votes = votes + 1')!
	db.exec(ctx, 'delete from posts')!
})!
```

A function that returns an error rolls the transaction back; otherwise
it commits. Work inside it uses its context, which carries the
transaction, so the queries, model writes, jobs and events of every
function it calls join it. A nested transaction is a savepoint.

```v
order := db.transaction_value[Order](r, fn (ctx context.Context) !Order {
	return place_order(ctx)
})!

// Retry on a deadlock.
db.transaction_with_attempts(r, 5, fn (ctx context.Context) ! {
	// ...
})!
```

`db.after_commit(ctx, work)` runs work once the outermost transaction
commits, and `db.outside(ctx)` leaves it. Queued jobs, events and
broadcasts dispatched inside a transaction wait for its commit.

<a name="errors"></a>
## Errors

`db.failure_of(err)` names a failure the same way on every database:

```v
model.create(r, mut user) or {
	if db.failure_of(err) == .unique_violation {
		return web.invalid('email', 'That email is taken.')
	}
	return web.fail(err)
}
```

`db.is_not_found(err)` reports a missing row, which `web.fail` answers
with a 404.

<a name="inspecting-your-databases"></a>
## Inspecting Your Databases

```sh
v run . migrate:status
v run . db:wipe                # drop every table
```

`schema.tables`, `schema.columns`, `schema.indexes`, `schema.foreign_keys`
and `schema.has_table` read a database's structure; see
[Migrations](migrations.md).
