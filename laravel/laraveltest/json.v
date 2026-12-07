module laraveltest

import x.json2

// The Go port's JSON assertions: a body that contains, equals or is like
// a value; paths, counts, fragments, structures; and fluent assertions
// that check every key. Expected values are written as V values, which
// are compared as the JSON they encode to.

// JsonMatch is how a JSON value has to match the one a test expects.
enum JsonMatch {
	// contains allows keys the expected value doesn't name, and items
	// after those it lists.
	contains
	// exact allows nothing more.
	exact
	// similar allows nothing more either, and compares lists sorted.
	similar
}

fn (m JsonMatch) describe() string {
	return match m {
		.exact { 'be exactly' }
		.similar { 'be, with lists in any order,' }
		.contains { 'contain' }
	}
}

// decoded is the body as JSON, failing the test when it isn't.
fn (t TestResponse) decoded() ?json2.Any {
	return json2.decode[json2.Any](t.res.body) or {
		t.fail("body isn't JSON: ${err.msg()}")
		return none
	}
}

// normalized is what decoding a value's JSON gives, so a struct compares
// equal to the body it encodes to.
fn json_normalized[T](value T) json2.Any {
	return json2.decode[json2.Any](json2.encode(value)) or {
		panic("laraveltest: the expected value doesn't encode to JSON: ${err.msg()}")
	}
}

// assert_json fails unless the body is JSON that contains want: an object
// may have keys want doesn't name, and a list items after want's. Key
// order and number formatting don't count.
pub fn (t TestResponse) assert_json[T](want T) TestResponse {
	return t.match_json(json_normalized(want), .contains)
}

// assert_exact_json fails unless the body is JSON equal to want, with no
// more keys or items, and lists in the same order.
pub fn (t TestResponse) assert_exact_json[T](want T) TestResponse {
	return t.match_json(json_normalized(want), .exact)
}

// assert_similar_json is assert_exact_json with lists in any order.
pub fn (t TestResponse) assert_similar_json[T](want T) TestResponse {
	return t.match_json(json_normalized(want), .similar)
}

fn (t TestResponse) match_json(want json2.Any, m JsonMatch) TestResponse {
	mut got := t.decoded() or { return t }
	mut expected := want
	if m == .similar {
		got, expected = sorted_json(got), sorted_json(expected)
	}
	diff := json_difference(got, expected, '', m)
	if diff != '' {
		t.fail('want the JSON body to ${m.describe()} ${canonical(expected)}, but ${diff}')
	}
	return t
}

// assert_json_path fails unless the JSON value at a dot path, such as
// data.0.name, equals want.
pub fn (t TestResponse) assert_json_path[T](path string, want T) TestResponse {
	got := t.json_at(path) or { return t }
	expected := json_normalized(want)
	diff := json_difference(got, expected, path, .exact)
	if diff != '' {
		t.fail('want ${json_subject(path)} to be ${canonical(expected)}, but ${diff}')
	}
	return t
}

// assert_json_path_where fails unless the JSON value at a dot path reads
// as a T and check holds for it:
//
//	res.assert_json_path_where[int]('meta.total', fn (total int) bool { return total > 10 })
pub fn (t TestResponse) assert_json_path_where[T](path string, check fn (T) bool) TestResponse {
	got := t.json_at(path) or { return t }
	problem := json_passes(got, check)
	if problem != '' {
		t.fail('${json_subject(path)} ${problem}')
	}
	return t
}

// assert_json_missing_path fails if the JSON body has a value at a dot
// path; a null counts as one.
pub fn (t TestResponse) assert_json_missing_path(path string) TestResponse {
	body := t.decoded() or { return t }
	if got := json_get(body, path) {
		t.fail('the JSON body has ${canonical(got)} at "${path}", want nothing')
	}
	return t
}

// assert_json_count fails unless the list or object at a dot path has n
// items; '' counts the body itself:
//
//	client.get_json('/api/users').assert_json_count('data', 3)
pub fn (t TestResponse) assert_json_count(path string, n int) TestResponse {
	got := t.json_at(path) or { return t }
	items := json_keys(got) or {
		t.fail('${json_subject(path)} is ${canonical(got)}, not a list or object of ${n} items')
		return t
	}
	if items.len != n {
		t.fail('${json_subject(path)} has ${items.len} items, want ${n}')
	}
	return t
}

