module laraveltest

import encoding.html
import json2

// A HeadTag is a <meta> or <link> tag, with its attributes.
struct HeadTag {
	element    string
	attributes map[string]string
}

// head returns the page's head: the <head> of an HTML response, or the
// head prop of an Inertia visit's page, one tag a line.
fn (t TestResponse) head() string {
	if t.header('X-Inertia') != '' {
		page := json2.decode[json2.Any](t.res.body) or {
			t.fail('the Inertia page isn\'t valid JSON: ${err}')
			return ''
		}
		props := page.as_map()['props'] or { json2.Any(map[string]json2.Any{}) }
		tags := props.as_map()['head'] or {
			t.fail('the Inertia page has no head prop')
			return ''
		}
		mut joined := ''
		for tag in tags.as_array() {
			joined += tag.str() + '\n'
		}
		return joined
	}
	lower := t.res.body.to_lower()
	mut start := -1
	mut from := 0
	for {
		at := lower.index_after('<head', from) or { break }
		next := if at + 5 < lower.len { lower[at + 5] } else { `>` }
		if next == `>` || next.is_space() || next == `/` {
			start = at
			break
		}
		from = at + 5
	}
	if start < 0 {
		t.fail('the response has no <head>')
		return ''
	}
	open_end := lower.index_after('>', start) or {
		t.fail('the response has no <head>')
		return ''
	}
	close := lower.index_after('</head>', open_end) or {
		t.fail('the response has no <head>')
		return ''
	}
	return t.res.body[open_end + 1..close]
}

// head_tags returns the <meta> and <link> tags of a head.
fn head_tags(head string) []HeadTag {
	lower := head.to_lower()
	mut tags := []HeadTag{}
	mut i := 0
	for i < head.len {
		at := lower.index_after('<', i) or { break }
		mut element := ''
		for name in ['meta', 'link'] {
			end := at + 1 + name.len
			if lower.len > end && lower[at + 1..end] == name
				&& (lower[end].is_space() || lower[end] in [`>`, `/`]) {
				element = name
			}
		}
		if element == '' {
			i = at + 1
			continue
		}
		close := head.index_after('>', at) or { head.len }
		tags << HeadTag{
			element:    element
			attributes: parse_attributes(head[at + 1 + element.len..close])
		}
		i = close + 1
	}
	return tags
}

// parse_attributes reads name="value" and name='value' pairs, unescaped,
// with lowercase names.
fn parse_attributes(text string) map[string]string {
	mut attrs := map[string]string{}
	mut i := 0
	for i < text.len {
		for i < text.len && (text[i].is_space() || text[i] == `/`) {
			i++
		}
		start := i
		for i < text.len && !text[i].is_space() && text[i] !in [`=`, `>`, `/`] {
			i++
		}
		name := text[start..i].to_lower()
		for i < text.len && text[i].is_space() {
			i++
		}
		if i >= text.len || text[i] != `=` {
			if name == '' {
				i++
			}
			continue
		}
		i++
		for i < text.len && text[i].is_space() {
			i++
		}
		if i >= text.len || text[i] !in [`"`, `'`] {
			continue
		}
		quote := text[i]
		i++
		value_start := i
		for i < text.len && text[i] != quote {
			i++
		}
		attrs[name] = html.unescape(text[value_start..i], all: true)
		i++
	}
	return attrs
}

// assert_title fails unless the page's head has one <title> whose text is
// title. It reads an HTML response's <head>, or an Inertia visit's head
// prop.
pub fn (t TestResponse) assert_title(title string) TestResponse {
	head := t.head()
	lower := head.to_lower()
	mut titles := []string{}
	mut from := 0
	for {
		at := lower.index_after('<title', from) or { break }
		open_end := lower.index_after('>', at) or { break }
		close := lower.index_after('</title>', open_end) or { break }
		titles << html.unescape(head[open_end + 1..close], all: true)
		from = close + 8
	}
	if titles.len != 1 {
		t.fail('the head has ${titles.len} titles, want one: "${title}"')
	} else if titles[0] != title {
		t.fail('the head\'s title is "${titles[0]}", want "${title}"')
	}
	return t
}

// assert_meta fails unless the page's head has one <meta> tag whose name
// or property is name, such as "description" or "og:title", and whose
// content is content.
pub fn (t TestResponse) assert_meta(name string, content string) TestResponse {
	mut found := []string{}
	for tag in head_tags(t.head()) {
		if tag.element == 'meta' && (tag.attributes['name'] or { '' } == name
			|| tag.attributes['property'] or { '' } == name) {
			found << tag.attributes['content'] or { '' }
		}
	}
	if found.len == 0 {
		t.fail('the head has no <meta> named "${name}", want "${content}"')
	} else if found.len > 1 || found[0] != content {
		t.fail('the head\'s <meta> named "${name}" has ${found}, want "${content}"')
	}
	return t
}

// assert_meta_missing fails if the page's head has a <meta> tag whose name
// or property is name, such as "robots".
pub fn (t TestResponse) assert_meta_missing(name string) TestResponse {
	for tag in head_tags(t.head()) {
		if tag.element == 'meta' && (tag.attributes['name'] or { '' } == name
			|| tag.attributes['property'] or { '' } == name) {
			t.fail('the head has a <meta> named "${name}" with "${tag.attributes['content'] or {
				''
			}}", want none')
		}
	}
	return t
}

// assert_link fails unless the page's head has a <link> tag with the rel
// and href, such as "canonical" and "https://example.com/posts/1".
pub fn (t TestResponse) assert_link(rel string, href string) TestResponse {
	mut found := []string{}
	for tag in head_tags(t.head()) {
		if tag.element == 'link' && tag.attributes['rel'] or { '' } == rel {
			got := tag.attributes['href'] or { '' }
			if got == href {
				return t
			}
			found << got
		}
	}
	t.fail('the head has no <link rel="${rel}"> to "${href}"; its links with that rel go to ${found}')
	return t
}

// assert_link_missing fails if the page's head has a <link> tag with the
// rel.
pub fn (t TestResponse) assert_link_missing(rel string) TestResponse {
	for tag in head_tags(t.head()) {
		if tag.element == 'link' && tag.attributes['rel'] or { '' } == rel {
			t.fail('the head has a <link rel="${rel}"> to "${tag.attributes['href'] or {
				''
			}}", want none')
		}
	}
	return t
}

// assert_schema fails unless the page's head has a JSON-LD <script
// type="application/ld+json"> whose @type is schema_type, such as
// "Product".
pub fn (t TestResponse) assert_schema(schema_type string) TestResponse {
	head := t.head()
	lower := head.to_lower()
	mut types := []string{}
	mut from := 0
	for {
		at := lower.index_after('<script', from) or { break }
		open_end := lower.index_after('>', at) or { break }
		close := lower.index_after('</script>', open_end) or { break }
		from = close + 9
		if !lower[at..open_end].contains('application/ld+json') {
			continue
		}
		document := json2.decode[json2.Any](head[open_end + 1..close]) or { continue }
		kind := document.as_map()['@type'] or { continue }
		types << kind.str()
	}
	if schema_type !in types {
		t.fail('the head has no ${schema_type} schema; its schemas are of the types ${types}')
	}
	return t
}
