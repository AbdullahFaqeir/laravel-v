module validation

import time
import laravel.date
import laravel.numeric

// Ref is a place in a struct, as Go's reflect.Value is: where a value
// lives and its type. A Ref inside a Value field holds the value itself.
pub struct Ref {
pub:
	ptr      voidptr
	shape    &Shape = unsafe { nil }
	is_value bool
	value    Value = null
}

// ref_of returns a Ref to the value p points to.
pub fn ref_of[T](p &T) Ref {
	return Ref{
		ptr:   voidptr(p)
		shape: shape_of[T]()
	}
}

// is_valid reports whether the Ref leads anywhere.
pub fn (r Ref) is_valid() bool {
	return r.is_value || (!isnil(r.ptr) && !isnil(r.shape))
}

fn (r Ref) is_sequence() bool {
	if r.is_value {
		return r.value is []Value
	}
	return r.is_valid() && (r.shape.kind == .list || r.shape.kind == .array)
}

fn (r Ref) len() int {
	if r.is_value {
		return match r.value {
			[]Value { r.value.len }
			map[string]Value { r.value.len }
			else { 0 }
		}
	}
	return match r.shape.kind {
		.list { r.shape.list_len(r.ptr) }
		.array { r.shape.len }
		.dict { r.shape.map_keys(r.ptr).len }
		else { 0 }
	}
}

fn (r Ref) index(i int) Ref {
	if r.is_value {
		if r.value is []Value {
			return value_ref(r.value[i])
		}
		return Ref{}
	}
	return match r.shape.kind {
		.list {
			Ref{
				ptr:   r.shape.list_at(r.ptr, i)
				shape: r.shape.elem
			}
		}
		.array {
			Ref{
				ptr:   at(r.ptr, i * r.shape.elem.size)
				shape: r.shape.elem
			}
		}
		else {
			Ref{}
		}
	}
}

fn value_ref(v Value) Ref {
	return Ref{
		is_value: true
		value:    v
	}
}

// A Part is one step of a field's place among the struct's fields: a
// field's position, a list item's index or a map key.
struct Part {
	number i64
	text   string
	is_text bool
}

// A Place is where a path leads in a type.
struct Place {
mut:
	// typ is the type at the end, nil when it isn't known, as below a
	// Value field.
	typ &Shape = unsafe { nil }
	// key holds the place of each step among the struct's fields.
	key []Part
	// stars are the steps that stand for a list item or a map entry, as
	// a * would in a rule's key.
	stars []string
	// sometimes holds how many steps lead to each Sometimes on the way.
	sometimes []int
	// transform is the field's transform, lowercase or uppercase.
	transform string
}

// walk follows a dot path through a type, a * standing for any index or
// key, and reports whether the type has the path at all.
fn walk(t &Shape, path string) (Place, bool) {
	return walk_segments(t, path.split('.'))
}

// walk_segments follows exact steps through a type, so a map key with dots
// stays one step.
fn walk_segments(start &Shape, segments []string) (Place, bool) {
	mut p := Place{}
	mut t := unsafe { start }
	mut depth := 0
	for segment in segments {
		if isnil(t) {
			p.key << Part{
				text:    segment
				is_text: true
			}
			continue
		}
		t = t.unwrap()
		depth++
		match t.kind {
			.structure {
				field := t.field_named(segment) or { return p, false }
				for index in field.index {
					p.key << Part{
						number: index
					}
				}
				p.transform = field.transform
				t = field.shape
				if t.kind == .sometimes {
					p.sometimes << depth
				}
			}
			.list, .array {
				index := atoi(segment)
				if segment != '*' && (index == none || (index or { 0 }) < 0) {
					return p, false
				}
				p.key << Part{
					number: index or { 0 }
				}
				p.stars << segment
				t = t.elem
			}
			.dict {
				p.key << Part{
					text:    segment
					is_text: true
				}
				p.stars << segment
				t = t.elem
			}
			.dynamic, .iface {
				p.key << Part{
					text:    segment
					is_text: true
				}
				t = unsafe { nil }
			}
			else {
				return p, false
			}
		}
	}
	if !isnil(t) {
		t = t.unwrap()
	}
	p.typ = t
	return p, true
}

