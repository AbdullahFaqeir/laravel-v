# Database: Query Builder

- [Introduction](#introduction)
- [Running Database Queries](#running-database-queries)
    - [Chunking Results](#chunking-results)
    - [Aggregates](#aggregates)
- [Select Statements](#select-statements)
- [Joins](#joins)
- [Unions](#unions)
- [Basic Where Clauses](#basic-where-clauses)
    - [Where Clauses](#where-clauses)
    - [Or Where Clauses](#or-where-clauses)
    - [JSON Where Clauses](#json-where-clauses)
    - [Additional Where Clauses](#additional-where-clauses)
    - [Logical Grouping](#logical-grouping)
- [Advanced Where Clauses](#advanced-where-clauses)
    - [Subqueries](#subqueries)
    - [Full Text and Vector Search](#full-text-and-vector-search)
- [Ordering, Grouping, Limit and Offset](#ordering-grouping-limit-and-offset)
- [Conditional Clauses](#conditional-clauses)
- [Insert Statements](#insert-statements)
    - [Upserts](#upserts)
- [Update Statements](#update-statements)
- [Delete Statements](#delete-statements)
- [Pessimistic Locking](#pessimistic-locking)
- [Debugging](#debugging)

<a name="introduction"></a>
## Introduction

The query builder provides a convenient, fluent interface to creating and
running database queries. It works on every supported database, and binds
every value, so it is safe from SQL injection. Queries are values: each
clause returns a new query, so a query can be kept and extended.

<a name="running-database-queries"></a>
## Running Database Queries

`db.table` begins a query. `get` runs it, scanning each row into the type
you name:

```v
struct User {
	id    i64
	name  string
	email string
	votes i64
}

users := db.table('users').get[User](r)!
for user in users {
	println(user.name)
}

user := db.table('users').where_eq('name', 'John').first[User](r)!
found := db.table('users').find[User](r, 3)!
email := db.table('users').where_eq('name', 'John').value[string](r, 'email')!
titles := db.table('posts').pluck[string](r, 'title')!
```

`first` and `find` fail with a not-found error, which `web.fail`
answers with a 404; `sole` fails when more than one row matches.

<a name="chunking-results"></a>
### Chunking Results

Read a large table a page at a time with `chunk_by_id`:

```v
mut pages := db.table('users').chunk_by_id[User](r, 100, 'id')
for {
	users := pages.next()!
	if users.len == 0 {
		break
	}
	for user in users {
		// ...
	}
}
```

`lazy_by_id` reads a row at a time, paging underneath, and `cursor`
streams rows from a single query.

<a name="aggregates"></a>
### Aggregates

```v
count := db.table('users').count(r)!
price := db.table('orders').max[f64](r, 'price')!
total := db.table('orders').where_eq('finalized', true).sum[i64](r, 'total')!
exists := db.table('orders').where_eq('finalized', true).exists(r)!
```

`avg`, `min`, `count_distinct` and `doesnt_exist` work the same way.

<a name="select-statements"></a>
## Select Statements

```v
users := db.table('users').select('name', 'email').get[Contact](r)!
emails := db.table('users').distinct().select('email').get[Email](r)!
totals := db.table('orders').select_raw('count(*) as order_count, status').group_by('status').get[StatusCount](r)!
```

`reselect` replaces the columns, and `select_sub` selects a subquery.

<a name="joins"></a>
## Joins

```v
rows := db.table('users').join('contacts', 'users.id', '=', 'contacts.user_id').join('orders',
	'users.id', '=', 'orders.user_id').select('users.*', 'contacts.phone', 'orders.price').get[Row](r)!
```

`left_join`, `right_join` and `cross_join` work the same way.
`join_on` takes a function for joins with several conditions, and
`join_sub` joins a subquery.

<a name="unions"></a>
## Unions

```v
first := db.table('users').where_null('first_name')
users := db.table('users').where_null('last_name').union(first).get[User](r)!
```

<a name="basic-where-clauses"></a>
## Basic Where Clauses

<a name="where-clauses"></a>
### Where Clauses

```v
db.table('users').where('votes', '=', 100).where('age', '>', 35)
db.table('users').where_eq('votes', 100)
db.table('users').where_gt('votes', 100)  // also where_ge, where_lt, where_le, where_ne
db.table('users').where_like('name', 'T%', false) // case-insensitive
```

<a name="or-where-clauses"></a>
### Or Where Clauses

```v
db.table('users').where_gt('votes', 100).or_where_eq('name', 'John')
```

<a name="json-where-clauses"></a>
### JSON Where Clauses

`->` reaches into a JSON column, in conditions, selects, orders and
updates:

```v
db.table('users').where_eq('preferences->dining->meal', 'salad')
db.table('users').where_json_contains('options->languages', db.json(['en', 'de']))
db.table('users').where_json_length('options->languages', '>', 1)
```

<a name="additional-where-clauses"></a>
### Additional Where Clauses

```v
db.table('users').where_between('votes', 1, 100)
db.table('users').where_in('id', [1, 2, 3])
db.table('users').where_not_in('id', [1, 2, 3])
db.table('users').where_null('updated_at')
db.table('users').where_not_null('updated_at')
db.table('users').where_date('created_at', '=', '2026-12-31')
db.table('users').where_year('created_at', '=', 2026)
db.table('users').where_column('updated_at', '>', 'created_at')
db.table('posts').where_past('published_at') // by the application's clock
db.table('posts').where_today('published_at')
```

<a name="logical-grouping"></a>
### Logical Grouping

```v
db.table('users').where_eq('name', 'John').where_group(fn (q db.Query) db.Query {
	return q.where_gt('votes', 100).or_where_eq('title', 'Admin')
})
// where name = 'John' and (votes > 100 or title = 'Admin')
```

<a name="advanced-where-clauses"></a>
## Advanced Where Clauses

<a name="subqueries"></a>
### Subqueries

```v
active := db.table('orders').select('user_id').where_eq('status', 'active')
users := db.table('users').where_in_sub('id', active).get[User](r)!

has_orders := db.table('orders').where_column('orders.user_id', '=', 'users.id')
buyers := db.table('users').where_exists(has_orders).get[User](r)!
```

`where_sub` compares with a subquery's value, and `db.table_sub` selects
from one.

<a name="full-text-and-vector-search"></a>
### Full Text and Vector Search

```v
search := db.FullText{
	columns: ['title', 'body']
	terms:   'web developer'
}
db.table('posts').where_full_text(search).order_by_relevance(search)
db.table('documents').where_vector_similar_to('embedding', embedding, 0.4)
```

Full text search uses each database's own; vectors need pgvector on
PostgreSQL, or MariaDB 11.7.

<a name="ordering-grouping-limit-and-offset"></a>
## Ordering, Grouping, Limit and Offset

```v
db.table('users').order_by('name')
db.table('users').order_by_desc('created_at')
db.table('users').latest('created_at')  // oldest() too
db.table('users').in_random_order()
db.table('users').group_by('account_id', 'status').having('account_id', '>', 100)
db.table('users').offset(10).limit(5)
db.table('users').for_page(2, 15)
```

`limit_per` applies the limit to each group of rows, such as each user's
three latest posts:

```v
db.table('posts').order_by_desc('created_at').limit(3).limit_per('user_id')
```

<a name="conditional-clauses"></a>
## Conditional Clauses

```v
role := r.query_value('role')
users := db.table('users').when(role != '', fn [role] (q db.Query) db.Query {
	return q.where_eq('role_id', role)
}).get[User](r)!
```

<a name="insert-statements"></a>
## Insert Statements

```v
db.table('users').insert(r, {
	'email': 'kayla@example.com'
	'votes': 0
})!

db.table('users').insert_many(r, [
	db.row({
		'email': 'picard@example.com'
	}),
	db.row({
		'email': 'janeway@example.com'
	}),
])!

id := db.table('users').insert_get_id(r, {
	'email': 'john@example.com'
})!
```

`insert_or_ignore` skips rows that would break a unique index, and
`insert_returning` reads back the inserted row.

<a name="upserts"></a>
### Upserts

```v
db.table('flights').upsert(r, [
	db.row({
		'departure':   'Oakland'
		'destination': 'San Diego'
		'price':       99
	}),
], ['departure', 'destination'], ['price'])!
```

<a name="update-statements"></a>
## Update Statements

```v
affected := db.table('users').where_eq('id', 1).update(r, {
	'votes': 1
})!

db.table('users').update_or_insert(r, {
	'email': 'john@example.com'
}, {
	'votes': 2
})!

db.table('users').increment(r, 'votes', 1)!
db.table('users').decrement(r, 'votes', 5)!
```

<a name="delete-statements"></a>
## Delete Statements

```v
deleted := db.table('users').where_gt('votes', 100).delete(r)!
db.table('users').truncate(r)!
```

<a name="pessimistic-locking"></a>
## Pessimistic Locking

Inside a transaction:

```v
db.table('users').where_gt('votes', 100).lock_for_update().get[User](ctx)!
db.table('users').where_gt('votes', 100).shared_lock().get[User](ctx)!
db.table('jobs').lock_for_update().skip_locked().limit(1).get[Job](ctx)!
```

<a name="debugging"></a>
## Debugging

`to_sql` returns a query's SQL and bindings for a dialect without
running it:

```v
dialect := db.dialect_of(r)!
sql, bindings := db.table('users').where_eq('votes', 100).to_sql(dialect)!
```
