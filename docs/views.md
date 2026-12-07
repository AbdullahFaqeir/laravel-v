# Views

- [Introduction](#introduction)
- [Creating and Rendering Views](#creating-and-rendering-views)
    - [Nested View Directories](#nested-view-directories)
    - [Determining if a View Exists](#determining-if-a-view-exists)
    - [Rendering a View to a String](#rendering-a-view-to-a-string)
- [Passing Data to Views](#passing-data-to-views)
    - [Sharing Data With All Views](#sharing-data-with-all-views)
    - [Sharing Data From a Middleware](#sharing-data-from-a-middleware)
    - [Trusted Markup](#trusted-markup)
- [Embedding Views in the Binary](#embedding-views-in-the-binary)
- [View Helpers](#view-helpers)
    - [Forms, Errors and Old Input](#forms-errors-and-old-input)
    - [Fragments](#fragments)
- [Error Pages](#error-pages)
- [Page Metadata](#page-metadata)
- [Package Views](#package-views)

<a name="introduction"></a>
## Introduction

Of course, it's not practical to return entire HTML documents strings
directly from your routes and handlers. Views let you place all of your
HTML in separate files. They are [Jinja](templates.md) templates in
`resources/views`, rendered by a port of MiniJinja, the engine the Rust
port renders its views with.

A simple view looks something like this:

```html
<!-- resources/views/greeting.html -->
<html>
    <body>
        <h1>Hello, {{ name }}</h1>
    </body>
</html>
```

> [!NOTE]
> Writing your pages in React or Vue? [Inertia](inertia.md) renders
> JavaScript components from your handlers, with a Jinja root view.

<a name="creating-and-rendering-views"></a>
## Creating and Rendering Views

Place a file with the `.html` extension in `resources/views`, and return it
from a route or handler with `web.view`:

```v
struct Greeting {
	name string
}

route.get('/', fn (mut r web.Request) web.Response {
	return web.view('greeting', Greeting{
		name: 'James'
	})
})
```

The first argument is the view's name, and the second its data: a struct,
whose fields the view reads by name (following `@[json: 'name']`), or a
map. `web.nothing` is the data of a view that needs none.

<a name="nested-view-directories"></a>
### Nested View Directories

Views may be nested within subdirectories of `resources/views`. Dot
notation names them, in `web.view` and in a template's `extends`,
`include` and `import` alike: `resources/views/admin/profile.html` is
`admin.profile`.

<a name="determining-if-a-view-exists"></a>
### Determining if a View Exists

```v
if view.exists(r, 'admin.profile') {
	// ...
}
```

<a name="rendering-a-view-to-a-string"></a>
### Rendering a View to a String

```v
html := view.render(r, 'reports.monthly', report)!
```

With the request as the context, the helpers that read it (the session,
old input, errors) work as in a response.

<a name="passing-data-to-views"></a>
## Passing Data to Views

The data's fields, or the map's keys, are the view's variables. Models,
lists, maps, options and times all work: an option that is `none` reads as
`none`, and a time as a value the `date` filter formats.

```v
return web.view('users.index', UsersPage{
	title: 'Users'
	users: users
})
```

<a name="sharing-data-with-all-views"></a>
### Sharing Data With All Views

The `with_views` option configures the views. `share` gives every view a
value under a name; a view's own data takes its place where the names
match:

```v
laravel.Options{
	with_views: fn (mut v view.Config, _ &config.Config) {
		v.share('support', 'help@example.com')
	}
}
```

<a name="sharing-data-from-a-middleware"></a>
### Sharing Data From a Middleware

`view.share` gives every view one request renders a value, such as the
team the visitor works in:

```v
pub fn (m ShareTeam) handle(mut r web.Request, next web.Next) web.Response {
	view.share(mut r, 'team', current_team(r))
	return next(mut r)
}
```

<a name="trusted-markup"></a>
### Trusted Markup

Everything a view prints is escaped. Give a view markup to print as it is,
such as HTML rendered from trusted Markdown, with `with_html`:

```v
return web.view('posts.show', post).with_html('body', rendered_markdown)
```

<a name="embedding-views-in-the-binary"></a>
## Embedding Views in the Binary

The starter's `resources/resources.v` embeds the views in the binary, so
a deployed application needs no view files:

```v
module resources

pub const views = {
	'app.html':         $embed_file('views/app.html').to_string()
	'users/index.html': $embed_file('views/users/index.html').to_string()
}
```

`bootstrap/app.v` passes them in the `views` option. List each view there
when you add one. In debug mode views are read from disk when the
directory is there, so an edited view shows on the next request without a
rebuild.

<a name="view-helpers"></a>
## View Helpers

Views have the Rust port's helpers:

| Helper | What it does |
| --- | --- |
| `url('/path')` | An absolute URL for a path |
| `route('users.show', user)` | A named route's URL, filled by position, by name, or from a value's `id` |
| `vite('resources/js/app.ts')` | The tags for Vite's entry points; see [Frontend](frontend.md) |
| `vite_react_refresh()` | React's refresh preamble in development |
| `vendor_asset('inspire', 'inspire.css')` | A package's asset URL |
| `csrf_token()`, `csrf_field()` | The CSRF token, and its hidden field |
| `csp_nonce()` | The request's Content-Security-Policy nonce |
| `session('status')` | A session value, such as a flashed status |
| `old('email', user.email)` | What the visitor typed before a failed submission |
| `error('email')` | A field's first validation message |
| `head()` | The page's `<title>` and meta tags |
| `feature('new_api')` | A feature flag's value |
| `attributes(...)` | Attributes for components, merged with their defaults |
| `app_name`, `app_url` | The application's name and URL |

And the filters `date` (strftime formats in any IANA time zone),
`for_humans` ("3 minutes ago"), `compact_for_humans` ("3m ago") and `js` (a
value as a JavaScript expression that is safe in a `<script>` and in an
attribute), besides Jinja's own (see [Templates](templates.md)).

```html
<a href="{{ route('posts.show', post) }}">{{ post.title }}</a>
<time>{{ post.created_at | date('%B %-d, %Y', tz='Europe/Paris') }}</time>
<div x-data="{{ settings | js }}"></div>
```

<a name="forms-errors-and-old-input"></a>
### Forms, Errors and Old Input

When validation fails, the visitor goes back to the form with its errors
and input. `errors` holds the default form's messages by field, and
`form_errors.<name>` a named form's; neither needs a guard:

```html
<form method="POST" action="{{ route('login') }}">
    {{ csrf_field() }}
    <input name="email" value="{{ old('email') }}">
    {% if error('email') %}
        <p class="error">{{ error('email') }}</p>
    {% endif %}
    <button>Log in</button>
</form>
```

`error('email', form='login')` reads a named form's errors, and a handler
gives a view errors of its own with `with_error(field, message)` and
`with_errors(bag, errors)`.

<a name="fragments"></a>
### Fragments

`fragment` renders only the named blocks of a view, such as a form
swapped in place after a failed submission by htmx:

```v
return web.view('contacts.index', page).fragment('contact-list')
```

<a name="error-pages"></a>
## Error Pages

An application renders its own error pages with views named for the
status: `errors/404.html`, or `errors/4xx.html` and `errors/5xx.html` for
the statuses without a page of their own. They receive `status`, `title`
(the reason phrase) and `message`:

```html
<!-- resources/views/errors/404.html -->
<h1>{{ status }}: {{ message }}</h1>
```

<a name="page-metadata"></a>
## Page Metadata

`laravel.head` builds a page's `<head>` in layers: the title, description,
canonical link, robots, Open Graph and Twitter tags, theme colors, icons,
preloads, feeds and JSON-LD. The `head` option sets the defaults, a router
or a route adds its own with `with_head`, and a handler merges in the
page's:

```v
head.merge(r, head.Head{
	title:       post.title
	description: post.excerpt
	images:      [head.Image{
		url: '/images/hero.jpg'
		alt: post.title
	}]
	schemas:     [head.schema(jsonld.Article{
		headline: post.title
	})]
})
```

Views print the tags with `{{ head() }}`, and [Inertia](inertia.md) pages
receive them as their `head` prop. `head.paginated(posts)` keeps a page's
number in the canonical link and adds `prev` and `next` links.

<a name="package-views"></a>
## Package Views

Packages keep their views in a namespace, named `namespace::name`, such
as Laravel's own mail layout, `laravel::mail.message`. An application
replaces one with its own file in
`resources/views/vendor/<namespace>/`, and `vendor:publish <namespace>`
copies a namespace's views there to start from. A package registers its
namespace with `v.namespace(name, source)` in its provider's `views`
function.
