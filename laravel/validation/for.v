module validation

// FieldRules holds the rules, label and type-mismatch message of one
// field. rule.field builds it.
pub struct FieldRules {
mut:
	path         string
	ptr          voidptr
	typ          int
	type_name    string
	rules        []Rule
	label_text   string
	invalid_text string
}

// field_rules ties rules to the field ptr points to; rule.field calls it.
pub fn field_rules[T](ptr &T, rules []Rule) FieldRules {
	return FieldRules{
		ptr:       voidptr(ptr)
		typ:       typeof[T]().idx
		type_name: typeof[T]().name
		rules:     rules
	}
}

// field_rules_named ties rules to the field at path, its input name or a
// dot path through structs the form holds by value; rule.field_named calls
// it. V can't take the address of an option field, so an option field
// takes its rules by name.
pub fn field_rules_named(path string, rules []Rule) FieldRules {
	return FieldRules{
		path:  path
		rules: rules
	}
}

// label sets the name the field goes by in messages, for :attribute (and
// for :other or :date when another field compares with this one).
pub fn (f FieldRules) label(label string) FieldRules {
	return FieldRules{
		...f
		label_text: label
	}
}

// invalid sets the message for input that doesn't fit the field's type,
// such as words for an int field. Rule failures keep their own messages.
pub fn (f FieldRules) invalid(message string) FieldRules {
	return FieldRules{
		...f
		invalid_text: message
	}
}

// RuleGroup is a rule that stands for other rules, such as rule.when.
pub interface RuleGroup {
	unwrap_rules() []Rule
}

// EachRules is a rule that applies its rules to each item of a list or
// map, such as rule.each.
pub interface EachRules {
	each_spec() ([]Rule, string, string)
}

// FieldResolver is a rule that names another field of the struct by
// pointer, such as rule.after(&f.starts_on). rules_for resolves the pointer to
// the field's path.
pub interface FieldResolver {
	resolve_field(resolve fn (voidptr, int, string) string) Rule
}

// rules_for builds the Rules of a struct, resolving the pointer of each
// FieldRules to the field's path by its input name:
//
//	fn (f &StorePost) rules() validation.Rules {
//		return validation.rules_for(f,
//			rule.field(&f.title, rule.required, rule.max(255)),
//			rule.field(&f.body, rule.required))
//	}
//
// rules_for panics when a pointer doesn't lead to a field of the struct (or
// leads through a pointer or option field), or when rule.each is given
// a field that is not a list, array or map.
pub fn rules_for[S](target &S, fields ...FieldRules) Rules {
	if isnil(target) {
		panic('validation: rules_for needs a struct, not nil')
	}
	return for_target(target_of(target), ...fields)
}

fn for_target(t Target, fields ...FieldRules) Rules {
	if !t.is_valid() {
		panic('validation: rules_for needs a struct')
	}
	mut idx := index_fields(t)
	mut rs := Rules{
		set:   true
		owner: t.shape.idx
	}
	for entry in fields {
		info := if entry.path != '' {
			idx.lookup_path(entry.path)
		} else {
			idx.lookup(entry.ptr, entry.typ, entry.type_name)
		}
		if entry.label_text != '' {
			rs.labels[info.path] = entry.label_text
		}
		if entry.invalid_text != '' {
			rs.invalid[info.path] = entry.invalid_text
		}
		add_field_rules(mut rs, idx, info.path, info.typ, entry.rules)
	}
	return rs
}

fn add_field_rules(mut rs Rules, idx &FieldIndex, path string, field_type &Shape, list []Rule) {
	for item in list {
		if item is RuleGroup {
			add_field_rules(mut rs, idx, path, field_type, item.unwrap_rules())
			continue
		}
		if item is EachRules {
			elem_type := element_type(idx.root, path, field_type)
			item_path := path + '.*'
			item_rules, label, invalid := item.each_spec()
			if label != '' {
				rs.labels[item_path] = label
			}
			if invalid != '' {
				rs.invalid[item_path] = invalid
			}
			add_field_rules(mut rs, idx, item_path, elem_type, item_rules)
			continue
		}
		mut r := item
		if item is FieldResolver {
			r = item.resolve_field(fn [idx] (ptr voidptr, typ int, type_name string) string {
				return idx.lookup(ptr, typ, type_name).path
			})
		}
		if path !in rs.fields {
			rs.fields[path] = []Rule{}
		}
		rs.fields[path] << r
	}
}

fn element_type(root &Shape, path string, t &Shape) &Shape {
	if isnil(t) {
		return unsafe { nil }
	}
	u := t.unwrap()
	match u.kind {
		.list, .array, .dict { return u.elem }
		.dynamic, .iface { return unsafe { nil } }
		else {}
	}
	panic('validation: rule.each on ${root.name}.${path} needs a list, an array or a map, not ${t.name}')
}

struct FieldKey {
	addr voidptr
	typ  int
}

struct FieldInfo {
	path           string
	typ            &Shape = unsafe { nil }
	ambiguous_name string
}

struct PointerRange {
	start voidptr
	end   voidptr
	field string
	elem  string
}

