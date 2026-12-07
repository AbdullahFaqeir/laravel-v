module laraveltest

import x.json2
import laravel.jinja
import laravel.web

// assert_inertia_matches checks the Inertia page's props with fluent
// assertions. Its top-level props may go unchecked, so shared props and
// errors needn't be listed, but the callbacks of scope, first and each
// check every key of their value, or call etc:
//
//	client.get('/users').assert_inertia('Users/Index').assert_inertia_matches(fn (mut props laraveltest.Json) {
//		props.count('users', 3)
//		props.first('users', fn (mut user laraveltest.Json) { user.equals('name', 'Taylor').missing('password').etc() })
//	})
pub fn (t TestResponse) assert_inertia_matches(check fn (mut props Json)) TestResponse {
	page := t.page()
	props := inertia_json(t, page.props) or { return t }
	t.json_matches(props, "the Inertia page's props", check, true)
	return t
}

fn inertia_json(t TestResponse, value jinja.Value) ?json2.Any {
	text := jinja.marshal(value) or {
		t.fail("the Inertia page's values don't encode: ${err.msg()}")
		return none
	}
	return json2.decode[json2.Any](text) or {
		t.fail("the Inertia page's values aren't JSON: ${err.msg()}")
		return none
	}
}

// prop reads the Inertia page's prop at a dot path as a T, for a later
// step of the test, such as a link to visit. It fails the test when the
// page has none, or it isn't a T:
//
//	link := client.get('/events/7').prop[string]('inviteLink')
pub fn (t TestResponse) prop[T](path string) T {
	return t.decode_at[T]('prop', t.page().props, path)
}

// flash reads the Inertia page's flash data at a dot path as a T, such as
// a token shown once.
pub fn (t TestResponse) flash[T](path string) T {
	return t.decode_at[T]('flash data', t.page().flash, path)
}

fn (t TestResponse) decode_at[T](kind string, values jinja.Value, path string) T {
	all := inertia_json(t, values) or { panic('unreachable') }
	value := json_get(all, path) or {
		t.fail('the Inertia page has no ${kind} "${path}"; it has ${canonical(all)}')
		panic('unreachable')
	}
	return json2.decode[T](json2.encode(value)) or {
		t.fail("Inertia ${kind} \"${path}\" doesn't decode into ${typeof[T]().name}: ${err.msg()}")
		panic('unreachable')
	}
}

// assert_renders fails unless the body is the view name rendered with
// data, in the same request, with its helpers and fragments:
//
//	client.get('/posts/1').assert_renders('posts.show', post)
pub fn (t TestResponse) assert_renders[T](name string, data T) TestResponse {
	mut req := t.request
	want := req.rerender(name, data) or {
		if err.msg() == web.no_view.msg() {
			t.fail('the response rendered no view')
		} else {
			t.fail('the expected view failed to render: ${err.msg()}')
		}
		return t
	}
	if t.res.body != want {
		t.fail('the response rendered another view, or the same view with other data\n${first_difference(want,
			t.res.body)}')
	}
	return t
}

// first_difference shows where want and got first differ, with some of
// what comes before.
fn first_difference(want string, got string) string {
	mut at := 0
	for at < want.len && at < got.len && want[at] == got[at] {
		at++
	}
	start := if at - 40 > 0 { at - 40 } else { 0 }
	window := fn [at, start] (s string) string {
		if start >= s.len {
			return '(ends here)'
		}
		end := if at + 80 < s.len { at + 80 } else { s.len }
		prefix := if start > 0 { '...' } else { '' }
		return prefix + s[start..end]
	}
	return 'they differ at byte ${at}:\nwant: ${window(want)}\ngot:  ${window(got)}'
}
