module validation

import sync
import time
import laravel.date
import laravel.numeric

// ShapeKind is what kind of V type a Shape describes.
pub enum ShapeKind {
	other
	text
	signed
	unsigned
	float
	boolean
	timestamp
	civil_date
	decimal
	enumeration
	structure
	list
	array
	dict
	pointer
	option
	sometimes
	dynamic
	iface
}

// Shape describes a V type at run time, so validation and input binding
// can walk a struct the way Go's reflection walks one: its fields, the
// items of its lists and maps, and the values behind its pointers and
// options. shape_of builds a type's shape once and keeps it.
@[heap]
pub struct Shape {
pub mut:
	name string
	idx  int
	kind ShapeKind
	size int
	// bits is the size of an integer or float in bits.
	bits int
	// fields are a struct's fields, in order, but for those marked
	// @[skip] or @[json: '-'].
	fields []ShapeField
	// hidden are the fields marked @[skip] or @[json: '-'], which input
	// never reaches: V's unexported fields. Equality and zero checks still
	// see them, as Go's reflection sees unexported fields.
	hidden []ShapeField
	// named are the fields that input names, as Go's encoding/json picks
	// them through embedded structs.
	named []NamedField
	// elem is the type of a list's, array's or map's items, what a
	// pointer points to, what an option holds and a Sometimes' value.
	elem &Shape = unsafe { nil }
	// len is a fixed array's length.
	len int
	// present_offset is where a Sometimes keeps whether the input had it.
	present_offset int
	// enum_values are an enum's names and numbers.
	enum_values []Enum
	// read returns a scalar's, a Value's or an interface's value.
	read fn (voidptr) Value = unsafe { nil }
	// store sets a scalar to a value of its own kind: i64 for signed
	// integers and enums, u64 for unsigned ones, f64 for floats.
	store fn (voidptr, Value) = unsafe { nil }
	// list_len, list_at and list_resize reach a list's items.
	list_len    fn (voidptr) int           = unsafe { nil }
	list_at     fn (voidptr, int) voidptr  = unsafe { nil }
	list_resize fn (voidptr, int)          = unsafe { nil }
	// map_keys, map_at, map_put and map_init reach a map's items.
	map_keys fn (voidptr) []string         = unsafe { nil }
	map_at   fn (voidptr, string) voidptr  = unsafe { nil }
	map_put  fn (voidptr, string, voidptr) = unsafe { nil }
	map_init fn (voidptr)                  = unsafe { nil }
	// deref returns what a pointer points to, or a copy of what an option
	// holds; nil for a nil pointer or an empty option.
	deref fn (voidptr) voidptr = unsafe { nil }
	// put points a pointer at a value, or fills an option with a copy of
	// one.
	put fn (voidptr, voidptr) = unsafe { nil }
	// clear empties a pointer or an option.
	clear fn (voidptr) = unsafe { nil }
	// alloc makes a new zero value of the type.
	alloc fn () voidptr = unsafe { nil }
	// rules calls a struct's rules method.
	rules fn (voidptr) Rules = unsafe { nil }
	// is_ruled reports that the struct has a rules method, its own or one
	// an embedded struct lends it.
	is_ruled bool
	// own_rules reports that the struct declares its rules method itself.
	own_rules bool
	// plain_struct is a struct that input fills field by field: not a
	// time or a Sometimes.
	plain_struct bool
}

// ShapeField is one field of a struct.
pub struct ShapeField {
pub:
	// name is the field's name in V.
	name string
	// json is the name input gives the field: its @[json] name or its V
	// name, and nothing for an embedded struct.
	json   string
	offset int
	shape  &Shape = unsafe { nil }
	embed  bool
	attrs  []string
	// position is the field's place among all of the struct's fields.
	position int
	// hidden is a field input never reaches.
	hidden bool
	// typ is the field's declared type, an alias's own rather than the
	// type it names, as a pointer to the field reports it.
	typ int
}

// NamedField is a field that input names, reached through embedded
// structs: index holds the position of each struct field on the way.
pub struct NamedField {
pub:
	name      string
	index     []int
	offset    int
	shape     &Shape = unsafe { nil }
	transform string
	attrs     []string
	// typ is the field's declared type.
	typ int
}

// Ruled is a struct that declares its own validation rules.
pub interface Ruled {
	rules() Rules
}

