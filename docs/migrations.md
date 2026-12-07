# Database: Migrations

- [Introduction](#introduction)
- [Generating Migrations](#generating-migrations)
    - [Squashing Migrations](#squashing-migrations)
- [Migration Structure](#migration-structure)
- [Running Migrations](#running-migrations)
- [Tables](#tables)
    - [Creating Tables](#creating-tables)
    - [Updating Tables](#updating-tables)
    - [Renaming and Dropping Tables](#renaming-and-dropping-tables)
- [Columns](#columns)
    - [Available Column Types](#available-column-types)
    - [Column Modifiers](#column-modifiers)
    - [Modifying Columns](#modifying-columns)
    - [Renaming and Dropping Columns](#renaming-and-dropping-columns)
- [Indexes](#indexes)
    - [Foreign Key Constraints](#foreign-key-constraints)
- [Framework Tables](#framework-tables)

<a name="introduction"></a>
## Introduction

Migrations are like version control for your database, allowing your team
to define and share the application's database schema definition. The
schema builder writes the same SQL as the Go port's, character for
character, on SQLite, PostgreSQL, MySQL and MariaDB.

<a name="generating-migrations"></a>
## Generating Migrations

```sh
v run . make:migration create_flights_table
```

The new migration is placed in `database/migrations` with a timestamp in
its name, and added to the list in `database/migrations/migrations.v`,
which is how the application finds it.

<a name="squashing-migrations"></a>
### Squashing Migrations

`schema:dump` writes the database's schema and its migration records to
`database/schema/<connection>-schema.sql` with the database's own client
(`pg_dump`, `mysqldump` or `sqlite3`); `--prune` deletes the migrations it
squashed. `migrate` loads the dump into a database that has run no
migrations, then runs the ones made since. `database/schema/schema.v`
embeds the dumps in the binary, so a pruned application builds its
database without the files.

<a name="migration-structure"></a>
## Migration Structure

A migration is a function that receives a context, listed by name:

```v
module migrations

import context
import laravel.schema

fn create_flights_table(ctx context.Context) ! {
	schema.create(ctx, 'flights', fn (mut table schema.Blueprint) {
		table.id()
		table.string('name')
		table.string('airline')
		table.timestamps()
	})!
}
```

```v
pub const all = [
	db.Migration{
		name: '2026_12_08_120000_create_flights_table'
		run:  create_flights_table
	},
]
```

Migrations go forward only: each runs in a transaction with its record,
so one that fails leaves nothing behind (on MySQL and MariaDB, a
statement that changes a table commits by itself). To undo a change,
write a new migration.

<a name="running-migrations"></a>
## Running Migrations

```sh
v run . migrate
v run . migrate:status
v run . migrate --database=reporting
v run . migrate --seed
v run . migrate:fresh            # drop every table and migrate again
```

`migrate` holds a lock in the database, so two deployments at once don't
run a migration twice, and offers to create a database that doesn't
exist. In production it asks before it changes anything; `--force` runs
without asking.

<a name="tables"></a>
## Tables

<a name="creating-tables"></a>
### Creating Tables

```v
schema.create(ctx, 'users', fn (mut table schema.Blueprint) {
	table.id()
	table.string('name')
	table.string('email').unique()
	table.timestamps()
})!
```

`schema.has_table(ctx, 'users')!` and `schema.columns(ctx, 'users')!`
read a database's structure.

<a name="updating-tables"></a>
### Updating Tables

```v
schema.alter(ctx, 'users', fn (mut table schema.Blueprint) {
	table.integer('votes')
})!
```

SQLite can't make some changes to a table, so for those the table is made
again with its rows, indexes and triggers.

<a name="renaming-and-dropping-tables"></a>
### Renaming and Dropping Tables

```v
schema.rename(ctx, 'from', 'to')!
schema.drop(ctx, 'users')!
schema.drop_if_exists(ctx, 'users')!
```

<a name="columns"></a>
## Columns

<a name="available-column-types"></a>
### Available Column Types

| Kind | Methods |
| --- | --- |
| Keys | `id`, `increments`, `big_increments`, `foreign_id`, `foreign_uuid`, `foreign_ulid`, `uuid`, `ulid` |
| Integers | `tiny_integer`, `small_integer`, `medium_integer`, `integer`, `big_integer` |
| Numbers | `decimal(name, total, places)`, `double`, `float` |
| Text | `char`, `string`, `tiny_text`, `text`, `medium_text`, `long_text`, `enumeration`, `set` |
| Dates | `date`, `date_time`, `time`, `time_tz`, `timestamp`, `timestamps`, `soft_deletes`, `year` |
| Others | `boolean`, `binary`, `json`, `jsonb`, `ip_address`, `mac_address`, `geometry`, `geography`, `vector` |
| Helpers | `remember_token`, `morphs`, `nullable_morphs`, `uuid_morphs`, `ulid_morphs` |

<a name="column-modifiers"></a>
### Column Modifiers

```v
table.string('email').nullable()
table.integer('votes').default(0).unsigned()
table.timestamp('added_at').use_current()
table.string('name').comment('The display name').after('id')
table.decimal('total', 10, 2).virtual_as('price * quantity')
```

The modifiers are `nullable`, `default`, `unsigned`, `use_current`,
`use_current_on_update`, `comment`, `after`, `first`, `charset`,
`collation`, `auto_increment`, `starting_value`, `invisible`,
`virtual_as`, `stored_as`, and, on one column, `primary`, `unique`,
`index`, `full_text` and `spatial_index`.

<a name="modifying-columns"></a>
### Modifying Columns

`change()` modifies an existing column:

```v
schema.alter(ctx, 'users', fn (mut table schema.Blueprint) {
	table.string('name').nullable().change()
})!
```

<a name="renaming-and-dropping-columns"></a>
### Renaming and Dropping Columns

```v
schema.alter(ctx, 'users', fn (mut table schema.Blueprint) {
	table.rename_column('from', 'to')
	table.drop_column('votes', 'avatar')
})!
```

`drop_timestamps`, `drop_soft_deletes`, `drop_remember_token` and
`drop_morphs` drop the helpers' columns.

<a name="indexes"></a>
## Indexes

```v
table.string('email').unique()
table.index('account_id', 'created_at')
table.unique('email')
table.full_text('body')
table.vector_index('embedding')
table.primary('id', 'parent_id')
```

`drop_index`, `drop_unique`, `drop_primary`, `drop_full_text` and
`rename_index` change them.

<a name="foreign-key-constraints"></a>
### Foreign Key Constraints

```v
schema.create(ctx, 'posts', fn (mut table schema.Blueprint) {
	table.id()
	table.foreign_id('user_id').constrained().cascade_on_delete()
	table.foreign('author_id').references('users', 'id').null_on_delete()
})!
```

`constrained` guesses the table from the column's name. The actions are
`cascade_on_update`, `cascade_on_delete`, `restrict_on_update`,
`restrict_on_delete`, `null_on_update`, `null_on_delete` and the
`no_action` pair; `drop_foreign` and `drop_constrained_foreign_id` drop
them.

<a name="framework-tables"></a>
## Framework Tables

The framework's database stores make their tables with functions you call
in a migration:

| Function | Tables |
| --- | --- |
| `cache.create_tables(ctx)` | `cache`, `cache_locks` |
| `queue.create_tables(ctx)` | `jobs`, `failed_jobs`, `job_batches`, `job_batch_jobs` |
| `session.create_table(ctx, 'sessions')` | `sessions` |
| `feature.create_table(ctx)` | `features` |
| `workflow.create_tables(ctx)` | the workflow store's tables |