// assert_json_fragment fails unless fragment is anywhere in the JSON
// body, contained as assert_json contains:
//
//	res.assert_json_fragment({'name': 'Taylor', 'role': 'admin'})
pub fn (t TestResponse) assert_json_fragment[T](fragment T) TestResponse {
	body := t.decoded() or { return t }
	want := json_normalized(fragment)
	if _ := find_fragment(body, want, '') {
		return t
	}
	t.fail("the JSON body doesn't contain the fragment ${canonical(want)}")
	return t
}

// assert_json_missing fails if fragment is anywhere in the JSON body.
pub fn (t TestResponse) assert_json_missing[T](fragment T) TestResponse {
	body := t.decoded() or { return t }
	want := json_normalized(fragment)
	if path := find_fragment(body, want, '') {
		t.fail('${json_subject(path)} contains the fragment ${canonical(want)}, want it nowhere')
	}
	return t
}

// assert_json_structure fails unless the JSON body has every key that
// structure names, whatever their values. structure is written as JSON:
// a list names keys, and maps of keys with their own structure; a map
// names keys with their structure; and the key * gives every item of a
// list or object the structure:
//
//	res.assert_json_structure('{"data": {"*": ["id", "name", {"team": ["id", "name"]}]}, "meta": ["total"]}')
pub fn (t TestResponse) assert_json_structure(structure string) TestResponse {
	return t.match_structure(structure, false)
}

// assert_exact_json_structure is assert_json_structure with no keys that
// structure doesn't name.
pub fn (t TestResponse) assert_exact_json_structure(structure string) TestResponse {
	return t.match_structure(structure, true)
}

fn (t TestResponse) match_structure(structure string, exactly bool) TestResponse {
	body := t.decoded() or { return t }
	want := json2.decode[json2.Any](structure) or {
		panic("laraveltest: the structure isn't JSON: ${err.msg()}")
	}
	diff := structure_difference(body, want, '', exactly)
	if diff != '' {
		t.fail('want the JSON body to have the structure ${canonical(want)}, but ${diff}')
	}
	return t
}

// assert_json_matches checks the JSON body with fluent assertions, which
// must check every top-level key, or call etc:
//
//	client.get_json('/api/users/1').assert_json_matches(fn (mut j laraveltest.Json) {
//		j.equals('id', 1).equals('name', 'Taylor').missing('password')
//		j.scope('team', fn (mut team laraveltest.Json) { team.has('id').etc() })
//	})
pub fn (t TestResponse) assert_json_matches(check fn (mut j Json)) TestResponse {
	body := t.decoded() or { return t }
	t.json_matches(body, 'the JSON body', check, false)
	return t
}

fn (t TestResponse) json_matches(value json2.Any, name string, check fn (mut j Json), etc bool) {
	mut root := &Json{
		res:   t
		value: value
		name:  name
		allow: etc
	}
	check(mut root)
	root.check_seen()
}

// json_at is the value at a dot path of the JSON body, failing the test
// when there's none.
fn (t TestResponse) json_at(path string) ?json2.Any {
	body := t.decoded()?
	return json_get(body, path) or {
		t.fail('the JSON body has nothing at "${path}"')
		return none
	}
}

// json_get is the value at a dot path of a JSON value; '' is the value.
fn json_get(value json2.Any, path string) ?json2.Any {
	if path == '' {
		return value
	}
	mut current := value
	for segment in path.split('.') {
		if current is map[string]json2.Any {
			current = current[segment] or { return none }
		} else if current is []json2.Any {
			i := segment.int()
			if segment != i.str() || i < 0 || i >= current.len {
				return none
			}
			current = current[i]
		} else {
			return none
		}
	}
	return current
}

// json_keys is a list's indexes, or an object's keys in order, or none.
fn json_keys(value json2.Any) ?[]string {
	if value is []json2.Any {
		return []string{len: value.len, init: index.str()}
	}
	if value is map[string]json2.Any {
		mut keys := value.keys()
		keys.sort()
		return keys
	}
	return none
}

