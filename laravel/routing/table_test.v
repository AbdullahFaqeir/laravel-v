module routing

import laravel.web

fn labelled_handler(label string) web.Handler {
	return fn [label] (mut r web.Request) web.Response {
		return web.text(label)
	}
}

struct Tag {
	label string
}

fn (t Tag) handle(mut r web.Request, next web.Next) web.Response {
	res := next(mut r)
	return res.with_header('X-Tags', (res.header.get_custom('X-Tags') or { '' }) + t.label)
}

struct Guard {}

fn (g Guard) handle(mut r web.Request, next web.Next) web.Response {
	if r.header_value('X-Token') != 'secret' {
		return web.abort(403)
	}
	return next(mut r)
}

fn send(t &Table, method string, target string) web.Response {
	mut r := web.new_request(method, target)
	return web.respond(fn [t] (mut r web.Request) web.Response {
		return t.dispatch(mut r)
	}, mut r)
}

fn test_the_most_specific_route_wins_whatever_the_order() {
	mut route := new_router()
	route.get('/users/{user}', labelled_handler('show'))
	route.get('/users/create', labelled_handler('create'))
	route.get('/files/{path...}', labelled_handler('files'))
	route.get('/files/{name}', labelled_handler('one file'))
	route.any('/hooks/{hook}', labelled_handler('any hook'))
	route.post('/hooks/{hook}', labelled_handler('post hook'))
	mut t := route.table()
	assert t.compile() == []
	assert send(t, 'GET', '/users/create').body == 'create'
	assert send(t, 'GET', '/users/7').body == 'show'
	assert send(t, 'GET', '/files/a.txt').body == 'one file'
	assert send(t, 'GET', '/files/a/b/c.txt').body == 'files'
	assert send(t, 'POST', '/hooks/stripe').body == 'post hook'
	assert send(t, 'DELETE', '/hooks/stripe').body == 'any hook'
}

fn test_ambiguous_and_duplicate_routes_stop_the_application() {
	mut route := new_router()
	route.get('/teams/{team}/new', labelled_handler('a'))
	route.get('/teams/all/{view}', labelled_handler('b'))
	route.get('/posts/{post}', labelled_handler('c')).name('posts.show')
	route.get('/posts/{id}', labelled_handler('d')).name('posts.show')
	route.get('/bad/{x}/{x}', labelled_handler('e'))
	route.get('/users/{user}', labelled_handler('f')).where('id', number)
	route.redirect('/old/{post}', '/new/{article}')
	mut t := route.table()
	assert t.compile() == [
		'routing: the name "posts.show" is used by both GET /posts/{post} and GET /posts/{id}',
		'routing: GET /bad/{x}/{x}: the parameter "x" appears twice',
		'routing: GET /users/{user}: it restricts the parameter "id", but the route has no such parameter',
		'routing: ANY /old/{post}: it redirects to "/new/{article}", but the route has no "article" parameter',
		'routing: GET /teams/{team}/new and GET /teams/all/{view} both match some requests, and neither is more specific',
		'routing: GET /posts/{post} and GET /posts/{id} answer the same requests',
	]
}

fn test_optional_parameters_wildcards_and_decoding() {
	mut route := new_router()
	route.get('/archive/{year?}/{month?}', fn (mut r web.Request) web.Response {
		return web.text('[${r.path_value('year')}][${r.path_value('month')}]')
	})
	route.get('/tags/{tag}', fn (mut r web.Request) web.Response {
		return web.text(r.path_value('tag'))
	})
	route.get('/docs/{path...}', fn (mut r web.Request) web.Response {
		return web.text(r.path_value('path'))
	})
	route.get('/café', labelled_handler('coffee'))
	mut t := route.table()
	assert t.compile() == []
	assert send(t, 'GET', '/archive').body == '[][]'
	assert send(t, 'GET', '/archive/2026').body == '[2026][]'
	assert send(t, 'GET', '/archive/2026/10').body == '[2026][10]'
	assert send(t, 'GET', '/archive/2026/10/4').status == 404
	assert send(t, 'GET', '/tags/hello%20world').body == 'hello world'
	// an encoded slash stays inside its segment
	assert send(t, 'GET', '/tags/a%2Fb').body == 'a/b'
	assert send(t, 'GET', '/docs/guide/intro.md').body == 'guide/intro.md'
	assert send(t, 'GET', '/caf%C3%A9').body == 'coffee'
	assert send(t, 'GET', '/tags/%zz').status == 400
	assert send(t, 'GET', '/tags//').status == 404
}

