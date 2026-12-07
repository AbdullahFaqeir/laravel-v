module laraveltest

import os
import laravel.jinja
import laravel.jsontext

// InertiaPage is the page an Inertia response holds.
struct InertiaPage {
	component      string
	props          jinja.Value
	url            string
	version        string
	deferred_props map[string][]string
	big_ints       bool
	flash          jinja.Value
}

// page reads the Inertia page of the response: an Inertia visit's JSON, or
// the page a full visit's root view holds in its data-page script.
fn (t TestResponse) page() InertiaPage {
	mut body := t.res.body
	if t.header('X-Inertia') == '' {
		mut found := false
		lower := body.to_lower()
		mut from := 0
		for {
			at := lower.index_after('<script', from) or { break }
			open_end := lower.index_after('>', at) or { break }
			close := lower.index_after('</script>', open_end) or { break }
			from = close + 9
			if lower[at..open_end].contains('data-page') {
				body = body[open_end + 1..close]
				found = true
				break
			}
		}
		if !found {
			t.fail('the response isn\'t an Inertia page')
		}
	}
	page := jinja.from_json(body) or {
		t.fail('the response\'s Inertia page isn\'t valid JSON: ${err}')
		return InertiaPage{}
	}
	big_ints := (page.get_attr('preserveBigIntegers') or { jinja.none_value }).is_true()
	mut deferred := map[string][]string{}
	groups := page.get_attr('deferredProps') or { jinja.none_value }
	if groups.kind() == .map {
		mut it := groups.try_iter() or { panic(err) }
		for {
			group := it.next() or { break }
			mut props := []string{}
			mut items := (groups.get_item(group) or { jinja.none_value }).try_iter() or { continue }
			for {
				item := items.next() or { break }
				props << item.as_str() or { '' }
			}
			deferred[group.as_str() or { '' }] = props
		}
	}
	mut props := page.get_attr('props') or { jinja.none_value }
	mut flash := page.get_attr('flash') or { jinja.none_value }
	if big_ints {
		props = revive_big_ints(props)
		flash = revive_big_ints(flash)
	}
	return InertiaPage{
		component:      text_at(page, 'component')
		props:          props
		url:            text_at(page, 'url')
		version:        text_at(page, 'version')
		deferred_props: deferred
		big_ints:       big_ints
		flash:          flash
	}
}

fn text_at(v jinja.Value, key string) string {
	found := v.get_attr(key) or { return '' }
	return found.as_str() or { '' }
}

// revive_big_ints turns {"$bigint": "digits"} markers back into numbers.
fn revive_big_ints(v jinja.Value) jinja.Value {
	match v.kind() {
		.map {
			if (v.len() or { 0 }) == 1 {
				if marker := v.get_attr('$' + 'bigint') {
					if digits := marker.as_str() {
						if number := jinja.from_json(digits) {
							if number.is_integer() {
								return number
							}
						}
					}
				}
			}
			mut m := jinja.new_value_map()
			mut it := v.try_iter() or { return v }
			for {
				key := it.next() or { break }
				m.insert(key, revive_big_ints(v.get_item(key) or { jinja.none_value }))
			}
			return jinja.from_map(m)
		}
		.seq {
			mut items := []jinja.Value{}
			mut it := v.try_iter() or { return v }
			for {
				item := it.next() or { break }
				items << revive_big_ints(item)
			}
			return jinja.from_seq(items)
		}
		else {
			return v
		}
	}
}

// value_at returns the value at a dot path, such as user.name or items.0.
fn value_at(v jinja.Value, path string) ?jinja.Value {
	mut at := v
	for key in path.split('.') {
		match at.kind() {
			.map {
				at = at.get_attr(key) or { return none }
				if at.is_undefined() {
					return none
				}
			}
			.seq {
				i := key.int()
				if key != i.str() || i < 0 || i >= (at.len() or { 0 }) {
					return none
				}
				at = at.get_item(jinja.from_int(i)) or { return none }
			}
			else {
				return none
			}
		}
	}
	return at
}

// page_json writes a value as JSON with every map's keys sorted, so equal
// values write alike.
fn page_json(v jinja.Value) string {
	return jinja.marshal(sort_all(v)) or { v.str() }
}

fn sort_all(v jinja.Value) jinja.Value {
	match v.kind() {
		.map {
			mut keys := []string{}
			mut it := v.try_iter() or { return v }
			for {
				key := it.next() or { break }
				keys << key.as_str() or { key.str() }
			}
			jsontext.sort_keys(mut keys)
			mut m := jinja.new_value_map()
			for key in keys {
				m.insert(jinja.from_str(key), sort_all(v.get_attr(key) or { jinja.none_value }))
			}
			return jinja.from_map(m)
		}
		.seq, .iterable {
			mut items := []jinja.Value{}
			mut it := v.try_iter() or { return v }
			for {
				items << sort_all(it.next() or { break })
			}
			return jinja.from_seq(items)
		}
		else {
			return v
		}
	}
}

const page_extensions = ['.tsx', '.jsx', '.ts', '.js', '.vue', '.svelte']

// assert_inertia fails unless the response is an Inertia page of the
// component, such as "Users/Show": an Inertia visit's JSON, or a full
// visit's root view. When the application has resources/js/pages, the
// component needs a file there too.
pub fn (t TestResponse) assert_inertia(component string) TestResponse {
	page := t.page()
	if page.component != component {
		t.fail('the Inertia page is "${page.component}", want "${component}"')
		return t
	}
	if isnil(t.client) || isnil(t.client.app) || isnil(t.client.app.app) {
		return t
	}
	pages := os.join_path(t.client.app.app.config.app.base_path, 'resources', 'js', 'pages')
	if !os.is_dir(pages) {
		return t
	}
	if !page_extensions.any(os.is_file(os.join_path(pages, component + it))) {
		t.fail('the Inertia page "${component}" has no file in ${pages}, such as ${component}.tsx')
	}
	return t
}