// SometimesField is a Sometimes, which validation and binding treat as
// the value it holds and whether the input had it.
pub interface SometimesField {
	sometimes_present() bool
}

// The cache is keyed by type name: V gives an option type the index of the
// type it holds.
struct ShapeCache {
mut:
	shapes map[string]&Shape
	mu     &sync.RwMutex = sync.new_rwmutex()
}

const shape_cache = &ShapeCache{}

// function_shape stands for a function field, which input can't bind.
const function_shape = &Shape{
	name: 'fn'
	kind: .other
	size: int(sizeof(voidptr))
}

// shape_of returns the shape of the type T.
pub fn shape_of[T]() &Shape {
	key := typeof[T]().name
	mut cache := unsafe { shape_cache }
	cache.mu.rlock()
	if found := cache.shapes[key] {
		cache.mu.runlock()
		return found
	}
	cache.mu.runlock()
	cache.mu.lock()
	defer {
		cache.mu.unlock()
	}
	return build_shape[T](mut cache)
}

// shape_at returns the shape of the type p points to.
fn shape_at[F](p &F, mut cache ShapeCache) &Shape {
	return build_shape[F](mut cache)
}

fn build_shape[T](mut cache ShapeCache) &Shape {
	key := typeof[T]().name
	if found := cache.shapes[key] {
		return found
	}
	mut s := &Shape{
		name: key
		idx:  typeof[T]().idx
		size: int(sizeof(T))
	}
	cache.shapes[key] = s
	s.alloc = alloc_value[T]
	$if T is $alias {
		// An alias of a scalar, such as `type Role = string`, has the
		// scalar's memory and behaves as it, as Go's defined types do.
		base := alias_base[T](mut cache)
		if !isnil(base) {
			unsafe {
				*s = *base
			}
			s.name = key
			s.idx = typeof[T]().idx
			s.alloc = alloc_value[T]
		} else {
			s.kind = .other
		}
		return s
	}
	$if T is $option {
		s.kind = .option
		empty := T(none)
		fill_option(empty, mut s, mut cache)
	} $else $if T is string {
		s.kind = .text
		s.read = read_scalar[T]
		s.store = store_scalar[T]
	} $else $if T is $enum {
		s.kind = .enumeration
		s.read = read_scalar[T]
		s.store = store_scalar[T]
		$for value in T.values {
			s.enum_values << Enum{
				name:   value.name
				number: i64(value.value)
			}
		}
	} $else $if T is $int {
		s.kind = if T.name in ['u8', 'u16', 'u32', 'u64', 'usize', 'byte'] {
			ShapeKind.unsigned
		} else {
			ShapeKind.signed
		}
		s.bits = int(sizeof(T)) * 8
		s.read = read_scalar[T]
		s.store = store_scalar[T]
	} $else $if T is $float {
		s.kind = .float
		s.bits = int(sizeof(T)) * 8
		s.read = read_scalar[T]
		s.store = store_scalar[T]
	} $else $if T is bool {
		s.kind = .boolean
		s.read = read_scalar[T]
		s.store = store_scalar[T]
	} $else $if T is time.Time {
		s.kind = .timestamp
		s.read = read_scalar[T]
		s.store = store_scalar[T]
	} $else $if T is date.Date {
		s.kind = .civil_date
		s.read = read_scalar[T]
		s.store = store_scalar[T]
	} $else $if T is numeric.Decimal {
		s.kind = .decimal
		s.read = read_scalar[T]
		s.store = store_scalar[T]
	} $else $if T is Value {
		s.kind = .dynamic
		s.read = read_scalar[T]
		s.store = store_scalar[T]
	} $else $if T is $array_fixed {
		s.kind = .array
		probe := T{}
		s.len = probe.len
		fill_array(probe[0], mut s, mut cache)
	} $else $if T is $array {
		s.kind = .list
		probe := T{}
		fill_list(probe, mut s, mut cache)
	} $else $if T is $map {
		probe := T{}
		fill_map(probe, mut s, mut cache)
	} $else $if T is $pointer {
		s.kind = .pointer
		empty := T(unsafe { nil })
		fill_pointer(empty, mut s, mut cache)
	} $else $if T is $interface {
		s.kind = .iface
		$if T is File {
			s.read = read_file
			s.store = store_file
		}
	} $else $if T is $struct {
		$if T is SometimesField {
			s.kind = .sometimes
			probe := unsafe { &T(nil) }
			$for field in T.fields {
				if field.name == 'value' {
					s.elem = shape_at(unsafe { &probe.$(field.name) }, mut cache)
				} else if field.name == 'present' {
					s.present_offset = offset_of(probe, unsafe { &probe.$(field.name) })
				}
			}
		} $else {
			s.kind = .structure
			s.plain_struct = true
			probe := unsafe { &T(nil) }
			mut position := 0
			mut end := 0
			$for field in T.fields {
				name := json_name(field.name, field.attrs)
				hidden := name == '-' || has_attr(field.attrs, 'skip')
				mut child := &Shape(unsafe { nil })
				mut offset := 0
				$if field.typ is $function {
					// V reads a function field through the probe rather
					// than taking its address, so its place is worked out:
					// a function pointer is aligned to its size.
					align := int(sizeof(voidptr))
					offset = (end + align - 1) / align * align
					child = function_shape
				} $else {
					child = shape_at(unsafe { &probe.$(field.name) }, mut cache)
					offset = offset_of(probe, unsafe { &probe.$(field.name) })
				}
				end = offset + child.size
				item := ShapeField{
					name:     field.name
					json:     if field.is_embed { '' } else { name }
					offset:   offset
					shape:    child
					embed:    field.is_embed
					attrs:    field.attrs
					position: position
					hidden:   hidden
					typ:      field.typ
				}
				if !hidden {
					s.fields << item
				} else {
					s.hidden << item
				}
				position++
			}
			$if T is Ruled {
				s.is_ruled = true
				s.rules = call_rules[T]
				// A rules method an embedded struct lends runs on the
				// embedded struct, once.
				mut lends := false
				for field in s.fields {
					if field.embed && field.shape.is_ruled {
						lends = true
					}
				}
				s.own_rules = !lends || declares_method[T]('rules')
			}
			s.named = named_fields(s)
		}
	} $else {
		s.kind = .other
	}
	return s
}

