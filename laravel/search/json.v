module search

import strconv
import laravel.db
import laravel.jinja

// These functions write and read the JSON of an engine's requests and
// answers, for the engines Laravel ships and engines of your own.

// json_value returns a document's value as JSON writes it: a string,
// a number, a bool, null, or an embedding as a list of numbers.
pub fn json_value(v db.Value) jinja.Value {
	return match v {
		string { jinja.from_str(v) }
		bool { jinja.from_bool(v) }
		i64 { jinja.from_i64(v) }
		int { jinja.from_i64(i64(v)) }
		u64 { jinja.from_u64(v) }
		f64 { jinja.from_f64(v) }
		db.Vector { json_vector(v.components) }
		else { json_value_or_null(index_value(v)) }
	}
}

fn json_value_or_null(v db.Value) jinja.Value {
	return match v {
		db.Null, db.Vector { jinja.none_value }
		else { json_value(v) }
	}
}

// json_vector returns an embedding as a list of numbers, each written as
// its shortest decimal, as Go writes a float32.
pub fn json_vector(components []f32) jinja.Value {
	return jinja.from_seq(components.map(jinja.from_f64(strconv.atof64(it.str()) or { f64(it) })))
}

// json_object returns a JSON object of entries, in their order.
pub fn json_object(entries map[string]jinja.Value) jinja.Value {
	mut m := jinja.new_value_map()
	for k, v in entries {
		m.insert(jinja.from_str(k), v)
	}
	return jinja.from_map(m)
}

// json_document returns a document's values as a JSON object.
pub fn json_document(values map[string]db.Value) jinja.Value {
	mut m := jinja.new_value_map()
	for k, v in values {
		m.insert(jinja.from_str(k), json_value(v))
	}
	return jinja.from_map(m)
}

// json_strings returns a JSON list of strings.
pub fn json_strings(items []string) jinja.Value {
	return jinja.from_seq(items.map(jinja.from_str(it)))
}

// json_merged returns the JSON object object with entries set in it,
// replacing its entries of the same name.
pub fn json_merged(object jinja.Value, entries map[string]jinja.Value) jinja.Value {
	mut m := jinja.new_value_map()
	for key in json_keys(object) {
		m.insert(jinja.from_str(key), json_get(object, key))
	}
	for k, v in entries {
		m.insert(jinja.from_str(k), v)
	}
	return jinja.from_map(m)
}

// json_get returns the member key of a JSON object, or jinja.none_value
// when it has none.
pub fn json_get(object jinja.Value, key string) jinja.Value {
	if object.kind() != .map {
		return jinja.none_value
	}
	return object.get_item(jinja.from_str(key)) or { jinja.none_value }
}

// json_has reports whether a JSON object has the member key.
pub fn json_has(object jinja.Value, key string) bool {
	return key in json_keys(object)
}

// json_keys returns the names of a JSON object's members.
pub fn json_keys(object jinja.Value) []string {
	if object.kind() != .map {
		return []
	}
	mut out := []string{}
	mut it := object.try_iter() or { return out }
	for {
		key := it.next() or { break }
		out << key.as_str() or { continue }
	}
	return out
}

// json_items returns the items of a JSON list, or none for another value.
pub fn json_items(list jinja.Value) []jinja.Value {
	if list.kind() != .seq {
		return []
	}
	mut out := []jinja.Value{}
	mut it := list.try_iter() or { return out }
	for {
		out << it.next() or { break }
	}
	return out
}

// json_text returns a JSON string as itself, and another value as JSON
// writes it, such as the number 42 as 42: a document's key, as an
// engine's answer holds it, as text.
pub fn json_text(v jinja.Value) string {
	if text := v.as_str() {
		return text
	}
	return jinja.marshal(v) or { '' }
}

// json_int returns a JSON number as an integer, or none for another
// value.
pub fn json_int(v jinja.Value) ?i64 {
	if !v.is_number() {
		return none
	}
	return v.as_i64()
}