fn compare_keys(a []Part, b []Part) int {
	n := if a.len < b.len { a.len } else { b.len }
	for i in 0 .. n {
		x, y := a[i], b[i]
		if x.is_text != y.is_text {
			return if x.is_text { 1 } else { -1 }
		}
		if x.is_text {
			c := compare_strings(x.text, y.text)
			if c != 0 {
				return c
			}
		} else if x.number != y.number {
			return if x.number < y.number { -1 } else { 1 }
		}
	}
	return if a.len < b.len {
		-1
	} else if a.len > b.len {
		1
	} else {
		0
	}
}

// A Match is a field that a pattern names in the input or the struct.
struct Match {
	base     []string
	segments []string
	path     string
	pointer  string
	value    Value = null
	present  bool
	left_out bool
	// stars are the steps the pattern's wildcards stood for.
	stars []string
}

struct Visit {
	data      Value = null
	target    Ref
	present   bool
	left_out  bool
	depth     int
	path      []string
	stars     []string
}

// expand returns the fields that base followed by pattern names, a *
// standing for every item. Validating a struct alone, values and items
// come from the struct. Validating input, what the input has comes from
// the input and values from the struct; with defaults_from_target, the
// items of a list the input leaves out come from the struct, left out, so
// rules other than presence rules check them.
fn (mut r Run) expand(base []string, pattern string) []Match {
	pat_segs := if pattern != '' { pattern.split('.') } else { []string{} }
	total := base.len + pat_segs.len
	mut found := []Match{}
	mut stack := [
		Visit{
			data:    r.data
			target:  r.target
			present: true
		},
	]
	// The stack runs depth first in order: children are pushed in
	// reverse.
	for stack.len > 0 {
		v := stack.pop()
		if v.depth == total {
			ptr := pointer_of(v.path)
			val, leaf_present, leaf_left_out := r.leaf_value(ptr, v.data, v.target, v.present,
				v.left_out)
			found << Match{
				base:     base
				segments: v.path
				path:     v.path.join('.')
				pointer:  ptr
				value:    val
				present:  leaf_present
				left_out: leaf_left_out
				stars:    v.stars
			}
			continue
		}
		cur_target, absent_sometimes := unwrap_target(v.target)
		mut present := v.present
		mut left_out := v.left_out
		if !r.has_data && absent_sometimes {
			left_out = true
			present = false
		}
		mut segment := ''
		mut wildcard := false
		if v.depth < base.len {
			segment = base[v.depth]
		} else {
			segment = pat_segs[v.depth - base.len]
			wildcard = segment == '*'
		}
		if !wildcard {
			mut next_data := null
			mut data_ok := false
			if r.has_data {
				next_data, data_ok = child_of(v.data, segment)
			}
			next_target := target_child(cur_target, v.data, segment)
			mut next_present := present && data_ok
			if !r.has_data {
				next_present = present && !absent_sometimes && next_target.is_valid()
			}
			mut path := v.path.clone()
			path << segment
			stack << Visit{
				data:     next_data
				target:   next_target
				present:  next_present
				left_out: left_out
				depth:    v.depth + 1
				path:     path
				stars:    v.stars
			}
			continue
		}
		mut children := []Visit{}
		if !r.has_data {
			if !cur_target.is_valid() {
				continue
			}
			for key in target_keys(cur_target) {
				next_target := target_child(cur_target, null, key)
				mut path := v.path.clone()
				path << key
				mut stars := v.stars.clone()
				stars << key
				children << Visit{
					target:   next_target
					present:  present && !absent_sometimes
					left_out: left_out
					depth:    v.depth + 1
					path:     path
					stars:    stars
				}
			}
		} else {
			mut keys := keys_of(v.data)
			mut from_target := false
			if keys.len == 0 && v.data is Null && r.defaults_from_target && cur_target.is_valid() {
				if !(cur_target.kind() == .array && is_zero_ref(cur_target)) {
					t_keys := target_keys(cur_target)
					if t_keys.len > 0 {
						from_target = true
						for key in t_keys {
							next_target := target_child(cur_target, null, key)
							mut path := v.path.clone()
							path << key
							mut stars := v.stars.clone()
							stars << key
							children << Visit{
								target:   next_target
								left_out: true
								depth:    v.depth + 1
								path:     path
								stars:    stars
							}
						}
					}
				} else {
					continue
				}
			}
			if !from_target {
				if cur_target.is_valid() && cur_target.kind() == .array
					&& keys.len < cur_target.len() && all_index_keys(keys) {
					if is_list_node(v.data) || v.data is Null {
						keys = array_keys(keys, cur_target.len())
					}
				}
				for i, key in keys {
					next_data, data_ok := child_of(v.data, key)
					mut next_target := Ref{}
					if cur_target.is_sequence() && i < cur_target.len() && keys.len == cur_target.len() {
						next_target = cur_target.index(i)
					} else {
						next_target = target_child(cur_target, v.data, key)
					}
					mut path := v.path.clone()
					path << key
					mut stars := v.stars.clone()
					stars << key
					children << Visit{
						data:     next_data
						target:   next_target
						present:  present && data_ok
						left_out: left_out
						depth:    v.depth + 1
						path:     path
						stars:    stars
					}
				}
			}
		}
		for i := children.len - 1; i >= 0; i-- {
			stack << children[i]
		}
	}
	return found
}

