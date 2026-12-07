# Inertia

- [Introduction](#introduction)
- [Server-Side Setup](#server-side-setup)
    - [The Root View](#the-root-view)
    - [The Middleware](#the-middleware)
- [Pages](#pages)
    - [Typed Pages](#typed-pages)
- [Props](#props)
    - [Mixed Prop Types](#mixed-prop-types)
    - [Shared Data](#shared-data)
    - [Lazy and Optional Props](#lazy-and-optional-props)
    - [Deferred Props](#deferred-props)
    - [Merging Props](#merging-props)
    - [Once Props](#once-props)
    - [Infinite Scrolling](#infinite-scrolling)
    - [Live Props](#live-props)
- [Validation and Flash Data](#validation-and-flash-data)
- [Redirects and External Visits](#redirects-and-external-visits)
- [History Encryption](#history-encryption)
- [Server-Side Rendering](#server-side-rendering)
- [Testing](#testing)

<a name="introduction"></a>
## Introduction

[Inertia](https://inertiajs.com) lets you build a single-page React, Vue
or Svelte front end with classic server-side routing and handlers.
`laravel.inertia` is the server side of Inertia v3, ported from the Go
port's. The starter is an Inertia and React application.

<a name="server-side-setup"></a>
## Server-Side Setup

<a name="the-root-view"></a>
### The Root View

The first visit loads the root view, `resources/views/app.html`, a Jinja
view that holds the page object and mounts the app:

```html
<!DOCTYPE html>
<html lang="en">
    <head>
        <meta charset="utf-8">
        {{ vite_react_refresh() }}
        {{ vite("resources/js/app.tsx", "resources/js/pages/" ~ page.component ~ ".tsx") }}
        {{ inertia_head }}
    </head>
    <body>
        {{ inertia }}
    </body>
</html>
```

It receives `page` (its `component`, `props`, `url` and `version`),
`inertia` (the element the app mounts in), `inertia_head` and `ssr`, and
the view data handlers give it.

<a name="the-middleware"></a>
### The Middleware

Add `inertia.Middleware` to the web group:

```v
middleware: fn (mut m laravel.Middleware, _ &config.Config) {
	m.web << inertia.Middleware{
		share:      shared_props
		error_page: 'Error'
	}
}
```

It versions your assets from Vite's manifest, so a client with old assets
reloads, shares props with every page, and passes validation errors on.
`root_view`, `root_id`, `encrypt_history`, `all_errors` and `version`
change the defaults.

<a name="pages"></a>
## Pages

```v
pub fn show(mut r web.Request) web.Response {
	user := model.from_route[models.User](r, 'user') or { return web.fail(err) }
	return inertia.render('Users/Show', {
		'user': inertia.value(user)
	})
}
```

The component is a file of `resources/js/pages`, such as
`Users/Show.tsx`. A page with no props needs no handler:
`route.inertia('/about', 'About')`.

<a name="typed-pages"></a>
### Typed Pages

A struct with a `component` method is a page whose fields are its props:

```v
struct ShowPost {
	post models.Post
}

fn (ShowPost) component() string {
	return 'Posts/Show'
}

return inertia.render_page(ShowPost{
	post: post
})
```

<a name="props"></a>
## Props

<a name="mixed-prop-types"></a>
### Mixed Prop Types

A prop is an `inertia.Value`: a string, number, bool or list, nested
`inertia.Props`, a function, or any other value through `inertia.value`.
`inertia.props` gives a map literal of mixed types its type:

```v
return inertia.render('Dashboard', inertia.props({
	'name':  inertia.Value('Taylor')
	'count': inertia.Value(3)
	'team':  inertia.value(team)
}))
```

<a name="shared-data"></a>
### Shared Data

The middleware's `share` function gives every page props, such as the
logged-in user; the starter's is in `bootstrap/app.v`. `inertia.share`
adds one from a handler or a route group's middleware.

<a name="lazy-and-optional-props"></a>
### Lazy and Optional Props

```v
return inertia.render('Users/Index', inertia.props({
	'users':   inertia.lazy(fn (ctx context.Context) ![]models.User {
		return model.query[models.User]().get(ctx)
	})
	'filters': inertia.optional(fn (ctx context.Context) !Filters {
		return load_filters(ctx)
	})
	'flash':   inertia.always(inertia.Value('saved'))
}))
```

A lazy prop runs only when the page needs it. An optional prop is left
out of a full visit and runs when a partial reload asks for it; `always`
is included even when a partial reload doesn't ask.

<a name="deferred-props"></a>
### Deferred Props

A deferred prop is fetched by the client in a request of its own right
after the page loads; props in one group come together:

```v
'stats': inertia.deferred(load_stats, 'reports')
```

`.rescue()` lets the page render when the prop fails.

<a name="merging-props"></a>
### Merging Props

`merge` appends a partial reload's items to the client's list, and
`deep_merge` merges at every depth; `prepend`, `append_at`, `prepend_at`
and `match_on` refine it.

<a name="once-props"></a>
### Once Props

`once` props are kept by the client after their first load, until they
expire (`for_duration`, `until`) or a page asks for them `fresh`.

<a name="infinite-scrolling"></a>
### Infinite Scrolling

```v
posts := model.query[models.Post]().latest('id').paginate(r, r.page(20)) or { return web.fail(err) }
return inertia.render('Posts/Index', {
	'posts': inertia.Value(inertia.scroll(inertia.value(posts)))
})
```

<a name="live-props"></a>
### Live Props

`inertia.live(value, events...)` tells the client to reload a prop when
one of the broadcast events arrives; see [Broadcasting](broadcasting.md).

<a name="validation-and-flash-data"></a>
## Validation and Flash Data

A form that fails validation goes back to the page with its errors in the
`errors` prop, by field, and in named bags. `inertia.flash` keeps a value
for the next page's `flash`:

```v
inertia.flash(mut r, 'message', 'Post created.')
return web.redirect('/posts')
```

<a name="redirects-and-external-visits"></a>
## Redirects and External Visits

Redirects work as usual. `inertia.location(url)` sends the browser on a
full visit, such as to a payment provider.

<a name="history-encryption"></a>
## History Encryption

`inertia.encrypt_history(r)` encrypts a page's state in the browser's
history, and `inertia.clear_history(mut r)` drops it, as after logging
out.

<a name="server-side-rendering"></a>
## Server-Side Rendering

With `INERTIA_SSR=true`, the first visit is rendered by Inertia's SSR
server at `INERTIA_SSR_URL` (`http://127.0.0.1:13714`):

```sh
npm run build:ssr
npm run ssr
```

`inertia.without_ssr(r)` renders a page in the browser only.

<a name="testing"></a>
## Testing

```v
client.get('/login').assert_ok().assert_inertia('auth/Login').assert_prop('canResetPassword',
	true)
```

See [HTTP Tests](http-tests.md#testing-inertia-pages).