// json_passes reads a JSON value as a T and runs check on it, and returns
// why the value fails, or ''.
fn json_passes[T](value json2.Any, check fn (T) bool) string {
	decoded := json2.decode[T](json2.encode(value)) or {
		return "is ${canonical(value)}, which doesn't decode into ${typeof[T]().name}: ${err.msg()}"
	}
	if !check(decoded) {
		return 'is ${canonical(value)}, which fails the check'
	}
	return ''
}

// json_difference returns where got first differs from want, as m matches
// them, or ''.
fn json_difference(got json2.Any, want json2.Any, path string, m JsonMatch) string {
	if want is map[string]json2.Any {
		if got is map[string]json2.Any {
			mut keys := want.keys()
			keys.sort()
			for key in keys {
				value := got[key] or { return '"${json_join(path, key)}" is missing' }
				diff := json_difference(value, want[key] or { json2.Any(json2.null) }, json_join(path,
					key), m)
				if diff != '' {
					return diff
				}
			}
			if m == .contains {
				return ''
			}
			mut own := got.keys()
			own.sort()
			for key in own {
				if key !in want {
					return 'it has "${json_join(path, key)}" too'
				}
			}
			return ''
		}
	} else if want is []json2.Any {
		if got is []json2.Any {
			for i, item in want {
				if i >= got.len {
					return '"${json_join(path, i.str())}" is missing'
				}
				diff := json_difference(got[i], item, json_join(path, i.str()), m)
				if diff != '' {
					return diff
				}
			}
			if m != .contains && got.len > want.len {
				return '${json_subject(path)} has ${got.len} items, not ${want.len}'
			}
			return ''
		}
	}
	if canonical(got) == canonical(want) {
		return ''
	}
	return '${json_subject(path)} is ${canonical(got)}'
}

fn json_join(path string, key string) string {
	if path == '' {
		return key
	}
	if key == '' {
		return path
	}
	return path + '.' + key
}

fn json_subject(path string) string {
	return if path == '' { 'the JSON' } else { '"${path}"' }
}

// canonical writes JSON with sorted keys, so that equal values compare
// equal.
fn canonical(v json2.Any) string {
	if v is map[string]json2.Any {
		mut keys := v.keys()
		keys.sort()
		return '{' + keys.map(json2.encode(it) + ':' + canonical(v[it] or { json2.Any(json2.null) })).join(',') +
			'}'
	}
	if v is []json2.Any {
		return '[' + v.map(canonical(it)).join(',') + ']'
	}
	return json2.encode(v)
}

// sorted_json is a JSON value with every list sorted by its items' JSON.
fn sorted_json(value json2.Any) json2.Any {
	if value is []json2.Any {
		mut items := value.map(sorted_json(it))
		items.sort_with_compare(fn (a &json2.Any, b &json2.Any) int {
			ca, cb := canonical(*a), canonical(*b)
			return if ca < cb {
				-1
			} else if ca > cb {
				1
			} else {
				0
			}
		})
		return json2.Any(items)
	}
	if value is map[string]json2.Any {
		mut object := map[string]json2.Any{}
		for key, item in value {
			object[key] = sorted_json(item)
		}
		return json2.Any(object)
	}
	return value
}

// find_fragment is the dot path of the first value in got, from its root,
// that contains fragment as assert_json contains, or none.
fn find_fragment(got json2.Any, fragment json2.Any, path string) ?string {
	if json_difference(got, fragment, '', .contains) == '' {
		return path
	}
	if got is map[string]json2.Any {
		mut keys := got.keys()
		keys.sort()
		for key in keys {
			if found := find_fragment(got[key] or { json2.Any(json2.null) }, fragment, json_join(path,
				key))
			{
				return found
			}
		}
	} else if got is []json2.Any {
		for i, item in got {
			if found := find_fragment(item, fragment, json_join(path, i.str())) {
				return found
			}
		}
	}
	return none
}

// StructureName is a key a structure names, with the structure of its
// value.
struct StructureName {
	key    string
	nested json2.Any
}

