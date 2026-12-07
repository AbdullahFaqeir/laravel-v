# Frontend

- [Introduction](#introduction)
- [Using Jinja Views](#using-jinja-views)
- [Using React or Vue With Inertia](#using-react-or-vue-with-inertia)
- [Bundling Assets With Vite](#bundling-assets-with-vite)
    - [Loading Your Scripts and Styles](#loading-your-scripts-and-styles)
    - [React Refresh](#react-refresh)
    - [Processing Static Assets](#processing-static-assets)
    - [Content Security Policy Nonces](#content-security-policy-nonces)
- [The Reload Stream](#the-reload-stream)

<a name="introduction"></a>
## Introduction

Laravel for V gives you two ways to build your application's pages: views
rendered on the server with Jinja, or a JavaScript single-page front end
in React or Vue, served through Inertia. Either way, Vite bundles your
scripts and styles.

<a name="using-jinja-views"></a>
## Using Jinja Views

Server-rendered pages are [views](views.md) in `resources/views`,
written in [Jinja](templates.md). Pair them with htmx or Alpine for
interactivity; the `fragment` response and the `js` filter are made for
them.

<a name="using-react-or-vue-with-inertia"></a>
## Using React or Vue With Inertia

[Inertia](inertia.md) lets your handlers render JavaScript page
components with props, without an API. The starter is an Inertia and
React application with Tailwind CSS: its pages are in
`resources/js/pages`, and its root view is `resources/views/app.html`.

<a name="bundling-assets-with-vite"></a>
## Bundling Assets With Vite

The starter's `vite.config.ts` uses `laravel-vite-plugin`, as Laravel's
skeleton does:

```js
laravel({
    input: 'resources/js/app.tsx',
    refresh: ['resources/views/**'],
    detectTls: false,
}),
```

```sh
npm run dev      # Vite's development server, and the V server rebuilt on changes
npm run build    # a production build in public/build
```

While the development server runs, it writes `public/hot`, and pages load
their assets from it; otherwise they load the build named by
`public/build/manifest.json`.

<a name="loading-your-scripts-and-styles"></a>
### Loading Your Scripts and Styles

The `vite` helper writes the tags for your entry points, with their
stylesheets and module preloads:

```html
<head>
    {{ vite("resources/css/app.css", "resources/js/app.js") }}
</head>
```

<a name="react-refresh"></a>
### React Refresh

```html
{{ vite_react_refresh() }}
{{ vite("resources/js/app.tsx") }}
```

<a name="processing-static-assets"></a>
### Processing Static Assets

`vite.from(ctx).asset(path)` returns the URL of an asset Vite processed,
such as an image imported by your scripts:

```v
mut assets := vite.from(r)
logo := assets.asset('resources/images/logo.png')!
```

<a name="content-security-policy-nonces"></a>
### Content Security Policy Nonces

`vite.with_csp_nonce(ctx, nonce)` puts a nonce on every tag Vite writes;
views read it with `csp_nonce()` for scripts of their own.

<a name="the-reload-stream"></a>
## The Reload Stream

While Vite's development server runs in debug mode, `vite(...)` adds a
script that listens on `/_laravel/reload`. When the V server restarts
after a change, the page dispatches a cancelable `laravel:restarted`
event on the document, then reloads unless a listener prevented it, so
an edit to your V code shows without a manual refresh.