fn offset_of[T, F](base &T, field &F) int {
	return int(u64(voidptr(field)) - u64(voidptr(base)))
}

// at returns the address offset bytes after p.
@[inline]
pub fn at(p voidptr, offset int) voidptr {
	return unsafe { voidptr(&u8(p) + offset) }
}

// ValueBox holds a Value on the heap.
struct ValueBox {
mut:
	value Value = null
}

fn alloc_value[T]() voidptr {
	$if T is Value {
		mut box := &ValueBox{}
		return voidptr(&box.value)
	}
	mut fresh := unsafe { &T(voidptr(vcalloc(int(sizeof(T))))) }
	$if T !is $option {
		unsafe {
			*fresh = zero_value[T]()
		}
	}
	return voidptr(fresh)
}

// zero_value returns T's zero value as V makes it: a struct with its
// defaults, a Value holding null, an empty map.
fn zero_value[T]() T {
	$if T is Value {
		return null
	} $else $if T is $struct {
		return T{}
	} $else $if T is $map {
		return T{}
	} $else $if T is $array {
		return T{}
	} $else {
		return unsafe { *(&T(vcalloc(int(sizeof(T))))) }
	}
}

// declares_method reports whether T declares a method itself; methods an
// embedded struct lends aren't listed.
pub fn declares_method[T](name string) bool {
	$for method in T.methods {
		if method.name == name {
			return true
		}
	}
	return false
}

fn call_rules[T](p voidptr) Rules {
	$if T is Ruled {
		target := unsafe { &T(p) }
		return target.rules()
	}
	return Rules{}
}

fn read_scalar[T](p voidptr) Value {
	v := unsafe { *(&T(p)) }
	$if T is string {
		return v
	} $else $if T is $enum {
		number := i64(v)
		$for value in T.values {
			if i64(value.value) == number {
				return Enum{
					name:   value.name
					number: number
				}
			}
		}
		return Enum{
			number: number
		}
	} $else $if T is i64 {
		return v
	} $else $if T is u64 {
		return v
	} $else $if T is f32 {
		return v
	} $else $if T is f64 {
		return v
	} $else $if T is $int {
		return if T.name in ['u8', 'u16', 'u32', 'usize', 'byte'] { Value(u64(v)) } else { Value(i64(v)) }
	} $else $if T is bool {
		return v
	} $else $if T is time.Time {
		return v
	} $else $if T is date.Date {
		return v
	} $else $if T is numeric.Decimal {
		return v
	} $else $if T is Value {
		return v
	} $else {
		return null
	}
}

