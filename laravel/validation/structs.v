module validation

// A RuleGroupEntry holds the rules that one struct's rules method gives a
// pattern, such as street or artists.*.
struct RuleGroupEntry {
	// base is the path of the struct whose rules method gave the rules,
	// such as items, 2.
	base []string
	// optional holds the depths of pointers, lists and maps on the way to
	// base, with defaults_from_target, so a nested struct the input leaves
	// out skips presence rules but still checks its defaults.
	optional []int
	// pattern is the rule's key from base, such as street or tags.*.
	pattern string
	rules   []Rule
}

struct ScopedText {
	base    []string
	pattern string
	text    string
}

// gather_value walks a bound struct and gathers the rules of every
// embedded and nested struct in it, behind pointers and options, in
// Sometimes the input has, in lists and in maps, so their rules can look
// at bound values with rule.when.
fn (mut r Run) gather_value(start Ref, base []string, optional_in []int, mut seen map[voidptr]bool) ! {
	mut v := start
	mut optional := optional_in.clone()
	depth := base.len
	mut crossed_ptr := false
	mut tracked := []voidptr{}
	defer {
		for p in tracked {
			seen.delete(p)
		}
	}
	for {
		if !v.is_valid() || v.is_value {
			return
		}
		match v.shape.kind {
			.pointer {
				target := v.shape.deref(v.ptr)
				if isnil(target) {
					return
				}
				if seen[target] {
					return
				}
				seen[target] = true
				tracked << target
				v = Ref{
					ptr:   target
					shape: v.shape.elem
				}
				crossed_ptr = true
				continue
			}
			.option {
				copy := v.shape.deref(v.ptr)
				if isnil(copy) {
					return
				}
				v = Ref{
					ptr:   copy
					shape: v.shape.elem
				}
				crossed_ptr = true
				continue
			}
			.sometimes {
				if !unsafe { *(&bool(at(v.ptr, v.shape.present_offset))) } {
					return
				}
				v = Ref{
					ptr:   v.ptr
					shape: v.shape.elem
				}
				continue
			}
			else {}
		}
		break
	}
	if crossed_ptr && depth > 0 && r.defaults_from_target {
		optional << depth
	}
	if base.len > 0 && pointer_of(base) in r.invalid_inputs {
		return
	}
	s := v.shape
	match s.kind {
		.list {
			mut elem_opt := optional.clone()
			if depth > 0 && r.defaults_from_target && depth !in elem_opt {
				elem_opt << depth
			}
			mut keys := []string{}
			if r.has_data {
				node, _ := lookup_segments(r.data, base)
				keys = keys_of(node)
			}
			n := v.len()
			for i in 0 .. n {
				key := if keys.len == n { keys[i] } else { i.str() }
				mut next := base.clone()
				next << key
				r.gather_value(v.index(i), next, elem_opt, mut seen)!
			}
		}
		.array {
			mut elem_opt := optional.clone()
			if depth > 0 && r.defaults_from_target && depth !in elem_opt {
				elem_opt << depth
			}
			mut keys := []string{}
			if r.has_data {
				node, _ := lookup_segments(r.data, base)
				keys = array_keys(keys_of(node), s.len)
			} else {
				keys = array_keys([]string{}, s.len)
			}
			for i in 0 .. s.len {
				mut next := base.clone()
				next << keys[i]
				r.gather_value(v.index(i), next, elem_opt, mut seen)!
			}
		}
		.dict {
			mut elem_opt := optional.clone()
			if depth > 0 && r.defaults_from_target && depth !in elem_opt {
				elem_opt << depth
			}
			mut keys := s.map_keys(v.ptr)
			keys.sort()
			for key in keys {
				mut next := base.clone()
				next << key
				r.gather_value(Ref{
					ptr:   s.map_at(v.ptr, key)
					shape: s.elem
				}, next, elem_opt, mut seen)!
			}
		}
		.structure {
			if base.len > 0 {
				rs, ok := r.rules_of(v.ptr, s)!
				if ok {
					r.add_rules(base, optional, rs, none)
				}
			}
			r.gather_embedded_value(v, base, optional, none, mut seen)!
			for field in s.named {
				mut next := base.clone()
				next << field.name
				r.gather_value(Ref{
					ptr:   at(v.ptr, field.offset)
					shape: field.shape
				}, next, optional, mut seen)!
			}
		}
		else {}
	}
}