// assert_prop fails unless the Inertia page's prop at a dot path, such as
// "user.name", equals want, as JSON compares.
pub fn (t TestResponse) assert_prop[T](path string, want T) TestResponse {
	page := t.page()
	t.assert_at('prop', page.props, path, jsontext.value(want))
	return t
}

// assert_flash fails unless the Inertia page's flash data at a dot path
// equals want.
pub fn (t TestResponse) assert_flash[T](path string, want T) TestResponse {
	page := t.page()
	t.assert_at('flash data', page.flash, path, jsontext.value(want))
	return t
}

// assert_flash_missing fails if the Inertia page has flash data at a dot
// path.
pub fn (t TestResponse) assert_flash_missing(path string) TestResponse {
	page := t.page()
	if got := value_at(page.flash, path) {
		t.fail('the Inertia page has the flash data ${page_json(got)} at "${path}", want nothing')
	}
	return t
}

fn (t TestResponse) assert_at(kind string, values jinja.Value, path string, want jinja.Value) {
	got := value_at(values, path) or {
		t.fail('the Inertia page has no ${kind} "${path}", only ${page_json(values)}')
		return
	}
	if page_json(got) != page_json(want) {
		t.fail('the Inertia ${kind} "${path}" is ${page_json(got)}, want ${page_json(want)}')
	}
}

// assert_prop_missing fails if the Inertia page has a prop at a dot path.
pub fn (t TestResponse) assert_prop_missing(path string) TestResponse {
	page := t.page()
	if got := value_at(page.props, path) {
		t.fail('the Inertia page has the prop ${page_json(got)} at "${path}", want nothing')
	}
	return t
}

// assert_deferred fails unless the Inertia page defers each prop, in any
// group.
pub fn (t TestResponse) assert_deferred(props ...string) TestResponse {
	page := t.page()
	mut all := []string{}
	for _, group in page.deferred_props {
		all << group
	}
	missing := props.filter(it !in all)
	if missing.len > 0 {
		t.fail('the Inertia page doesn\'t defer ${missing}; it defers ${page.deferred_props}')
	}
	return t
}

// assert_deferred_in fails unless the Inertia page defers each prop in the
// group.
pub fn (t TestResponse) assert_deferred_in(group string, props ...string) TestResponse {
	page := t.page()
	deferred := page.deferred_props[group] or { []string{} }
	missing := props.filter(it !in deferred)
	if missing.len > 0 {
		t.fail('the Inertia page doesn\'t defer ${missing} in the group "${group}"; it defers ${page.deferred_props}')
	}
	return t
}

// reload_only reloads the Inertia page in part, asking for the props, as
// router.reload({only}) does.
pub fn (t TestResponse) reload_only(props ...string) TestResponse {
	return t.reload_with('X-Inertia-Partial-Data', props)
}

// reload_except reloads the Inertia page in part, leaving out the props.
pub fn (t TestResponse) reload_except(props ...string) TestResponse {
	return t.reload_with('X-Inertia-Partial-Except', props)
}

// reload reloads the Inertia page in full, as an Inertia visit.
pub fn (t TestResponse) reload() TestResponse {
	return t.reload_with('', [])
}

// load_deferred_props loads every deferred group of the Inertia page in
// one reload.
pub fn (t TestResponse) load_deferred_props() TestResponse {
	page := t.page()
	mut groups := page.deferred_props.keys()
	groups.sort()
	return t.load_deferred_groups(...groups)
}

// load_deferred_groups loads the deferred props of the groups, as the
// client does after the page renders.
pub fn (t TestResponse) load_deferred_groups(groups ...string) TestResponse {
	page := t.page()
	mut props := []string{}
	for group in groups {
		deferred := page.deferred_props[group] or {
			t.fail('the Inertia page defers no group named "${group}"; it defers ${page.deferred_props}')
			return t
		}
		props << deferred
	}
	return t.reload_with('X-Inertia-Partial-Data', props)
}

fn (t TestResponse) reload_with(header string, props []string) TestResponse {
	page := t.page()
	mut headers := {
		'X-Inertia':         'true'
		'X-Inertia-Version': page.version
	}
	if header != '' && props.len > 0 {
		headers['X-Inertia-Partial-Component'] = page.component
		headers[header] = props.join(',')
	}
	return t.client.request('GET', page.url, headers: headers)
}

// assert_exact_prop_json fails unless the Inertia page's props, written as
// JSON with sorted keys, are exactly want.
pub fn (t TestResponse) assert_exact_prop_json(want string) TestResponse {
	got := page_json(t.page().props)
	if got != want {
		t.fail('the Inertia page\'s props are ${got}, want ${want}')
	}
	return t
}

// assert_exact_json_at fails unless the body's JSON value at a dot path,
// written with sorted keys, is exactly want.
pub fn (t TestResponse) assert_exact_json_at(path string, want string) TestResponse {
	body := jinja.from_json(t.res.body) or {
		t.fail('the body is not valid JSON: ${err}')
		return t
	}
	got := value_at(body, path) or {
		t.fail('the JSON body has nothing at "${path}"')
		return t
	}
	if page_json(got) != want {
		t.fail('the JSON at "${path}" is ${page_json(got)}, want ${want}')
	}
	return t
}