@[heap]
struct FieldIndex {
mut:
	root           &Shape = unsafe { nil }
	base_start     voidptr
	base_end       voidptr
	by_key         map[string]FieldInfo
	ambiguous      map[string]bool
	pointers       []PointerRange
	scalar_structs []PointerRange
}

fn field_key(addr voidptr, typ int) string {
	return '${u64(addr)}:${typ}'
}

fn index_fields(t Target) &FieldIndex {
	mut idx := &FieldIndex{
		root:       t.shape
		base_start: t.ptr
		base_end:   at(t.ptr, t.shape.size)
	}
	idx.walk(t.ptr, t.shape, '', '')
	return idx
}

fn (mut idx FieldIndex) walk(ptr voidptr, s &Shape, prefix string, ambiguous_parent string) {
	for f in s.named {
		fv := at(ptr, f.offset)
		path := join(prefix, f.name)
		mut ambiguous_name := ambiguous_parent
		if f.name.contains('.') || f.name == '*' {
			ambiguous_name = f.name
		}
		// V reports a field's type by one index through a comptime
		// selector and, for an alias, by another through a plain pointer,
		// so the field answers to both.
		mut types := [f.shape.idx]
		if f.typ != 0 && f.typ != f.shape.idx {
			types << f.typ
		}
		for typ in types {
			key := field_key(fv, typ)
			if key in idx.by_key {
				idx.ambiguous[key] = true
			} else {
				idx.by_key[key] = FieldInfo{
					path:           path
					typ:            f.shape
					ambiguous_name: ambiguous_name
				}
			}
		}
		// A pointer to a struct that isn't nil is noted, so pointing into
		// it fails with a clear message.
		if f.shape.kind == .pointer && f.shape.elem.kind == .structure {
			target := f.shape.deref(fv)
			if !isnil(target) {
				idx.pointers << PointerRange{
					start: target
					end:   at(target, f.shape.elem.size)
					field: path
					elem:  f.shape.elem.name
				}
			}
		}
		// Structs held by value are walked, so &f.shipping.country
		// resolves. A time, a date or a decimal is one value, not fields.
		if f.shape.kind == .structure {
			idx.walk(fv, f.shape, path, ambiguous_name)
		} else if f.shape.kind in [.timestamp, .civil_date, .decimal] {
			idx.scalar_structs << PointerRange{
				start: fv
				end:   at(fv, f.shape.size)
				field: path
				elem:  f.shape.name
			}
		}
	}
}

fn (idx &FieldIndex) lookup(ptr voidptr, typ int, type_name string) FieldInfo {
	if isnil(ptr) {
		panic('validation: a field of ${idx.root.name} cannot be nil')
	}
	key := field_key(ptr, typ)
	if idx.ambiguous[key] {
		panic('validation: a field pointer of type &${type_name} on ${idx.root.name} is ambiguous (more than one empty field shares its address)')
	}
	if info := idx.by_key[key] {
		if info.ambiguous_name != '' {
			panic('validation: the input name "${info.ambiguous_name}" in ${idx.root.name}.${info.path} holds path syntax; use a name without dots or a literal *')
		}
		return info
	}
	addr := u64(ptr)
	for pr in idx.pointers {
		if addr >= u64(pr.start) && addr < u64(pr.end) {
			panic('validation: cannot reach a field through the pointer field ${idx.root.name}.${pr.field}; give ${pr.elem} rules of its own or guard with rule.when')
		}
	}
	for sr in idx.scalar_structs {
		if addr >= u64(sr.start) && addr < u64(sr.end) {
			panic('validation: cannot reach inside the field ${idx.root.name}.${sr.field} (${sr.elem}); validate ${idx.root.name}.${sr.field} itself')
		}
	}
	if addr >= u64(idx.base_start) && addr < u64(idx.base_end) {
		panic('validation: a field pointer of type &${type_name} on ${idx.root.name} leads to a field marked @[skip] or @[json: \'-\']')
	}
	panic('validation: a field pointer of type &${type_name} doesn\'t lead to a field of ${idx.root.name} (give rules_for pointers to fields of the struct it gets)')
}

// lookup_path finds a field by its input name, or a dot path through
// structs held by value.
fn (idx &FieldIndex) lookup_path(path string) FieldInfo {
	mut s := idx.root
	mut typ := &Shape(unsafe { nil })
	for i, segment in path.split('.') {
		if i > 0 {
			if isnil(typ) || typ.kind != .structure {
				panic('validation: ${path} doesn\'t name a field of ${idx.root.name}: ${typ.name} holds no fields by value')
			}
			s = typ
		}
		field := s.field_named(segment) or {
			panic('validation: ${path} doesn\'t name a field of ${idx.root.name}')
		}
		typ = field.shape
	}
	return FieldInfo{
		path: path
		typ:  typ
	}
}

// matches_scoped_pattern reports whether path segments match a rule's base
// followed by its pattern, a * matching any one step.
fn matches_scoped_pattern(base []string, pattern string, segments []string) bool {
	pat_segs := if pattern != '' { pattern.split('.') } else { []string{} }
	if base.len + pat_segs.len != segments.len {
		return false
	}
	for i, b in base {
		if b != segments[i] {
			return false
		}
	}
	for i, p in pat_segs {
		if p != '*' && p != segments[base.len + i] {
			return false
		}
	}
	return true
}