// gather_embedded_value runs the rules of each struct embedded in v at
// base on the fields it owns, those that no field of the outer struct
// hides.
fn (mut r Run) gather_embedded_value(v Ref, base []string, optional []int, allowed ?map[string]bool, mut seen map[voidptr]bool) ! {
	s := v.shape
	for field in s.fields {
		if !field.embed || field.shape.kind != .structure {
			continue
		}
		ev := Ref{
			ptr:   at(v.ptr, field.offset)
			shape: field.shape
		}
		embed_allowed := owned_field_names(s.named, field.position, allowed)
		rs, ok := r.rules_of(ev.ptr, ev.shape)!
		if ok {
			r.add_rules(base, optional, rs, embed_allowed)
		}
		r.gather_embedded_value(ev, base, optional, embed_allowed, mut seen)!
	}
}

// owned_field_names returns the input names of the fields that come from
// the embedded struct at embed_index and that no other field hides, within
// allowed when it is given.
fn owned_field_names(named []NamedField, embed_index int, allowed ?map[string]bool) map[string]bool {
	mut owned := map[string]bool{}
	for field in named {
		if field.index.len > 1 && field.index[0] == embed_index {
			if a := allowed {
				if !a[field.name] {
					continue
				}
			}
			owned[field.name] = true
		}
	}
	return owned
}

// rules_of runs a struct's own rules method: one the struct declares, not
// one an embedded struct lends it, or one the resolver supports.
fn (mut r Run) rules_of(ptr voidptr, s &Shape) !(Rules, bool) {
	if s.is_ruled && s.own_rules {
		return s.rules(ptr), true
	}
	if resolver := r.resolver {
		if resolver.supports_rules(s) {
			return resolver.resolve_rules(ptr, s)!, true
		}
	}
	return Rules{}, false
}

// check_schema checks every struct reachable from t: a Sometimes must be
// a struct's field, input names must not hold path syntax, and no two
// fields may share an input name.
fn (mut r Run) check_schema(t &Shape, allow_sometimes bool, nested bool, mut seen map[int]bool) {
	if isnil(t) {
		return
	}
	match t.kind {
		.sometimes {
			if !allow_sometimes {
				panic('validation: ${t.name} can only be used as a struct field')
			}
			r.check_schema(t.elem, false, true, mut seen)
		}
		.pointer, .option {
			r.check_schema(t.elem, false, nested, mut seen)
		}
		.list, .array, .dict {
			r.check_schema(t.elem, false, true, mut seen)
		}
		.structure {
			if seen[t.idx] {
				return
			}
			seen[t.idx] = true
			if dup := duplicate_name(t) {
				panic('validation: struct ${t.name} has more than one field named ${dup} in input; rename one or mark it @[json: \'-\']')
			}
			for field in t.fields {
				if field.embed {
					r.check_schema(field.shape, false, true, mut seen)
				}
			}
			for field in t.named {
				if field.name.contains('.') || field.name == '*' {
					panic('validation: the input name "${field.name}" in ${t.name} holds path syntax; use a name without dots or a literal *')
				}
				r.check_schema(field.shape, true, true, mut seen)
			}
		}
		else {}
	}
}

// add_rules adds the rules, labels and messages of rs at base. With
// allowed, only patterns whose first step is allowed are added, leaving
// out fields an outer struct hides.
fn (mut r Run) add_rules(base []string, optional []int, rs Rules, allowed ?map[string]bool) {
	mut keys := rs.fields.keys()
	keys.sort()
	for key in keys {
		if a := allowed {
			if !a[key.all_before('.')] {
				continue
			}
		}
		r.groups << RuleGroupEntry{
			base:     base.clone()
			optional: optional.clone()
			pattern:  key
			rules:    rs.fields[key] or { []Rule{} }
		}
	}
	mut label_keys := rs.labels.keys()
	label_keys.sort()
	for key in label_keys {
		if a := allowed {
			if !a[key.all_before('.')] {
				continue
			}
		}
		r.labels << ScopedText{
			base:    base.clone()
			pattern: key
			text:    rs.labels[key] or { '' }
		}
	}
	mut invalid_keys := rs.invalid.keys()
	invalid_keys.sort()
	for key in invalid_keys {
		if a := allowed {
			if !a[key.all_before('.')] {
				continue
			}
		}
		r.invalid_msgs << ScopedText{
			base:    base.clone()
			pattern: key
			text:    rs.invalid[key] or { '' }
		}
	}
}