// kind returns the Ref's kind of type; other for a value.
fn (r Ref) kind() ShapeKind {
	if r.is_value || isnil(r.shape) {
		return .other
	}
	return r.shape.kind
}

// leaf_value returns a field's value, whether it's present and whether it
// was left out.
fn (mut r Run) leaf_value(ptr string, data_node Value, target_node Ref, present bool, left_out bool) (Value, bool, bool) {
	if !r.has_data {
		cur, absent_sometimes := unwrap_target(target_node)
		if absent_sometimes {
			return null, false, true
		}
		if !present || !cur.is_valid() {
			return null, present, left_out
		}
		return direct_target_value(cur), true, left_out
	}
	if !present || data_node is Null {
		return null, present, left_out
	}
	if is_blank(data_node) {
		return data_node, true, left_out
	}
	if data_node is File || is_file_slice(data_node) {
		return data_node, true, left_out
	}
	if ptr != '' && r.has_invalid_under(ptr) {
		return data_node, true, left_out
	}
	cur, absent_sometimes := unwrap_target(target_node)
	if !absent_sometimes && cur.is_valid() {
		if cur.kind() == .structure && data_node is map[string]Value {
			return data_node, true, left_out
		}
		return value_of(cur), true, left_out
	}
	return data_node, true, left_out
}

// value_of returns what a Ref holds as a Value: a list or map item by
// item, a struct as an Object.
pub fn value_of(start Ref) Value {
	if start.is_value {
		return start.value
	}
	cur, _ := unwrap_target(start)
	if !cur.is_valid() {
		return null
	}
	if cur.is_value {
		return cur.value
	}
	s := cur.shape
	return match s.kind {
		.text, .signed, .unsigned, .float, .boolean, .timestamp, .civil_date, .decimal, .enumeration,
		.dynamic, .iface {
			if isnil(s.read) {
				null
			} else {
				s.read(cur.ptr)
			}
		}
		.list, .array {
			mut items := []Value{cap: cur.len()}
			for i in 0 .. cur.len() {
				items << value_of(cur.index(i))
			}
			Value(items)
		}
		.dict {
			mut items := map[string]Value{}
			for key in s.map_keys(cur.ptr) {
				items[key] = value_of(Ref{
					ptr:   s.map_at(cur.ptr, key)
					shape: s.elem
				})
			}
			Value(items)
		}
		.structure {
			Value(Object{
				shape: s
				ptr:   cur.ptr
			})
		}
		else {
			null
		}
	}
}

