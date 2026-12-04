module routing

import laravel.web

fn ok(mut r web.Request) web.Response {
	return web.text('ok')
}

fn test_params_prefixes_and_names() {
	mut rt := new_router()
	rt.get('/posts/{post}/comments/{comment}', ok).named('comments.show')
	rt.prefix('admin', fn (mut rt Router) {
		rt.get('/users', ok).named('admin.users')
	})
	outcome, m, _ := rt.find('GET', '/posts/3/comments/9')
	assert outcome == .found
	assert m.params == {
		'post':    '3'
		'comment': '9'
	}
	o2, m2, _ := rt.find('GET', '/admin/users')
	assert o2 == .found && m2.route.name == 'admin.users'
	assert rt.url('comments.show', {
		'post':    '3'
		'comment': '9'
	})! == '/posts/3/comments/9'
	rt.url('comments.show', {
		'post': '3'
	}) or { assert err.msg() == 'route "comments.show" needs the parameter comment' }
}

fn test_method_not_allowed_lists_methods_and_head_matches_get() {
	mut rt := new_router()
	rt.get('/posts', ok)
	rt.post('/posts', ok)
	o, _, allowed := rt.find('DELETE', '/posts')
	assert o == .method_not_allowed
	assert allowed == ['GET', 'POST', 'HEAD']
	oh, _, _ := rt.find('HEAD', '/posts')
	assert oh == .found
	on, _, _ := rt.find('GET', '/nothing')
	assert on == .not_found
}

fn test_check_reports_all_problems() {
	mut rt := new_router()
	rt.get('/posts/{post}', ok).named('posts.show')
	rt.get('/posts/{id}', ok).named('posts.show')
	rt.get('/a/{x}/{x}', ok)
	assert rt.check() == [
		'routing: GET /posts/{id} conflicts with GET /posts/{post}',
		'routing: the name "posts.show" is used by both GET /posts/{post} and GET /posts/{id}',
		'routing: /a/{x}/{x} names the parameter {x} twice',
	]
}

fn test_groups_scope_middleware() {
	mut rt := new_router()
	m := web.middleware_func(fn (mut r web.Request, next web.Next) web.Response {
		return next(mut r)
	})
	rt.group([m], fn (mut rt Router) {
		rt.get('/inside', ok)
	})
	rt.get('/outside', ok)
	rt.in_group('api', '/api', [], fn (mut rt Router) {
		rt.get('/version', ok)
	})
	assert rt.routes[0].middleware.len == 1
	assert rt.routes[1].middleware.len == 0
	assert rt.routes[2].uri == '/api/version' && rt.routes[2].group == 'api'
}
