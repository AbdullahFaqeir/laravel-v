module routing

import regex
import sync

// Constraint decides whether a route parameter's value fits. A value that
// doesn't is a 404, before the route's middleware and handler run.
pub type Constraint = fn (value string) bool

// number accepts digits: 42.
pub fn number(value string) bool {
	return value != '' && value.bytes().all(it.is_digit())
}

// alpha accepts letters: taylor.
pub fn alpha(value string) bool {
	return value != '' && value.bytes().all(it.is_letter())
}

// alpha_numeric accepts letters and digits: abc123.
pub fn alpha_numeric(value string) bool {
	return value != '' && value.bytes().all(it.is_letter() || it.is_digit())
}

// uuid accepts a UUID: 9b1deb4d-3b7d-4bad-9bdd-2b0d7b3dcb6d.
pub fn uuid(value string) bool {
	if value.len != 36 {
		return false
	}
	for i, ch in value.bytes() {
		if i in [8, 13, 18, 23] {
			if ch != `-` {
				return false
			}
		} else if !ch.is_hex_digit() {
			return false
		}
	}
	return true
}

// ulid accepts a ULID: 01ARZ3NDEKTSV4RRFFQ69G5FAV.
pub fn ulid(value string) bool {
	if value.len != 26 || value[0] < `0` || value[0] > `7` {
		return false
	}
	for ch in value.to_lower().bytes() {
		if !(ch.is_digit() || (ch >= `a` && ch <= `z` && ch !in [`i`, `l`, `o`, `u`])) {
			return false
		}
	}
	return true
}

// in_list accepts only the values you list.
pub fn in_list(values ...string) Constraint {
	allowed := values.clone()
	return fn [allowed] (value string) bool {
		return value in allowed
	}
}

@[heap]
struct Matcher {
mut:
	mu &sync.Mutex = sync.new_mutex()
	re regex.RE
}

// matches accepts text that the regular expression matches as a whole. It
// panics on a pattern that doesn't compile, when you register the route.
pub fn matches(pattern string) Constraint {
	compiled := regex.regex_opt(pattern) or { panic('routing.matches: ${pattern}: ${err}') }
	mut m := &Matcher{
		re: compiled
	}
	// A compiled expression keeps state while it matches, so requests on
	// different threads take turns.
	return fn [mut m] (value string) bool {
		m.mu.lock()
		start, end := m.re.match_string(value)
		m.mu.unlock()
		return start == 0 && end == value.len
	}
}