// direct_target_value returns what rules see validating a struct alone:
// an empty list or map and a zero time are null, so required fails and
// other rules skip them.
fn direct_target_value(cur Ref) Value {
	if !cur.is_value && (cur.shape.kind == .list || cur.shape.kind == .dict) && cur.len() == 0 {
		return null
	}
	val := value_of(cur)
	if val is time.Time && is_zero_time(val) {
		return null
	}
	if val is date.Date && val.is_zero() {
		return null
	}
	return val
}

// is_zero_time reports whether t is V's zero time.
fn is_zero_time(t time.Time) bool {
	return t.year == 0 && t.month == 0 && t.day == 0 && t.hour == 0 && t.minute == 0
		&& t.second == 0 && t.nanosecond == 0
}

// inspect_target walks the struct along segments, validating a struct
// alone, and returns the field's value, whether it's present and whether
// it was left out.
fn (r &Run) inspect_target(segments []string) (Value, bool, bool) {
	mut v := r.target
	for seg in segments {
		cur, absent_sometimes := unwrap_target(v)
		if absent_sometimes {
			return null, false, true
		}
		if !cur.is_valid() {
			return null, false, false
		}
		v = target_child(cur, null, seg)
		if !v.is_valid() {
			return null, false, false
		}
	}
	cur, absent_sometimes := unwrap_target(v)
	if absent_sometimes {
		return null, false, true
	}
	if !cur.is_valid() {
		return null, true, false
	}
	return direct_target_value(cur), true, false
}

// target_default_at returns the value the struct already holds at
// segments, with defaults_from_target: nothing for a zero field, a left out
// Sometimes, an empty pointer or option, blank text, an empty list or map,
// or a zero time.
fn (r &Run) target_default_at(segments []string) ?Value {
	if !r.target.is_valid() {
		return none
	}
	mut v := r.target
	mut data_node := r.data
	mut from_collection := false
	mut has_non_zero_array := false
	for i, seg in segments {
		cur, absent_sometimes := unwrap_target(v)
		if absent_sometimes || !cur.is_valid() {
			return none
		}
		if cur.kind() == .array && !is_zero_ref(cur) {
			has_non_zero_array = true
		}
		if i == segments.len - 1 {
			match cur.kind() {
				.list, .dict { from_collection = true }
				.array { from_collection = !is_zero_ref(cur) || has_non_zero_array }
				else {}
			}
		}
		v = target_child(cur, data_node, seg)
		if !v.is_valid() {
			return none
		}
		data_node, _ = child_of(data_node, seg)
	}
	mut explicit := from_collection
	if v.kind() == .sometimes {
		if !unsafe { *(&bool(at(v.ptr, v.shape.present_offset))) } {
			return none
		}
		v = Ref{
			ptr:   v.ptr
			shape: v.shape.elem
		}
		explicit = true
	}
	if !explicit && is_zero_ref(v) {
		return none
	}
	cur, absent_sometimes := unwrap_target(v)
	if absent_sometimes || !cur.is_valid() {
		return none
	}
	val := value_of(cur)
	match val {
		string {
			if trim_space(val) == '' {
				return none
			}
		}
		[]Value {
			if val.len == 0 {
				return none
			}
		}
		map[string]Value {
			if val.len == 0 {
				return none
			}
		}
		time.Time {
			if is_zero_time(val) {
				return none
			}
		}
		date.Date {
			if val.is_zero() {
				return none
			}
		}
		else {}
	}
	return val
}

