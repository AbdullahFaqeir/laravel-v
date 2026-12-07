# HTTP Tests

- [Introduction](#introduction)
- [Making Requests](#making-requests)
    - [Customizing Request Headers](#customizing-request-headers)
    - [Cookies](#cookies)
    - [Session and Authentication](#session-and-authentication)
    - [Redirects](#redirects)
- [Testing JSON APIs](#testing-json-apis)
    - [Fluent JSON Testing](#fluent-json-testing)
- [Testing File Uploads](#testing-file-uploads)
- [Testing Views](#testing-views)
- [Testing Inertia Pages](#testing-inertia-pages)
- [Testing Errors](#testing-errors)
- [Available Assertions](#available-assertions)

<a name="introduction"></a>
## Introduction

The test client makes requests to your application and asserts on the
responses, in the test's process:

```v
fn test_a_basic_request() {
	client := tests.new(laraveltest.Setup{})

	client.get('/').assert_ok()
}
```

<a name="making-requests"></a>
## Making Requests

```v
client.get('/users')
client.post('/users', {
	'name': 'Taylor'
})
client.put('/users/1', {
	'name': 'Abigail'
})
client.patch('/users/1', {})
client.delete('/users/1')
client.request('OPTIONS', '/users', headers: {
	'Origin': 'https://example.com'
})
```

Form requests send `Sec-Fetch-Site: same-origin`, as a browser does, so
CSRF protection lets them through. The client keeps a cookie jar between
requests, as a browser does; `new_browser()` starts another.

<a name="customizing-request-headers"></a>
### Customizing Request Headers

```v
client.with_header('X-Header', 'Value').post('/user', {
	'name': 'Sally'
})
client.with_ip('203.0.113.9').get('/')
```

<a name="cookies"></a>
### Cookies

```v
client.with_cookie('color', 'blue').get('/').assert_cookie('color', 'blue')
```

<a name="session-and-authentication"></a>
### Session and Authentication

```v
client.with_session({
	'banned': json2.Any(false)
}).get('/')

user := client.create(factories.user())
client.acting_as(user).get('/dashboard').assert_ok()
client.with_token('secret').get_json('/api/user')
```

<a name="redirects"></a>
### Redirects

The client follows redirects to the same host, up to 10, as a browser
does. `assert_redirect` and its relatives check the response to the
request the test sent, and the assertions after them the page it
reached:

```v
client.post('/login', {
	'email':    user.email
	'password': 'password'
}).assert_redirect('/dashboard').assert_see('Dashboard')

client.without_redirects().get('/old').assert_redirect('/new')
client.from('/settings').post('/settings', {}).assert_redirect_back()
```

<a name="testing-json-apis"></a>
## Testing JSON APIs

```v
fn test_making_an_api_request() {
	client := tests.new(laraveltest.Setup{})

	client.post_json('/api/user', {
		'name': 'Sally'
	}).assert_status(201).assert_json({
		'created': true
	})
}
```

`assert_json` checks that the response contains the values given;
`assert_exact_json` that it is exactly them. `assert_json_path`,
`assert_json_count`, `assert_json_fragment`, `assert_json_missing` and
`assert_json_structure` check parts:

```v
response.assert_json_path('team.owner.name', 'Darian')
response.assert_json_count('data', 3)
response.assert_json_structure('{"data": {"*": ["id", "name"]}}')
```

`json[T]()` reads the body as a value for assertions of your own.

<a name="fluent-json-testing"></a>
### Fluent JSON Testing

`assert_json_matches` checks a body with fluent assertions that must
check every key, unless `etc()` says the rest don't matter:

```v
client.get_json('/users/1').assert_json_matches(fn (mut j laraveltest.Json) {
	j.equals('id', 1).equals('name', 'Victoria Faith').missing('password').etc()
})
```

`has`, `where`, `contains`, `count`, `scope`, `first` and `each` reach into
nested values.

<a name="testing-file-uploads"></a>
## Testing File Uploads

```v
client.upload('/avatar', {
	'name': 'Taylor'
}, laraveltest.fake_image('avatar', 'avatar.jpg', 200, 200)).assert_ok()
client.disk('public').assert_exists('avatars/avatar.jpg')
```

See [File Storage](filesystem.md#testing) for faked disks.

<a name="testing-views"></a>
## Testing Views

```v
client.get('/').assert_view_is('welcome').assert_view_has('name', 'Taylor').assert_see('Taylor')
```

`assert_see` and `assert_dont_see` look for escaped text,
`assert_see_html` for markup, and `assert_see_in_order` for text in
order.

<a name="testing-inertia-pages"></a>
## Testing Inertia Pages

```v
client.get('/login').assert_ok().assert_inertia('auth/Login').assert_prop('canResetPassword',
	true)
```

`assert_prop_missing`, `assert_flash`, `assert_deferred` and
`assert_inertia_matches` check the rest, and a response's `reload_only`,
`reload_except` and `load_deferred_props` make the partial reloads
Inertia's client would.

<a name="testing-errors"></a>
## Testing Errors

```v
client.get('/broken').assert_server_error().assert_error(error('the database is down'))
client.get('/report').assert_reported_where[PaymentFailed](fn (e PaymentFailed) bool {
	return e.order_id == 42
})
client.assert_nothing_reported()
```

<a name="available-assertions"></a>
## Available Assertions

| Kind | Assertions |
| --- | --- |
| Status | `assert_ok`, `assert_created`, `assert_no_content`, `assert_status`, `assert_successful`, `assert_not_found`, `assert_forbidden`, `assert_unauthorized`, `assert_unprocessable`, `assert_too_many_requests`, `assert_server_error`, `assert_client_error`, and one for every other status |
| Redirects | `assert_redirect`, `assert_redirect_contains`, `assert_redirect_to_route`, `assert_redirect_to_signed_route`, `assert_redirect_back` |
| Headers and cookies | `assert_header`, `assert_header_missing`, `assert_header_contains`, `assert_cookie`, `assert_cookie_missing`, `assert_cookie_expired`, `assert_download` |
| Content | `assert_see`, `assert_dont_see`, `assert_see_html`, `assert_see_in_order` |
| JSON | `assert_json`, `assert_exact_json`, `assert_similar_json`, `assert_json_path`, `assert_json_count`, `assert_json_fragment`, `assert_json_missing`, `assert_json_structure`, `assert_json_matches` |
| Validation | `assert_valid`, `assert_invalid`, `assert_invalid_message`, and their `_in` forms for named bags |
| Session | `assert_session_has`, `assert_session_missing`, `assert_session_where`, `assert_session_has_input` |
| Authentication | `assert_authenticated`, `assert_authenticated_as`, `assert_guest` |
| Views | `assert_view_is`, `assert_view_has`, `assert_view_where`, `assert_view_missing` |
| Head | `assert_title`, `assert_meta`, `assert_link`, `assert_schema` |
| Errors | `assert_error`, `assert_error_where`, `assert_reported`, `assert_reported_where`, `assert_nothing_reported` |