// structure_difference returns where got first lacks a key structure
// names or, exactly, has one it doesn't name, or ''.
fn structure_difference(got json2.Any, structure json2.Any, path string, exactly bool) string {
	mut names := []StructureName{}
	if structure is json2.Null {
		return ''
	} else if structure is []json2.Any {
		for item in structure {
			if item is string {
				names << StructureName{item, json2.Any(json2.null)}
			} else if item is map[string]json2.Any {
				mut keys := item.keys()
				keys.sort()
				for key in keys {
					names << StructureName{key, item[key] or { json2.Any(json2.null) }}
				}
			} else {
				panic('laraveltest: a JSON structure lists keys and maps of keys, not ${canonical(item)}')
			}
		}
	} else if structure is map[string]json2.Any {
		mut keys := structure.keys()
		keys.sort()
		for key in keys {
			names << StructureName{key, structure[key] or { json2.Any(json2.null) }}
		}
	} else {
		panic('laraveltest: a JSON structure is a list or a map of keys, not ${canonical(structure)}')
	}

	mut every := false
	for name in names {
		if name.key == '*' {
			every = true
			items := json_keys(got) or {
				return '${json_subject(path)} is ${canonical(got)}, not a list or object'
			}
			for item in items {
				value := json_get(got, item) or { json2.Any(json2.null) }
				diff := structure_difference(value, name.nested, json_join(path, item), exactly)
				if diff != '' {
					return diff
				}
			}
			continue
		}
		if got is map[string]json2.Any {
			value := got[name.key] or { return '"${json_join(path, name.key)}" is missing' }
			diff := structure_difference(value, name.nested, json_join(path, name.key),
				exactly)
			if diff != '' {
				return diff
			}
		} else {
			return '${json_subject(path)} is ${canonical(got)}, not an object with "${name.key}"'
		}
	}
	if !exactly || every {
		return ''
	}
	if got is map[string]json2.Any {
		mut keys := got.keys()
		keys.sort()
		for key in keys {
			if !names.any(it.key == key) {
				return 'it has "${json_join(path, key)}" too'
			}
		}
	}
	return ''
}

// Json is fluent assertions over a decoded JSON value, for
// assert_json_matches and assert_inertia_matches. Paths are dot paths such
// as data.0.name; inside scope, first and each they're relative to the
// value scoped, and '' is the value itself. Each callback must check every
// key of its object or list, or call etc: any assertion checks the key its
// path starts with.
@[heap]
pub struct Json {
	res TestResponse
	// value is the whole JSON, and name says what it is in a failure.
	value json2.Any
	name  string
	// path is where the value this Json checks sits in the whole JSON.
	path string
mut:
	// seen are the keys of the value that assertions checked.
	seen  map[string]bool
	allow bool
}

// has fails unless path has a value, a null included.
pub fn (mut j Json) has(path string) &Json {
	j.expect(path)
	return j
}

// has_any fails unless one of paths has a value.
pub fn (mut j Json) has_any(paths ...string) &Json {
	mut found := false
	for path in paths {
		if _ := j.get(path) {
			found = true
		}
	}
	if !found {
		j.res.fail('want ${j.name} to have one of ${paths.map(json_join(j.path, it))}')
	}
	return j
}

// missing fails if path has a value; a null counts as one.
pub fn (mut j Json) missing(path string) &Json {
	if got := j.get(path) {
		j.res.fail("want ${j.place(path)} to have nothing, but it's ${canonical(got)}")
	}
	return j
}

// equals fails unless the value at path equals want, as JSON compares
// them: keys in any order, lists in theirs.
pub fn (mut j Json) equals[T](path string, want T) &Json {
	got := j.expect(path) or { return j }
	if path == '' {
		j.allow = true
	}
	expected := json_normalized(want)
	diff := json_difference(got, expected, json_join(j.path, path), .exact)
	if diff != '' {
		j.res.fail('want ${j.place(path)} to be ${canonical(expected)}, but ${diff}')
	}
	return j
}

// where fails unless the value at path reads as a T and check holds for
// it; a check that returns true checks the type alone:
//
//	j.where[int]('age', fn (age int) bool { return age >= 18 })
pub fn (mut j Json) where[T](path string, check fn (T) bool) &Json {
	got := j.expect(path) or { return j }
	if path == '' {
		j.allow = true
	}
	problem := json_passes(got, check)
	if problem != '' {
		j.res.fail('${j.place(path)} ${problem}')
	}
	return j
}