// is_zero_ref reports whether a Ref holds its type's zero value.
fn is_zero_ref(r Ref) bool {
	if r.is_value {
		return r.value is Null
	}
	if !r.is_valid() {
		return true
	}
	s := r.shape
	match s.kind {
		.pointer, .option {
			return isnil(s.deref(r.ptr))
		}
		.sometimes {
			present := unsafe { *(&bool(at(r.ptr, s.present_offset))) }
			return !present && is_zero_ref(Ref{
				ptr:   r.ptr
				shape: s.elem
			})
		}
		.list, .dict {
			return r.len() == 0
		}
		.array {
			for i in 0 .. s.len {
				if !is_zero_ref(r.index(i)) {
					return false
				}
			}
			return true
		}
		.structure {
			for field in s.every_field() {
				if !is_zero_ref(Ref{
					ptr:   at(r.ptr, field.offset)
					shape: field.shape
				}) {
					return false
				}
			}
			return true
		}
		.text {
			return (s.read(r.ptr) as string) == ''
		}
		.signed, .unsigned, .float, .boolean, .enumeration {
			mut zero := true
			bytes := unsafe { &u8(r.ptr) }
			for i in 0 .. s.size {
				if unsafe { bytes[i] } != 0 {
					zero = false
					break
				}
			}
			return zero
		}
		.timestamp {
			t := s.read(r.ptr)
			return t is time.Time && is_zero_time(t)
		}
		.civil_date {
			d := s.read(r.ptr)
			return d is date.Date && d.is_zero()
		}
		.decimal {
			d := s.read(r.ptr)
			return d is numeric.Decimal && d.is_zero() && d.scale() == 0
		}
		.dynamic {
			return s.read(r.ptr) is Null
		}
		.iface {
			return s.read(r.ptr) is Null
		}
		else {
			return false
		}
	}
}

// unwrap_target follows pointers, options, Sometimes and Value fields to
// the value they hold. It reports a Sometimes the input left out.
fn unwrap_target(start Ref) (Ref, bool) {
	mut v := start
	for v.is_valid() && !v.is_value {
		s := v.shape
		match s.kind {
			.sometimes {
				present := unsafe { *(&bool(at(v.ptr, s.present_offset))) }
				if !present {
					return Ref{}, true
				}
				v = Ref{
					ptr:   v.ptr
					shape: s.elem
				}
			}
			.pointer, .option {
				target := s.deref(v.ptr)
				if isnil(target) {
					return Ref{}, false
				}
				v = Ref{
					ptr:   target
					shape: s.elem
				}
			}
			.dynamic, .iface {
				value := s.read(v.ptr)
				if value is Null {
					return Ref{}, false
				}
				return value_ref(value), false
			}
			else {
				break
			}
		}
	}
	return v, false
}

fn target_child(cur Ref, data_node Value, seg string) Ref {
	if !cur.is_valid() {
		return Ref{}
	}
	if cur.is_value {
		child, ok := child_of(cur.value, seg)
		if !ok {
			return Ref{}
		}
		return value_ref(child)
	}
	s := cur.shape
	match s.kind {
		.structure {
			field := s.field_named(seg) or { return Ref{} }
			return Ref{
				ptr:   at(cur.ptr, field.offset)
				shape: field.shape
			}
		}
		.list {
			n := cur.len()
			if data_node is map[string]Value {
				keys := keys_of(data_node)
				if keys.len == n {
					i := keys.index(seg)
					if i < 0 {
						return Ref{}
					}
					return cur.index(i)
				}
			}
			i := atoi(seg) or { return Ref{} }
			if i < 0 || i >= n {
				return Ref{}
			}
			return cur.index(int(i))
		}
		.array {
			n := s.len
			if data_node is map[string]Value {
				keys := keys_of(data_node)
				if keys.len <= n && all_index_keys(keys) {
					i := array_keys(keys, n).index(seg)
					if i < 0 {
						return Ref{}
					}
					return cur.index(i)
				}
			}
			i := atoi(seg) or { return Ref{} }
			if i < 0 || i >= n {
				return Ref{}
			}
			return cur.index(int(i))
		}
		.dict {
			p := s.map_at(cur.ptr, seg)
			if isnil(p) {
				return Ref{}
			}
			return Ref{
				ptr:   p
				shape: s.elem
			}
		}
		else {
			return Ref{}
		}
	}
}

