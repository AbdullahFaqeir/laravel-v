module routing

enum Kind {
	literal
	parameter
	optional
	wildcard
}

struct Segment {
	kind Kind
	text string // a literal's text, or a parameter's name
}

fn is_name(s string) bool {
	if s == '' || s[0].is_digit() {
		return false
	}
	return s.bytes().all(it.is_letter() || it.is_digit() || it == `_`)
}

// parse_segment reads one segment of a route's path: `users`, `{user}`,
// `{year?}`, `{path...}` or `{post:slug}`. It returns the parameter's name
// (or the literal text), the field after a colon, and the kind.
fn parse_segment(part string) !(string, string, Kind) {
	if part == '' {
		return error("a path can't have an empty segment")
	}
	if !part.contains('{') && !part.contains('}') {
		return part, '', Kind.literal
	}
	if !part.starts_with('{') || !part.ends_with('}') {
		return error('"${part}" mixes text and a parameter: a parameter fills a whole segment, as in /users/{user}')
	}
	mut name := part[1..part.len - 1]
	mut kind := Kind.parameter
	if name.ends_with('?') {
		name = name[..name.len - 1]
		kind = .optional
	} else if name.ends_with('...') {
		name = name[..name.len - 3]
		kind = .wildcard
	}
	mut field := ''
	if name.contains(':') {
		field = name.all_after(':')
		name = name.all_before(':')
		if kind == .wildcard || !is_name(field) {
			return bad_parameter(part)
		}
	}
	if !is_name(name) {
		return bad_parameter(part)
	}
	return name, field, kind
}

fn bad_parameter(part string) IError {
	return error('"${part}" isn\'t a parameter: write {name}, {name?}, {name...}, or {name:field}, where name and field have letters, digits, and underscores')
}

// expand returns the paths a route's URI stands for, most segments first,
// and its parameters' names. A URI with optional parameters is one path
// for each form: /posts/{post?} is /posts/{post} and /posts.
fn expand(uri string) !([][]Segment, []string) {
	if uri.contains(' ') || uri.contains('\t') {
		return error("a route's path can't contain spaces")
	}
	if uri == '/' {
		return [[]Segment{}], []string{}
	}
	parts := uri.trim_string_left('/').split('/')
	mut segments := []Segment{}
	mut params := []string{}
	mut required := parts.len
	for i, part in parts {
		name, _, kind := parse_segment(part)!
		if kind == .optional {
			if i < required {
				required = i
			}
		} else if required < parts.len {
			return error('only the last parameters of a path may be optional, and "${part}" follows one')
		} else if kind == .wildcard && i < parts.len - 1 {
			return error('"${part}" matches the rest of the path, so it must come last')
		}
		if kind != .literal {
			if name in params {
				return error('the parameter "${name}" appears twice')
			}
			params << name
		}
		segments << Segment{
			kind: if kind == .optional { Kind.parameter } else { kind }
			text: name
		}
	}
	mut paths := [][]Segment{}
	lowest := if required > 1 { required } else { 1 }
	for n := segments.len; n >= lowest; n-- {
		paths << segments[..n].clone()
	}
	if required == 0 {
		paths << []Segment{}
	}
	return paths, params
}

// Relation is how the requests two patterns match relate, as Go's
// http.ServeMux defines it.
enum Relation {
	equivalent    // both match the same requests
	more_general  // the first matches everything the second does, and more
	more_specific // the first matches only some of what the second does
	disjoint      // no request matches both
	overlaps      // some requests match both, and neither is more specific
}

fn compare_segments(a Segment, b Segment) Relation {
	if a.kind == .wildcard && b.kind == .wildcard {
		return .equivalent
	}
	if a.kind == .wildcard {
		return .more_general
	}
	if b.kind == .wildcard {
		return .more_specific
	}
	if a.kind == .parameter && b.kind == .parameter {
		return .equivalent
	}
	if a.kind == .parameter {
		return .more_general
	}
	if b.kind == .parameter {
		return .more_specific
	}
	return if a.text == b.text { Relation.equivalent } else { Relation.disjoint }
}

fn inverse(r Relation) Relation {
	return match r {
		.more_general { Relation.more_specific }
		.more_specific { Relation.more_general }
		else { r }
	}
}

// combine gives the relation of two patterns from the relations of two
// parts of them.
fn combine(r1 Relation, r2 Relation) Relation {
	match r1 {
		.equivalent {
			return r2
		}
		.disjoint {
			return .disjoint
		}
		.overlaps {
			return if r2 == .disjoint { Relation.disjoint } else { Relation.overlaps }
		}
		.more_general, .more_specific {
			if r2 == .equivalent {
				return r1
			}
			if r2 == inverse(r1) {
				return .overlaps
			}
			return r2
		}
	}
}

fn compare_paths(a []Segment, b []Segment) Relation {
	a_multi := a.len > 0 && a[a.len - 1].kind == .wildcard
	b_multi := b.len > 0 && b[b.len - 1].kind == .wildcard
	if a.len != b.len && !a_multi && !b_multi {
		return .disjoint
	}
	mut rel := Relation.equivalent
	shared := if a.len < b.len { a.len } else { b.len }
	for i in 0 .. shared {
		rel = combine(rel, compare_segments(a[i], b[i]))
		if rel == .disjoint {
			return rel
		}
	}
	if a.len == b.len {
		return rel
	}
	// The shorter pattern must end in a wildcard, which covers the rest of
	// the longer one.
	if a.len < b.len && a_multi {
		return combine(rel, .more_general)
	}
	if b.len < a.len && b_multi {
		return combine(rel, .more_specific)
	}
	return .disjoint
}

// compare_methods relates two methods; '' answers every method, and GET
// also answers HEAD.
fn compare_methods(a string, b string) Relation {
	if a == b {
		return .equivalent
	}
	if a == '' {
		return .more_general
	}
	if b == '' {
		return .more_specific
	}
	if a == 'GET' && b == 'HEAD' {
		return .more_general
	}
	if b == 'GET' && a == 'HEAD' {
		return .more_specific
	}
	return .disjoint
}

fn match_segments(segments []Segment, parts []string) ?map[string]string {
	multi := segments.len > 0 && segments[segments.len - 1].kind == .wildcard
	if multi {
		if parts.len < segments.len {
			return none
		}
	} else if parts.len != segments.len {
		return none
	}
	mut params := map[string]string{}
	for i, s in segments {
		match s.kind {
			.literal {
				if s.text != parts[i] {
					return none
				}
			}
			.wildcard {
				params[s.text] = parts[i..].join('/')
			}
			else {
				if parts[i] == '' {
					return none
				}
				params[s.text] = parts[i]
			}
		}
	}
	return params
}

fn uri_of(segments []Segment) string {
	if segments.len == 0 {
		return '/'
	}
	return '/' + segments.map(match it.kind {
		.literal { it.text }
		.wildcard { '{${it.text}...}' }
		else { '{${it.text}}' }
	}).join('/')
}