// contains fails unless the list or object at path has an item equal to
// item.
pub fn (mut j Json) contains[T](path string, item T) &Json {
	got := j.expect(path) or { return j }
	want := canonical(json_normalized(item))
	mut items := []json2.Any{}
	if got is []json2.Any {
		items = got.clone()
	} else if got is map[string]json2.Any {
		for _, value in got {
			items << value
		}
	} else {
		j.res.fail("want ${j.place(path)} to be a list or object, but it's ${canonical(got)}")
		return j
	}
	if !items.any(canonical(it) == want) {
		j.res.fail('want ${j.place(path)} to contain ${want}')
	}
	return j
}

// count fails unless the list or object at path has n items.
pub fn (mut j Json) count(path string, n int) &Json {
	return j.count_in(path, n, n, n.str())
}

// count_between fails unless the list or object at path has least to most
// items.
pub fn (mut j Json) count_between(path string, least int, most int) &Json {
	return j.count_in(path, least, most, '${least} to ${most}')
}

fn (mut j Json) count_in(path string, least int, most int, want string) &Json {
	items := j.items(path) or { return j }
	if items.len < least || items.len > most {
		j.res.fail('want ${j.place(path)} to have ${want} items, but it has ${items.len}')
	}
	return j
}

// scope runs assert on the list or object at path, with paths relative
// to it. The callback must check every key of it, or call etc.
pub fn (mut j Json) scope(path string, check fn (mut j Json)) &Json {
	if _ := j.items(path) {
		if path == '' {
			j.allow = true
		}
		j.scoped(json_join(j.path, path), check)
	}
	return j
}

// first runs assert on the first item of the list or object at path (its
// lowest key, for an object), failing when there's none.
pub fn (mut j Json) first(path string, check fn (mut j Json)) &Json {
	items := j.items(path) or { return j }
	if items.len == 0 {
		j.res.fail("want ${j.place(path)} to have an item, but it's empty")
		return j
	}
	if path == '' {
		j.seen[items[0]] = true
	}
	j.scoped(json_join(json_join(j.path, path), items[0]), check)
	return j
}

// each runs assert on every item of the list or object at path, failing
// when there's none.
pub fn (mut j Json) each(path string, check fn (mut j Json)) &Json {
	items := j.items(path) or { return j }
	if items.len == 0 {
		j.res.fail("want ${j.place(path)} to have an item, but it's empty")
	}
	for item in items {
		if path == '' {
			j.seen[item] = true
		}
		j.scoped(json_join(json_join(j.path, path), item), check)
	}
	return j
}

// etc allows keys that no assertion checks.
pub fn (mut j Json) etc() &Json {
	j.allow = true
	return j
}

fn (mut j Json) scoped(path string, check fn (mut j Json)) {
	mut scoped := &Json{
		res:   j.res
		value: j.value
		name:  j.name
		path:  path
	}
	check(mut scoped)
	scoped.check_seen()
}

// check_seen fails when no assertion checked a key of the value, unless
// etc allowed it.
fn (mut j Json) check_seen() {
	if j.allow {
		return
	}
	value := json_get(j.value, j.path) or { return }
	all := json_keys(value) or { return }
	unchecked := all.filter(!j.seen[it]).map(json_join(j.path, it))
	if unchecked.len > 0 {
		j.res.fail('${j.place('')} has keys that no assertion checks: ${unchecked}. Check them, or call etc() to allow them')
	}
}

// get is the value at the path, and marks the key it starts with checked.
fn (mut j Json) get(path string) ?json2.Any {
	key := path.all_before('.')
	if key != '' {
		j.seen[key] = true
	}
	return json_get(j.value, json_join(j.path, path))
}

fn (mut j Json) expect(path string) ?json2.Any {
	return j.get(path) or {
		j.res.fail('want ${j.place(path)} to have a value, but it has nothing there')
		return none
	}
}

// items are the keys of the list or object at the path.
fn (mut j Json) items(path string) ?[]string {
	got := j.expect(path)?
	return json_keys(got) or {
		j.res.fail("want ${j.place(path)} to be a list or object, but it's ${canonical(got)}")
		return none
	}
}

// where names the value at the path for a failure.
fn (j &Json) place(path string) string {
	full := json_join(j.path, path)
	if full != '' {
		return '"${full}" in ${j.name}'
	}
	return j.name
}