fn target_keys(cur Ref) []string {
	if cur.is_value {
		return keys_of(cur.value)
	}
	match cur.shape.kind {
		.list, .array {
			return []string{len: cur.len(), init: index.str()}
		}
		.dict {
			mut keys := cur.shape.map_keys(cur.ptr)
			keys.sort_with_compare(fn (a &string, b &string) int {
				return compare_collection_keys(*a, *b)
			})
			return keys
		}
		else {
			return []string{}
		}
	}
}

fn is_file_slice(node Value) bool {
	if node is []Value {
		return node.len > 0 && node[0] is File
	}
	return false
}

fn all_index_keys(keys []string) bool {
	for key in keys {
		index := atoi(key) or { return false }
		if index < 0 || index.str() != key {
			return false
		}
	}
	return true
}

// array_keys returns a key for every slot of a fixed array: the keys sent
// first, in order, then unused indexes for the slots not sent.
fn array_keys(submitted []string, length int) []string {
	if submitted.len >= length {
		return submitted
	}
	mut keys := []string{len: length}
	mut used := map[string]bool{}
	for i, k in submitted {
		keys[i] = k
		used[k] = true
	}
	mut next_unused := 0
	for i := submitted.len; i < length; i++ {
		mut key := i.str()
		if used[key] {
			for used[next_unused.str()] {
				next_unused++
			}
			key = next_unused.str()
			next_unused++
		}
		used[key] = true
		keys[i] = key
	}
	return keys
}

// target_value_at follows segments through the struct, the way the input
// names them.
fn (r &Run) target_value_at(segments []string) Ref {
	mut v := r.target
	mut data_node := if r.has_data { r.data } else { null }
	for seg in segments {
		cur, absent_sometimes := unwrap_target(v)
		if absent_sometimes || !cur.is_valid() {
			return Ref{}
		}
		v = target_child(cur, data_node, seg)
		if !v.is_valid() {
			return Ref{}
		}
		if r.has_data {
			data_node, _ = child_of(data_node, seg)
		}
	}
	return v
}

// bound_at returns where the struct holds the bound value at segments, when
// its type is fixed and it bound cleanly.
fn (r &Run) bound_at(segments []string, ptr_in string, typ &Shape) ?Ref {
	if !r.target.is_valid() || isnil(typ) || typ.is_interface() {
		return none
	}
	mut ptr := ptr_in
	if ptr == '' && segments.len > 0 {
		ptr = pointer_of(segments)
	}
	if ptr != '' && r.has_invalid_under(ptr) {
		return none
	}
	cur, absent_sometimes := unwrap_target(r.target_value_at(segments))
	if absent_sometimes || !cur.is_valid() || cur.is_value {
		return none
	}
	return cur
}

// pointer_of returns the JSON pointer of path segments.
pub fn pointer_of(segments []string) string {
	mut ptr := ''
	for segment in segments {
		ptr = append_token(ptr, segment)
	}
	return ptr
}

// append_token adds one segment to a JSON pointer.
pub fn append_token(ptr string, segment string) string {
	return ptr + '/' + segment.replace('~', '~0').replace('/', '~1')
}

// segments_of returns the segments of a JSON pointer.
pub fn segments_of(ptr string) []string {
	if ptr == '' {
		return []string{}
	}
	return ptr[1..].split('/').map(it.replace('~1', '/').replace('~0', '~'))
}

// parent_pointer drops the last segment of a JSON pointer.
fn parent_pointer(ptr string) string {
	i := ptr.last_index('/') or { return '' }
	return ptr[..i]
}

fn join(prefix string, name string) string {
	if prefix == '' || name == '' {
		return prefix + name
	}
	return prefix + '.' + name
}