fn test_method_not_allowed_lists_sorted_methods_and_options_answers() {
	mut route := new_router()
	route.post('/posts', labelled_handler('store'))
	route.get('/posts', labelled_handler('index'))
	mut t := route.table()
	assert t.compile() == []
	res := send(t, 'DELETE', '/posts')
	assert res.status == 405
	assert res.header.get_custom('Allow') or { '' } == 'GET, HEAD, POST'
	assert send(t, 'HEAD', '/posts').status == 200
	options := send(t, 'OPTIONS', '/posts')
	assert options.status == 200 && options.body == ''
	assert options.header.get_custom('Allow') or { '' } == 'GET, HEAD, POST'
}

fn test_groups_prefixes_names_middleware_and_without() {
	mut route := new_router()
	mut admin := route.prefix('/admin').name('admin.').middleware(Tag{'a'}, Guard{})
	admin.get('/users', labelled_handler('users')).name('users.index').middleware(Tag{'b'})
	admin.get('/status', labelled_handler('status')).without(Guard{})
	admin.prefix('reports').group(fn (mut route Router) {
		route.get('/{id}', labelled_handler('report')).name('reports.show')
	})
	route.get('/public', labelled_handler('public'))
	mut t := route.table()
	assert t.compile() == []
	assert t.lookup('admin.users.index') or { '' } == '/admin/users'
	assert t.lookup('admin.reports.show') or { '' } == '/admin/reports/{id}'
	assert send(t, 'GET', '/admin/users').status == 403
	assert send(t, 'GET', '/admin/status').body == 'status'
	assert send(t, 'GET', '/public').header.get_custom('X-Tags') or { '' } == ''
	mut r := web.new_request('GET', '/admin/users')
	r.header.add_custom('X-Token', 'secret')!
	res := t.dispatch(mut r)
	// the route's own middleware runs inside the group's
	assert res.header.get_custom('X-Tags') or { '' } == 'ba'
	assert r.route().name == 'admin.users.index'
	assert r.route().middleware == ['Tag', 'Guard', 'Tag']
	assert r.route_is('admin.*') && !r.route_is('users.*')
}

fn test_constraints_run_before_middleware() {
	mut route := new_router()
	mut numbered := route.where('id', number)
	numbered.get('/users/{id}', labelled_handler('user')).middleware(Guard{})
	numbered.get('/about', labelled_handler('about'))
	route.get('/categories/{category}', labelled_handler('category')).where('category', in_list('movies',
		'songs'))
	mut t := route.table()
	assert t.compile() == []
	// the bad value is a 404, not the guard's 403
	assert send(t, 'GET', '/users/taylor').status == 404
	assert send(t, 'GET', '/users/7').status == 403
	assert send(t, 'GET', '/about').body == 'about'
	assert send(t, 'GET', '/categories/songs').body == 'category'
	assert send(t, 'GET', '/categories/podcasts').status == 404
}

fn test_redirect_routes_fill_and_escape_parameters() {
	mut route := new_router()
	route.redirect('/here', '/there')
	route.permanent_redirect('/posts/{post}', '/articles/{post}')
	route.permanent_redirect('/blog/{slug...}', 'https://blog.example.com/{slug...}')
	route.redirect('/go/{path...}', '/{path...}')
	mut t := route.table()
	assert t.compile() == []
	a := send(t, 'GET', '/here')
	assert a.status == 302 && a.header.get_custom('Location') or { '' } == '/there'
	b := send(t, 'POST', '/posts/hello%20world')
	assert b.status == 301 && b.header.get_custom('Location') or { '' } == '/articles/hello%20world'
	c := send(t, 'GET', '/blog/2026/hello-world')
	assert c.header.get_custom('Location') or { '' } == 'https://blog.example.com/2026/hello-world'
	// an encoded leading slash must not become a redirect to another host
	d := send(t, 'GET', '/go/%2Fevil.example')
	assert d.header.get_custom('Location') or { '' } == '/%2Fevil.example'
}

fn test_fallbacks_answer_their_prefix_longest_first() {
	mut route := new_router()
	route.get('/', labelled_handler('home'))
	route.fallback(fn (mut r web.Request) web.Response {
		return web.text('web fallback: ${r.path_value('fallback')}').with_status(404)
	})
	mut api := route.prefix('/api').json()
	api.get('/version', labelled_handler('version'))
	api.fallback(fn (mut r web.Request) web.Response {
		return web.abort(404)
	})
	mut t := route.table()
	assert t.compile() == []
	assert send(t, 'GET', '/nope/deep').body == 'web fallback: nope/deep'
	missing := send(t, 'GET', '/api/nope')
	assert missing.status == 404
	assert missing.body == '{"message":"Not Found"}'
	// a 405 on a JSON route's path is JSON too
	wrong := send(t, 'POST', '/api/version')
	assert wrong.status == 405 && wrong.body == '{"message":"Method Not Allowed"}'
	assert send(t, 'POST', '/').body.contains('<!DOCTYPE html>')
}
