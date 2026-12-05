module session

import json2

// The Go port's internal/dot: values under dot paths.

fn dot_get(data json2.Any, path string) ?json2.Any {
	mut current := data
	for segment in path.split('.') {
		if current is map[string]json2.Any {
			current = current[segment] or { return none }
		} else if current is []json2.Any {
			if segment == '' || !segment.bytes().all(it.is_digit()) {
				return none
			}
			index := segment.int()
			if index < 0 || index >= current.len {
				return none
			}
			current = current[index]
		} else {
			return none
		}
	}
	return current
}

fn dot_set(mut data map[string]json2.Any, path string, v json2.Any) {
	segments := path.split('.')
	if segments.len == 1 {
		data[path] = v
		return
	}
	first := segments[0]
	mut next := map[string]json2.Any{}
	if existing := data[first] {
		if existing is map[string]json2.Any {
			next = existing.clone()
		}
	}
	dot_set(mut next, segments[1..].join('.'), v)
	data[first] = json2.Any(next)
}

fn dot_forget(mut data map[string]json2.Any, path string) {
	if path == '' {
		return
	}
	segments := path.split('.')
	if segments.len == 1 {
		data.delete(path)
		return
	}
	first := segments[0]
	if existing := data[first] {
		if existing is map[string]json2.Any {
			mut next := existing.clone()
			dot_forget(mut next, segments[1..].join('.'))
			data[first] = json2.Any(next)
		} else if existing is []json2.Any {
			data[first] = json2.Any(forget_in_list(existing, segments[1..]))
		}
	}
}

fn forget_in_list(list []json2.Any, segments []string) []json2.Any {
	seg := segments[0]
	if seg == '' || !seg.bytes().all(it.is_digit()) {
		return list
	}
	index := seg.int()
	if index < 0 || index >= list.len {
		return list
	}
	mut out := list.clone()
	if segments.len == 1 {
		// As in Go, a list keeps its length: the item becomes null.
		out[index] = json2.Any(json2.null)
		return out
	}
	item := out[index]
	if item is map[string]json2.Any {
		mut next := item.clone()
		dot_forget(mut next, segments[1..].join('.'))
		out[index] = json2.Any(next)
	} else if item is []json2.Any {
		out[index] = json2.Any(forget_in_list(item, segments[1..]))
	}
	return out
}
