# Database: Pagination

- [Introduction](#introduction)
- [Basic Usage](#basic-usage)
    - [Paginating Query Builder Results](#paginating-query-builder-results)
    - [Paginating Models](#paginating-models)
    - [Cursor Pagination](#cursor-pagination)
    - [Manually Creating a Paginator](#manually-creating-a-paginator)
    - [Customizing Pagination URLs](#customizing-pagination-urls)
- [Converting Results to JSON](#converting-results-to-json)
- [Transforming Items](#transforming-items)
- [Paginator Methods](#paginator-methods)

<a name="introduction"></a>
## Introduction

Laravel for V's paginators are integrated with the query builder and
models, and write Laravel's JSON shape, so front ends written for Laravel
read them as they are.

<a name="basic-usage"></a>
## Basic Usage

<a name="paginating-query-builder-results"></a>
### Paginating Query Builder Results

`r.page(15)` reads the page number from the request's `page` query
parameter, with 15 items a page:

```v
pub fn index(mut r web.Request) web.Response {
	users := db.table('users').order_by('id').paginate[User](r, r.page(15)) or {
		return web.fail(err)
	}
	return web.json(users)
}
```

`paginate` counts the matching rows to know the last page.
`simple_paginate` doesn't, and only knows whether there is a next page,
which is cheaper on a large table.

<a name="paginating-models"></a>
### Paginating Models

```v
posts := model.query[models.Post]().where_eq('published', true).latest('id').paginate(r,
	r.page(15)) or { return web.fail(err) }
```

<a name="cursor-pagination"></a>
### Cursor Pagination

A cursor paginator reads the next page by where the last one ended, so it
stays fast deep into a large table and never skips or repeats a row when
rows are added. The query must be ordered by unique columns:

```v
feed := db.table('posts').order_by_desc('id').cursor_paginate[Post](r, r.page(15)) or {
	return web.fail(err)
}
```

`r.page` reads the cursor from the `cursor` query parameter. A cursor
paginator has no page numbers, only next and previous links.

<a name="manually-creating-a-paginator"></a>
### Manually Creating a Paginator

```v
page := pagination.new(items, total, r.page(15))
simple := pagination.simple(items, r.page(15))
```

<a name="customizing-pagination-urls"></a>
### Customizing Pagination URLs

A page's links carry the page alone, unless you keep the request's query
string or add to it:

```v
users.with_query_string()             // keep ?sort=new on every link
users.appends({
	'sort': ['votes']
})
users.with_path('/admin/users')
users.on_each_side(1)                 // page links beside the current one
```

`r.page_named('users_page', 15)` reads a page under another name, for two
paginators on one page.

<a name="converting-results-to-json"></a>
## Converting Results to JSON

A paginator written as JSON has Laravel's shape:

```json
{
   "current_page": 1,
   "data": [{"id": 1}, {"id": 2}],
   "first_page_url": "http://example.com/users?page=1",
   "from": 1,
   "last_page": 4,
   "last_page_url": "http://example.com/users?page=4",
   "links": [{"url": null, "label": "&laquo; Previous", "page": null, "active": false}],
   "next_page_url": "http://example.com/users?page=2",
   "path": "http://example.com/users",
   "per_page": 15,
   "prev_page_url": null,
   "to": 15,
   "total": 50
}
```

<a name="transforming-items"></a>
## Transforming Items

`pagination.transform` changes each item, keeping the page:

```v
summaries := pagination.transform(users, fn (u User) UserSummary {
	return UserSummary{
		name: u.name
	}
})
```

`transform_simple` and `transform_cursor` do the same for the other
paginators.

<a name="paginator-methods"></a>
## Paginator Methods

| Method | Description |
| --- | --- |
| `items()` | The items of the current page |
| `current_page()` | The current page number |
| `last_page()` | The last page number (not on simple paginators) |
| `per_page()` | Items per page |
| `total()` | The number of matching items (not on simple paginators) |
| `has_more_pages()` | Whether there are more pages |
| `url(page)` | The URL of a page |
| `previous_page_url()`, `next_page_url()` | The neighbouring pages' URLs |
| `links()` | The page links |
| `next_cursor()`, `previous_cursor()`, `on_first_page()` | Cursor paginators |

[`head.paginated(page)`](views.md#page-metadata) adds a page's canonical,
`prev` and `next` links to its `<head>`, and Inertia's `scroll` prop
streams pages for infinite scrolling.
