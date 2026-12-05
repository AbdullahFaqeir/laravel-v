module laraveltest

import laravel.jinja
import laravel.web

// assert_view_is fails unless the response rendered the view named name,
// such as posts.show.
pub fn (t TestResponse) assert_view_is(name string) TestResponse {
	if got := t.rendered_view() {
		if got.name != name {
			t.fail('the response rendered the view "${got.name}", want "${name}"')
		}
	}
	return t
}

// assert_view_has fails unless the view's data at a dot path (map keys
// and list indexes, such as posts.0.title) equals want, both as views see
// them:
//
//	client.get('/posts/1').assert_view_is('posts.show').assert_view_has('title', 'Hello')
pub fn (t TestResponse) assert_view_has[T](path string, want T) TestResponse {
	got := t.view_value(path) or { return t }
	expected := jinja.to_value(want)
	if !jinja.values_equal(got, expected) {
		t.fail('the view\'s data at "${path}" is ${got.debug()}, want ${expected.debug()}')
	}
	return t
}

// assert_view_where fails unless the view's data at a dot path passes the
// check. Pass '' for the whole data.
pub fn (t TestResponse) assert_view_where(path string, check fn (jinja.Value) bool) TestResponse {
	got := t.view_value(path) or { return t }
	if !check(got) {
		t.fail('the view\'s data at "${path}" is ${got.debug()}, which fails the check')
	}
	return t
}

// assert_view_present fails unless the view's data has a value at a dot
// path.
pub fn (t TestResponse) assert_view_present(path string) TestResponse {
	t.view_value(path) or { return t }
	return t
}

// assert_view_missing fails if the view's data has a value at a dot path.
pub fn (t TestResponse) assert_view_missing(path string) TestResponse {
	got := t.rendered_view() or { return t }
	if value := lookup_value(got.data, path) {
		t.fail('the view\'s data has ${value.debug()} at "${path}", want nothing')
	}
	return t
}

// rendered_view is the view the response rendered, or a failure.
fn (t TestResponse) rendered_view() ?web.RenderedView {
	return t.request.rendered_view() or {
		t.fail('the response rendered no view')
		return none
	}
}

fn (t TestResponse) view_value(path string) ?jinja.Value {
	got := t.rendered_view()?
	return lookup_value(got.data, path) or {
		t.fail('the view\'s data has nothing at "${path}"')
		return none
	}
}

// lookup_value finds the value at a dot path: a map's key or a list's
// index. The path '' is the value itself.
fn lookup_value(data jinja.Value, path string) ?jinja.Value {
	if path == '' {
		return data
	}
	mut v := data
	for segment in path.split('.') {
		key := if segment.len > 0 && segment.bytes().all(it.is_digit()) && v.kind() == .seq {
			jinja.from_i64(segment.i64())
		} else {
			jinja.from_str(segment)
		}
		next := v.get_item(key) or { return none }
		if next.is_undefined() {
			return none
		}
		v = next
	}
	return v
}