fn store_scalar[T](p voidptr, value Value) {
	mut target := unsafe { &T(p) }
	$if T is string {
		if value is string {
			unsafe {
				*target = value
			}
		}
	} $else $if T is $enum {
		if value is i64 {
			unsafe {
				*target = T(int(value))
			}
		}
	} $else $if T is $float {
		if value is f64 {
			unsafe {
				*target = T(value)
			}
		}
	} $else $if T is $int {
		if value is i64 {
			unsafe {
				*target = T(value)
			}
		} else if value is u64 {
			unsafe {
				*target = T(value)
			}
		}
	} $else $if T is bool {
		if value is bool {
			unsafe {
				*target = value
			}
		}
	} $else $if T is time.Time {
		if value is time.Time {
			unsafe {
				*target = value
			}
		}
	} $else $if T is date.Date {
		if value is date.Date {
			unsafe {
				*target = value
			}
		}
	} $else $if T is numeric.Decimal {
		if value is numeric.Decimal {
			unsafe {
				*target = value
			}
		}
	} $else $if T is Value {
		unsafe {
			*target = value
		}
	}
}

// InterfaceHeader is how V lays out an interface value: what it holds
// comes first.
struct InterfaceHeader {
	object voidptr
}

fn read_file(p voidptr) Value {
	header := unsafe { &InterfaceHeader(p) }
	if isnil(header.object) {
		return null
	}
	file := unsafe { &File(p) }
	return Value(*file)
}

fn store_file(p voidptr, value Value) {
	if value is File {
		mut target := unsafe { &File(p) }
		unsafe {
			*target = value
		}
	}
}

fn fill_option[E](empty ?E, mut s Shape, mut cache ShapeCache) {
	s.elem = build_shape[E](mut cache)
	s.deref = option_get[E]
	s.put = option_put[E]
	s.clear = option_clear[E]
}

fn option_get[E](p voidptr) voidptr {
	holder := unsafe { &?E(p) }
	if value := *holder {
		mut copy := unsafe { &E(vcalloc(int(sizeof(E)))) }
		unsafe {
			*copy = value
		}
		return voidptr(copy)
	}
	return unsafe { nil }
}

fn option_put[E](p voidptr, value voidptr) {
	mut holder := unsafe { &?E(p) }
	unsafe {
		*holder = *(&E(value))
	}
}

fn option_clear[E](p voidptr) {
	mut holder := unsafe { &?E(p) }
	unsafe {
		*holder = none
	}
}

fn fill_pointer[E](empty &E, mut s Shape, mut cache ShapeCache) {
	s.elem = build_shape[E](mut cache)
	s.deref = pointer_get[E]
	s.put = pointer_put[E]
	s.clear = pointer_clear[E]
}

fn pointer_get[E](p voidptr) voidptr {
	return voidptr(unsafe { *(&&E(p)) })
}

fn pointer_put[E](p voidptr, value voidptr) {
	mut holder := unsafe { &&E(p) }
	unsafe {
		*holder = &E(value)
	}
}

fn pointer_clear[E](p voidptr) {
	mut holder := unsafe { &&E(p) }
	unsafe {
		*holder = nil
	}
}

fn fill_list[E](probe []E, mut s Shape, mut cache ShapeCache) {
	s.elem = build_shape[E](mut cache)
	s.list_len = list_len[E]
	s.list_at = list_at[E]
	s.list_resize = list_resize[E]
}

fn list_len[E](p voidptr) int {
	return unsafe { (&[]E(p)).len }
}

fn list_at[E](p voidptr, i int) voidptr {
	list := unsafe { &[]E(p) }
	return unsafe { voidptr(&list[i]) }
}

fn list_resize[E](p voidptr, n int) {
	mut list := unsafe { &[]E(p) }
	mut items := []E{cap: n}
	for _ in 0 .. n {
		$if E is $option {
			items << unsafe { *(&E(vcalloc(int(sizeof(E))))) }
		} $else {
			items << zero_value[E]()
		}
	}
	unsafe {
		*list = items
	}
}

