# Models

- [Introduction](#introduction)
- [Defining Models](#defining-models)
    - [Table Names](#table-names)
    - [Primary Keys](#primary-keys)
    - [UUID and ULID Keys](#uuid-and-ulid-keys)
    - [Timestamps](#timestamps)
    - [Default Attribute Values](#default-attribute-values)
    - [Column Names and JSON Columns](#column-names-and-json-columns)
- [Retrieving Models](#retrieving-models)
    - [Building Queries](#building-queries)
    - [Chunking Results](#chunking-results)
    - [Retrieving Single Models](#retrieving-single-models)
    - [Retrieving Aggregates](#retrieving-aggregates)
- [Inserting and Updating Models](#inserting-and-updating-models)
    - [Inserts](#inserts)
    - [Updates](#updates)
    - [Upserts](#upserts)
- [Deleting Models](#deleting-models)
- [Replicating Models](#replicating-models)
- [Query Scopes](#query-scopes)
- [Route Model Binding](#route-model-binding)
- [Hooks](#hooks)
- [Events](#events)
- [Encrypted Columns](#encrypted-columns)
- [Serialization](#serialization)

<a name="introduction"></a>
## Introduction

Laravel for V includes an object-relational mapper modeled on Eloquent.
A model is a plain struct with an `id` field and a field for each column;
it needs no base struct. Each table has a model that you use to query and
write its rows, and [relationships](relationships.md) between them.

<a name="defining-models"></a>
## Defining Models

The starter's models live in `models/`:

```v
module models

import time

pub struct Post {
pub mut:
	id         i64
	user_id    i64
	title      string
	slug       string
	body       ?string
	votes      i64
	status     string @[laravel.db.Default]
	created_at time.Time
	updated_at ?time.Time
}
```

An option field holds a column that may be `NULL`.

<a name="table-names"></a>
### Table Names

A model's table is its name in snake case, made plural: `BlogPost` is
`blog_posts`. A `table_name` method names another:

```v
pub fn (p Post) table_name() string {
	return 'articles'
}
```

<a name="primary-keys"></a>
### Primary Keys

The primary key is the `id` field, which the database assigns.

<a name="uuid-and-ulid-keys"></a>
### UUID and ULID Keys

A string `id` marked `@[laravel.db.Uuid]` gets a version 7 UUID on
insert, and one marked `@[laravel.db.Ulid]` a ULID:

```v
pub struct Article {
pub mut:
	id    string @[laravel.db.Uuid]
	title string
}
```

<a name="timestamps"></a>
### Timestamps

Fields named `created_at` and `updated_at` are set when a model is created
and updated.

<a name="default-attribute-values"></a>
### Default Attribute Values

A field marked `@[laravel.db.Default]` is left out of an insert while it
is zero, so the database's default applies, and is read back.

<a name="column-names-and-json-columns"></a>
### Column Names and JSON Columns

```v
pub struct Profile {
pub mut:
	id       i64
	name     string            @[laravel.db.Column(name: 'display_name')]
	settings map[string]string @[laravel.db.JsonColumn]
	cache    string            @[laravel.db.Skip]
}
```

`@[laravel.db.JsonColumn]` keeps a list, a map or a struct in a JSON
column, and `@[laravel.db.Skip]` keeps a field out of the database.

<a name="retrieving-models"></a>
## Retrieving Models

`model.query[T]()` begins a query of a model, with every clause of the
[query builder](queries.md):

```v
posts := model.query[models.Post]().where_gt('votes', 100).latest('id').limit(10).get(r)!
for post in posts {
	println(post.title)
}
```

Each clause checks the column it names against the model's fields and
qualifies it with the table, so a misspelt column fails with the list of
the model's columns.

<a name="building-queries"></a>
### Building Queries

Where the query builder takes any number of arguments, a model query
takes a list:

```v
model.query[models.Post]().group_by(['status'])
model.query[models.Post]().in_order_of('status', ['draft', 'published'])
model.query[models.Post]().where_raw('votes > ?', [100])
```

<a name="chunking-results"></a>
### Chunking Results

```v
mut pages := model.query[models.Post]().chunk_by_id(ctx, 200)
for {
	posts := pages.next()!
	if posts.len == 0 {
		break
	}
	// ...
}
```

<a name="retrieving-single-models"></a>
### Retrieving Single Models

```v
post := model.find[models.Post](r, 1)!
post2 := model.query[models.Post]().where_eq('slug', 'hello').first(r)!
only := model.query[models.Post]().where_eq('slug', 'hello').sole(r)!
```

`find` reads a key from text as the type of the `id` field, and a key
that can't be one is not found. A model that isn't found is an error that
`web.fail` answers with a 404.

<a name="retrieving-aggregates"></a>
### Retrieving Aggregates

```v
count := model.query[models.Post]().where_eq('status', 'published').count(r)!
votes := model.query[models.Post]().column('votes').sum[i64](r)!
titles := model.query[models.Post]().column('title').pluck[string](r)!
```

`column` checks the column against the model, and has `sum`, `avg`,
`min`, `max`, `value` and `pluck`.

<a name="inserting-and-updating-models"></a>
## Inserting and Updating Models

<a name="inserts"></a>
### Inserts

```v
mut post := models.Post{
	title: 'My first post'
	slug:  'my-first-post'
}
model.create(r, mut post)!
println(post.id) // the new row's id
```

`create_many` inserts several, and `insert_many` inserts without reading
them back.

<a name="updates"></a>
### Updates

```v
model.update(r, mut post, {
	'title': 'A better title'
})!

post.votes = 10
model.save(r, mut post)!

model.increment(r, mut post, 'votes', 1)!
```

`update` writes only the columns whose value changes, and reads them back
into the model. `first_or_create` and `update_or_create` find a row by
some columns and create or change it.

<a name="upserts"></a>
### Upserts

```v
model.upsert(r, flights, ['departure', 'destination'], 'price')!
```

<a name="deleting-models"></a>
## Deleting Models

```v
model.delete(r, post)!
model.destroy[models.Post](r, 1, 2, 3)!
model.query[models.Post]().where_eq('status', 'spam').delete(r)!
```

<a name="replicating-models"></a>
## Replicating Models

```v
mut copy := model.replicate(post) // without its id and timestamps
copy.title = 'A copy'
model.create(r, mut copy)!
```

`refresh` reloads a model and the relationships it holds, and `fresh`
returns a new copy from the database.

<a name="query-scopes"></a>
## Query Scopes

A scope is a function that adds clauses to a query:

```v
fn popular(q model.Builder[models.Post]) model.Builder[models.Post] {
	return q.where_gt('votes', 100)
}

posts := model.query[models.Post]().scope(popular).get(r)!
```

<a name="route-model-binding"></a>
## Route Model Binding

```v
post := model.from_route[models.Post](r, 'post')!
comment := model.related[models.Comment, models.Post](post, 'comments').from_route(r, 'comment')!
```

`from_route` finds a model by the column a route names after a colon
(`/posts/{post:slug}`), or the column the model's `route_key_name` method
names, or its id. Text that can't be the column's type, or a key that
finds no row, answers 404. On a related query it keeps the query's
clauses, so a nested route finds only its parent's own child.
`from_route_by` names the column itself.

<a name="hooks"></a>
## Hooks

A model with a `creating`, `updating` or `deleting` method runs it in a
transaction with the write; an error stops the write:

```v
pub fn (mut a Article) creating(ctx context.Context) ! {
	a.slug = str.slug(a.title)
}

pub fn (a Article) updating(ctx context.Context, mut values db.Values) ! {
	if a.locked {
		return error('the article is locked')
	}
}

pub fn (a Article) deleting(ctx context.Context) ! {}
```

<a name="events"></a>
## Events

Writes dispatch `model.Created[T]`, `model.Updated[T]` (with the changed
columns, before and after) and `model.Deleted[T]`. See
[Events](events.md#model-events).

<a name="encrypted-columns"></a>
## Encrypted Columns

A `crypt.Encrypted[T]` field is stored encrypted with the application's
key. See [Encryption](encryption.md#encrypted-columns).

<a name="serialization"></a>
## Serialization

`web.json(model)` writes a model's fields, following `@[json: 'name']`.
A field marked `@[json: '-']`, such as a password, is left out, and so is
an option that is `none` and a relationship that isn't loaded:

```v
pub struct User {
pub mut:
	id       i64
	name     string
	password string @[json: '-']
}
```
