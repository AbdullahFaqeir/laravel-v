# Search

- [Introduction](#introduction)
- [Configuration](#configuration)
    - [Engines](#engines)
- [Making Models Searchable](#making-models-searchable)
    - [Configuring the Index](#configuring-the-index)
    - [Configuring Searchable Data](#configuring-searchable-data)
- [Indexing](#indexing)
    - [Batch Import](#batch-import)
    - [Keeping the Index in Sync](#keeping-the-index-in-sync)
- [Searching](#searching)
    - [Where Clauses](#where-clauses)
    - [Pagination](#pagination)
    - [Semantic and Hybrid Search](#semantic-and-hybrid-search)
- [Custom Engines](#custom-engines)

<a name="introduction"></a>
## Introduction

`laravel.search` adds full-text search to your models, in the shape of
Laravel Scout. Out of the box it searches your own database; it also
keeps indexes on Meilisearch, Typesense and Turbopuffer in sync with your
models as they change.

<a name="configuration"></a>
## Configuration

| Variable | What it sets |
| --- | --- |
| `SEARCH_ENGINE` | `database` (the default), `meilisearch`, `typesense`, `turbopuffer`, `discard` |
| `SEARCH_PREFIX` | A prefix for every index's name |
| `SEARCH_QUEUE` | Sync indexes through queued jobs instead of after each write |
| `MEILISEARCH_HOST`, `MEILISEARCH_KEY` | Meilisearch |
| `TYPESENSE_HOST`, `TYPESENSE_PORT`, `TYPESENSE_PROTOCOL`, `TYPESENSE_API_KEY` | Typesense |
| `TURBOPUFFER_API_KEY`, `TURBOPUFFER_REGION` | Turbopuffer |

<a name="engines"></a>
### Engines

The `database` engine runs a search as a query of the model's table: a
`like` match, full-text matches ranked by relevance on PostgreSQL, MySQL
and MariaDB, and semantic and hybrid searches through pgvector or
MariaDB's vectors. The other engines keep an index of their own.

<a name="making-models-searchable"></a>
## Making Models Searchable

Mark the fields an index holds with the `Field` attribute, and list the
model in the `searchable` option:

```v
pub struct Post {
pub mut:
	id         i64
	user_id    i64       @[laravel.search.Field('filterable')]
	title      string    @[laravel.search.Field('text,weight=3')]
	body       string    @[laravel.search.Field('fulltext')]
	published  bool      @[laravel.search.Field('filterable')]
	created_at time.Time @[laravel.search.Field('filterable,sortable')]
	updated_at time.Time
}
```

```v
laravel.Options{
	searchable: [search.searchable[models.Post]()]
}
```

The options are `text`, `prefix`, `fulltext`, `weight=N`, `filterable`
and `sortable`. A mistake in one, or a filter on a field that isn't
marked, is named when the application starts or the search runs.

<a name="configuring-the-index"></a>
### Configuring the Index

A `search_index` method names the index, and `search_indexed` keeps some
rows out of it:

```v
pub fn (p Post) search_index() string {
	return 'posts_index'
}

pub fn (p Post) search_indexed() bool {
	return p.published
}
```

<a name="configuring-searchable-data"></a>
### Configuring Searchable Data

A `search_document` method makes the document the index holds, listed
with `search.searchable_document[Post, PostDocument]()`.
`search_embedding_input` and `search_embedding_dimensions` embed a
model's text for semantic search, with the `search_embedder` option.

<a name="indexing"></a>
## Indexing

<a name="batch-import"></a>
### Batch Import

```sh
v run . search:import "models.Post"
v run . search:import "models.Post" --fresh
v run . search:flush "models.Post"
```

`search:index` and `search:delete-index` create and delete indexes.

<a name="keeping-the-index-in-sync"></a>
### Keeping the Index in Sync

Engines that keep an index are synced after each model write commits,
under the row's cache lock, or with `SEARCH_QUEUE` through debounced
`laravel.search.sync` jobs. `search.muted(ctx)` skips that, and
`search.sync` and `search.sync_query` sync rows by hand.

<a name="searching"></a>
## Searching

```v
posts := search.query[models.Post]('star trek').get(r)!
first := search.query[models.Post]('star trek').first(r)!
ids := search.query[models.Post]('star trek').keys(r)!
```

<a name="where-clauses"></a>
### Where Clauses

```v
posts := search.query[models.Post](r.query_value('q')).where_eq('published', true).where_in('user_id',
	[db.Value(1), 2]).latest('created_at').limit(20).get(r)!
```

<a name="pagination"></a>
### Pagination

```v
posts := search.query[models.Post](r.query_value('q')).paginate(r, r.page(15))!
```

<a name="semantic-and-hybrid-search"></a>
### Semantic and Hybrid Search

```v
similar := search.query[models.Post]('space exploration').semantic().min_similarity(0.5).get(r)!
mixed := search.query[models.Post]('space exploration').hybrid().weights(0.3, 0.7).get(r)!
```

Hybrid results are fused by reciprocal rank.

<a name="custom-engines"></a>
## Custom Engines

Register an engine of your own by name in `search_engines`, or a
package's with `app.search_engine`, and select it with `SEARCH_ENGINE`.