fn fill_array[E](probe E, mut s Shape, mut cache ShapeCache) {
	s.elem = build_shape[E](mut cache)
}

fn fill_map[K, E](probe map[K]E, mut s Shape, mut cache ShapeCache) {
	$if K is string {
		s.kind = .dict
		s.elem = build_shape[E](mut cache)
		s.map_keys = map_keys[E]
		s.map_at = map_at[E]
		s.map_put = map_put[E]
		s.map_init = map_init[E]
	} $else {
		s.kind = .other
	}
}

fn map_keys[E](p voidptr) []string {
	m := unsafe { &map[string]E(p) }
	return m.keys()
}

// map_at returns a copy of a map's item on the heap: V doesn't keep the
// address of an item, of a map in a map above all, for long.
fn map_at[E](p voidptr, key string) voidptr {
	m := unsafe { &map[string]E(p) }
	if key !in m {
		return unsafe { nil }
	}
	// Without an or block: on a map of options, one would unwrap the item.
	item := unsafe { m[key] }
	return unsafe { memdup(&item, int(sizeof(E))) }
}

fn map_put[E](p voidptr, key string, value voidptr) {
	mut m := unsafe { &map[string]E(p) }
	m[key] = unsafe { *(&E(value)) }
}

fn map_init[E](p voidptr) {
	mut m := unsafe { &map[string]E(p) }
	unsafe {
		*m = map[string]E{}
	}
}

// json_name is the name input gives a field: its @[json] name or its V
// name.
fn json_name(name string, attrs []string) string {
	for attr in attrs {
		if attr.starts_with('json:') {
			return attr.all_after('json:').trim_space().trim('\'"')
		}
	}
	return name
}

fn has_attr(attrs []string, name string) bool {
	return name in attrs
}

// named_fields lists the fields of a struct that input names, as Go's
// encoding/json picks them: a field hides any field of the same name
// deeper in an embedded struct, and two fields of one name at the same
// depth hide each other.
fn named_fields(s &Shape) []NamedField {
	struct Level {
		shape  &Shape
		index  []int
		offset int
		count  int
	}

	mut fields := []NamedField{}
	mut hidden := map[string]bool{}
	mut visited := map[int]bool{}
	mut level := [Level{
		shape: s
		count: 1
	}]
	for level.len > 0 {
		mut next := []Level{}
		mut next_pos := map[int]int{}
		mut found := []NamedField{}
		mut named := map[string]int{}
		for at_level in level {
			if visited[at_level.shape.idx] {
				continue
			}
			for field in at_level.shape.fields {
				mut index := at_level.index.clone()
				index << field.position
				if field.embed {
					if field.shape.kind != .structure {
						continue
					}
					if pos := next_pos[field.shape.idx] {
						if next[pos].count < 2 {
							next[pos] = Level{
								...next[pos]
								count: 2
							}
						}
					} else {
						next_pos[field.shape.idx] = next.len
						next << Level{
							shape:  field.shape
							index:  index
							offset: at_level.offset + field.offset
							count:  at_level.count
						}
					}
					continue
				}
				if hidden[field.json] {
					continue
				}
				if named[field.json] == 0 {
					found << NamedField{
						name:      field.json
						index:     index
						offset:    at_level.offset + field.offset
						shape:     field.shape
						transform: transform_of(field.attrs)
						attrs:     field.attrs
						typ:       field.typ
					}
				}
				named[field.json] += at_level.count
			}
		}
		for at_level in level {
			visited[at_level.shape.idx] = true
		}
		for field in found {
			if named[field.name] == 1 {
				fields << field
			}
			hidden[field.name] = true
		}
		level = next.clone()
	}
	return fields
}

// duplicate_name returns the first input name that two fields share at
// the same depth, which named_fields drops.
fn duplicate_name(s &Shape) ?string {
	mut hidden := map[string]bool{}
	mut visited := map[int]bool{}
	mut level := [s]
	mut counts_of := [1]
	for level.len > 0 {
		mut next := []&Shape{}
		mut next_counts := []int{}
		mut next_pos := map[int]int{}
		mut names := []string{}
		mut counts := map[string]int{}
		for li, shape in level {
			if visited[shape.idx] {
				continue
			}
			for field in shape.fields {
				if field.embed {
					if field.shape.kind != .structure {
						continue
					}
					if pos := next_pos[field.shape.idx] {
						if next_counts[pos] < 2 {
							next_counts[pos] = 2
						}
					} else {
						next_pos[field.shape.idx] = next.len
						next << field.shape
						next_counts << counts_of[li]
					}
					continue
				}
				if hidden[field.json] {
					continue
				}
				if counts[field.json] == 0 {
					names << field.json
				}
				counts[field.json] += counts_of[li]
			}
		}
		for shape in level {
			visited[shape.idx] = true
		}
		for name in names {
			if counts[name] > 1 {
				return name
			}
			hidden[name] = true
		}
		level = next.clone()
		counts_of = next_counts.clone()
	}
	return none
}

