module urls

import context
import laravel.config
import laravel.foundation

fn sample_app() &foundation.App {
	routes := {
		'home':         '/'
		'users.show':   '/users/{user}'
		'archive':      '/archive/{year?}/{month?}'
		'files.show':   '/files/{path...}'
		'blog.show':    '/blog/{post:slug}'
	}
	return &foundation.App{
		config: config.Config{
			app: config.App{
				url: 'https://example.com'
			}
		}
		routes: fn [routes] (name string) ?foundation.NamedRoute {
			uri := routes[name] or { return none }
			return foundation.NamedRoute{
				uri: uri
			}
		}
	}
}

fn ctx() context.Context {
	mut bg := context.background()
	return foundation.with_app(bg, sample_app())
}

fn test_to() {
	c := ctx()
	assert to(c, '/about') == 'https://example.com/about'
	assert to(c, 'about') == 'https://example.com/about'
	assert to(c, 'https://other.example/x') == 'https://other.example/x'
	assert to(c, '#top') == '#top'
	assert to(c, 'mailto:a@b.c') == 'mailto:a@b.c'
}

fn test_route_fills_escapes_and_adds_query() {
	c := ctx()
	// As in the Go port, the home page's URL is the root alone.
	assert route(c, 'home', {})! == 'https://example.com'
	assert route(c, 'home', {
		'page': '2'
	})! == 'https://example.com?page=2'
	assert route(c, 'users.show', {
		'user': '7'
	})! == 'https://example.com/users/7'
	assert route(c, 'users.show', {
		'user': 'a b/c'
		'tab':  'posts & more'
	})! == 'https://example.com/users/a%20b%2Fc?tab=posts+%26+more'
	assert route(c, 'files.show', {
		'path': 'reports/2026/q1 summary.pdf'
	})! == 'https://example.com/files/reports/2026/q1%20summary.pdf'
	assert route(c, 'blog.show', {
		'post': 'hello-world'
	})! == 'https://example.com/blog/hello-world'
	assert has(c, 'users.show') && !has(c, 'nope')
}

fn test_optional_parameters() {
	c := ctx()
	assert route(c, 'archive', {})! == 'https://example.com/archive'
	assert route(c, 'archive', {
		'year': '2026'
	})! == 'https://example.com/archive/2026'
	assert route(c, 'archive', {
		'year':  '2026'
		'month': '10'
	})! == 'https://example.com/archive/2026/10'
}

fn failure(name string, params Params) string {
	route(ctx(), name, params) or { return err.msg() }
	return ''
}

fn test_route_errors() {
	assert failure('nope', {}) == 'urls: no route is named "nope"'
	assert failure('users.show', {}) == 'urls: route "users.show": missing the "user" parameter'
	assert failure('archive', {
		'month': '10'
	}) == 'urls: route "archive": "month" is given, but "year" before it isn\'t'
}