// transform_of reads a field's transform: @[laravel.validation.Lowercase]
// or @[laravel.validation.Uppercase].
fn transform_of(attrs []string) string {
	for attr in attrs {
		name := attr.all_after_last('.').trim_space()
		if name == 'Lowercase' {
			return 'lowercase'
		}
		if name == 'Uppercase' {
			return 'uppercase'
		}
	}
	return ''
}

// apply_transform lowercases or uppercases text for a field's transform.
pub fn apply_transform(text string, transform string) string {
	return match transform {
		'lowercase' { go_to_lower(text) }
		'uppercase' { go_to_upper(text) }
		else { text }
	}
}

// Lowercase marks a text field whose input is lowercased when it is
// bound: `email string @[laravel.validation.Lowercase]`.
@[attribute]
pub struct Lowercase {}

// Uppercase marks a text field whose input is uppercased when it is
// bound.
@[attribute]
pub struct Uppercase {}

// unwrap returns the type input fills in s: what a pointer points to, what
// an option holds and a Sometimes' value.
pub fn (s &Shape) unwrap() &Shape {
	mut t := unsafe { s }
	for {
		match t.kind {
			.pointer, .option, .sometimes { t = t.elem }
			else { return t }
		}
	}
	return t
}

// field_named finds the field that input names name.
pub fn (s &Shape) field_named(name string) ?NamedField {
	for field in s.named {
		if field.name == name {
			return field
		}
	}
	return none
}

// is_interface reports whether the type is a Value or an interface, whose
// values have no fixed type.
fn (s &Shape) is_interface() bool {
	return s.kind == .dynamic || s.kind == .iface
}

// every_field returns all of a struct's fields in order, the hidden ones
// too.
pub fn (s &Shape) every_field() []ShapeField {
	if s.hidden.len == 0 {
		return s.fields
	}
	mut all := []ShapeField{cap: s.fields.len + s.hidden.len}
	all << s.fields
	all << s.hidden
	all.sort(a.position < b.position)
	return all
}

// alias_base returns the shape of the scalar an alias names, or nil for
// an alias of anything else.
fn alias_base[T](mut cache ShapeCache) &Shape {
	$if T.unaliased_typ is string {
		return build_shape[string](mut cache)
	} $else $if T.unaliased_typ is bool {
		return build_shape[bool](mut cache)
	} $else $if T.unaliased_typ is int {
		return build_shape[int](mut cache)
	} $else $if T.unaliased_typ is i8 {
		return build_shape[i8](mut cache)
	} $else $if T.unaliased_typ is i16 {
		return build_shape[i16](mut cache)
	} $else $if T.unaliased_typ is i32 {
		return build_shape[i32](mut cache)
	} $else $if T.unaliased_typ is i64 {
		return build_shape[i64](mut cache)
	} $else $if T.unaliased_typ is u8 {
		return build_shape[u8](mut cache)
	} $else $if T.unaliased_typ is u16 {
		return build_shape[u16](mut cache)
	} $else $if T.unaliased_typ is u32 {
		return build_shape[u32](mut cache)
	} $else $if T.unaliased_typ is u64 {
		return build_shape[u64](mut cache)
	} $else $if T.unaliased_typ is f32 {
		return build_shape[f32](mut cache)
	} $else $if T.unaliased_typ is f64 {
		return build_shape[f64](mut cache)
	} $else $if T.unaliased_typ is time.Time {
		return build_shape[time.Time](mut cache)
	} $else $if T.unaliased_typ is date.Date {
		return build_shape[date.Date](mut cache)
	} $else $if T.unaliased_typ is numeric.Decimal {
		return build_shape[numeric.Decimal](mut cache)
	}
	return unsafe { nil }
}
