module jinja

import strings

// ObjectRepr is how an object behaves, as MiniJinja's.
pub enum ObjectRepr {
	plain
	map
	seq
	iterable
}

// Object is a dynamic value: a sequence, a map, an iterable or a plain
// object, as MiniJinja's Object trait. Embed ObjectBase for the defaults
// and write the methods your object needs.
pub interface Object {
	// repr is how the object behaves (MiniJinja's default is a map).
	repr() ObjectRepr
	// get_value returns the item at a key or an index, or none.
	get_value(key Value) ?Value
	// enumerate lists the object's keys or items. Its default kind lets
	// the engine pick by repr: nothing for a plain object, and an empty
	// list for the others.
	enumerate() Enumerator
	// len_hint is the object's length when it knows it apart from
	// enumerating; none uses the enumerator's.
	len_hint() ?int
	// truth is the object's truth when it decides it; none makes an empty
	// object false.
	truth() ?bool
	// call calls the object.
	call(mut state State, args []Value) !Value
	// call_method calls a method of the object; fail with unknown_method
	// for one it doesn't have.
	call_method(mut state State, name string, args []Value) !Value
	// custom_cmp compares the object with another of its type; none when
	// it has no order of its own.
	custom_cmp(other Object) ?int
	// render is how the object prints; none prints maps and lists as
	// Rust's Debug does.
	render() ?string
	// object_name names the object's type, for errors and for telling
	// objects of one type apart.
	object_name() string
}

// ObjectBase holds the default methods of an Object.
pub struct ObjectBase {}

pub fn (b &ObjectBase) repr() ObjectRepr {
	return .map
}

pub fn (b &ObjectBase) get_value(key Value) ?Value {
	return none
}

pub fn (b &ObjectBase) enumerate() Enumerator {
	return Enumerator{}
}

pub fn (b &ObjectBase) len_hint() ?int {
	return none
}

pub fn (b &ObjectBase) truth() ?bool {
	return none
}

pub fn (b &ObjectBase) call(mut state State, args []Value) !Value {
	return new_error(.invalid_operation, 'object is not callable')
}

pub fn (b &ObjectBase) call_method(mut state State, name string, args []Value) !Value {
	return error_of(.unknown_method)
}

pub fn (b &ObjectBase) custom_cmp(other Object) ?int {
	return none
}

pub fn (b &ObjectBase) render() ?string {
	return none
}

pub fn (b &ObjectBase) object_name() string {
	return 'Object'
}

// EnumKind is the kind of an Enumerator, as MiniJinja's.
pub enum EnumKind {
	default_
	non_enumerable
	empty
	str
	iter
	rev_iter
	seq
	values
}

// Enumerator lists an object's keys (for a map) or items.
pub struct Enumerator {
pub mut:
	kind   EnumKind
	strs   []string
	values []Value
	len    int
	iter   ValueIter
}

pub fn enumerate_seq(len int) Enumerator {
	return Enumerator{
		kind: .seq
		len:  len
	}
}

pub fn enumerate_values(values []Value) Enumerator {
	return Enumerator{
		kind:   .values
		values: values
	}
}

pub fn enumerate_iter(it ValueIter) Enumerator {
	return Enumerator{
		kind: .iter
		iter: it
	}
}

// query_len is the enumerator's length when it knows it.
fn (e Enumerator) query_len() ?int {
	return match e.kind {
		.empty { 0 }
		.values { e.values.len }
		.str { e.strs.len }
		.iter, .rev_iter { e.iter.size }
		.seq { e.len }
		.non_enumerable, .default_ { none }
	}
}

// ValueIter iterates values. size is its exact length when it's known.
@[heap]
pub struct ValueIter {
pub mut:
	next_fn fn () ?Value = unsafe { nil }
	size    ?int
}

pub fn (mut it ValueIter) next() ?Value {
	if it.next_fn == unsafe { nil } {
		return none
	}
	v := it.next_fn()?
	if s := it.size {
		if s > 0 {
			it.size = s - 1
		}
	}
	return v
}

pub fn (mut it ValueIter) collect() []Value {
	mut out := []Value{}
	for {
		v := it.next() or { break }
		out << v
	}
	return out
}

fn (mut it ValueIter) nth(n int) ?Value {
	for _ in 0 .. n {
		it.next()?
	}
	return it.next()
}

@[heap]
struct SliceState {
mut:
	items []Value
	pos   int
}

pub fn values_iter(items []Value) ValueIter {
	mut st := &SliceState{
		items: items
	}
	return ValueIter{
		next_fn: fn [mut st] () ?Value {
			if st.pos >= st.items.len {
				return none
			}
			v := st.items[st.pos]
			st.pos++
			return v
		}
		size:    items.len
	}
}

pub fn empty_iter() ValueIter {
	return ValueIter{
		size: 0
	}
}

// object_enumerate is the object's enumerator, with MiniJinja's default
// for its repr.
fn object_enumerate(o Object) Enumerator {
	e := o.enumerate()
	if e.kind == .default_ {
		return Enumerator{
			kind: if o.repr() == .plain { EnumKind.non_enumerable } else { EnumKind.empty }
		}
	}
	return e
}

fn object_len(o Object) ?int {
	if n := o.len_hint() {
		return n
	}
	return object_enumerate(o).query_len()
}

fn object_is_true(o Object) bool {
	if t := o.truth() {
		return t
	}
	if n := object_len(o) {
		return n != 0
	}
	return true
}

// object_try_iter iterates an object's keys (a map) or items, or none for
// one that can't be enumerated.
fn object_try_iter(o Object) ?ValueIter {
	e := object_enumerate(o)
	match e.kind {
		.non_enumerable, .default_ {
			return none
		}
		.empty {
			return empty_iter()
		}
		.seq {
			l := e.len
			mut idx := &SliceState{}
			return ValueIter{
				next_fn: fn [o, l, mut idx] () ?Value {
					if idx.pos >= l {
						return none
					}
					v := o.get_value(from_u64(u64(idx.pos))) or { undefined }
					idx.pos++
					return v
				}
				size:    l
			}
		}
		.iter, .rev_iter {
			return e.iter
		}
		.str {
			return values_iter(e.strs.map(from_str(it)))
		}
		.values {
			return values_iter(e.values)
		}
	}
}

// Pair is a key and its value.
pub struct Pair {
pub:
	key   Value
	value Value
}

// object_try_iter_pairs iterates a map's keys and values, or a sequence's
// indexes and items.
fn object_try_iter_pairs(o Object) ?[]Pair {
	mut it := object_try_iter(o)?
	mut out := []Pair{}
	if o.repr() == .map {
		if o is MapObject {
			for i, k in o.m.keys {
				out << Pair{k, o.m.vals[i]}
			}
			return out
		}
		for {
			key := it.next() or { break }
			out << Pair{key, o.get_value(key) or { undefined }}
		}
		return out
	}
	mut idx := 0
	for {
		item := it.next() or { break }
		out << Pair{from_u64(u64(idx)), item}
		idx++
	}
	return out
}

// object_render is how an object prints: its own render, or maps and
// sized lists as Rust's Debug writes them, or its debug name.
fn object_render(o Object) string {
	if s := o.render() {
		return s
	}
	match o.repr() {
		.map {
			pairs := object_try_iter_pairs(o) or { []Pair{} }
			mut out := strings.new_builder(32)
			out.write_u8(`{`)
			for i, p in pairs {
				if i > 0 {
					out.write_string(', ')
				}
				out.write_string(p.key.debug())
				out.write_string(': ')
				out.write_string(p.value.debug())
			}
			out.write_u8(`}`)
			return out.str()
		}
		.seq, .iterable {
			if _ := object_len(o) {
				mut it := object_try_iter(o) or { return '[]' }
				items := it.collect()
				return '[' + items.map(it.debug()).join(', ') + ']'
			}
		}
		else {}
	}
	return o.object_name()
}

// make_iterable is an iterable object that makes a new iterator each time
// it's iterated, with a known length (or -1).
pub fn make_iterable(maker fn () ValueIter, size int) Value {
	return from_object(&IterableObject{
		maker: maker
		size:  size
	})
}

// IterableObject iterates what its maker returns.
pub struct IterableObject {
	ObjectBase
	maker fn () ValueIter = unsafe { nil }
	size  int = -1
}

pub fn (o &IterableObject) repr() ObjectRepr {
	return .iterable
}

pub fn (o &IterableObject) enumerate() Enumerator {
	mut it := o.maker()
	if o.size >= 0 {
		it.size = o.size
	}
	return enumerate_iter(it)
}

pub fn (o &IterableObject) object_name() string {
	return '<iterator>'
}

// SeqObject is a list of values.
pub struct SeqObject {
	ObjectBase
pub:
	items []Value
}

pub fn (o &SeqObject) repr() ObjectRepr {
	return .seq
}

pub fn (o &SeqObject) get_value(key Value) ?Value {
	idx := key.as_usize()?
	if idx < o.items.len {
		return o.items[idx]
	}
	return none
}

pub fn (o &SeqObject) enumerate() Enumerator {
	return enumerate_seq(o.items.len)
}

pub fn (o &SeqObject) object_name() string {
	return 'Vec'
}

// ValueMap is a map that keeps its keys in insertion order, as MiniJinja's
// IndexMap. Keys compare as values do: 1 and 1.0 are one key.
pub struct ValueMap {
pub mut:
	keys  []Value
	vals  []Value
	index map[string]int
}

pub fn new_value_map() ValueMap {
	return ValueMap{}
}

// insert sets a key's value, keeping its place when it was there.
pub fn (mut m ValueMap) insert(key Value, value Value) {
	h := hash_key(key)
	if i := m.index[h] {
		m.vals[i] = value
		return
	}
	m.index[h] = m.keys.len
	m.keys << key
	m.vals << value
}

pub fn (m &ValueMap) get(key Value) ?Value {
	i := m.index[hash_key(key)] or { return none }
	return m.vals[i]
}

pub fn (m &ValueMap) contains(key Value) bool {
	return hash_key(key) in m.index
}

pub fn (m &ValueMap) len() int {
	return m.keys.len
}

// hash_key is the identity of a key: equal values have equal keys.
fn hash_key(v Value) string {
	match v.repr {
		.none_, .undefined {
			return 'n'
		}
		.string {
			return 's' + v.s
		}
		.bytes {
			return 'b' + v.b.bytestr()
		}
		.bool {
			return if v.flag { 'i1' } else { 'i0' }
		}
		.u64, .i64, .f64, .u128, .i128 {
			if i := v.as_i64() {
				return 'i${i}'
			}
			if v.repr == .f64 {
				return 'f${v.f}'
			}
			return 'w${v.wide}'
		}
		.invalid {
			return 'e' + v.display()
		}
		.object {
			return 'o' + v.display()
		}
	}
}

// MapObject is a map of values.
pub struct MapObject {
	ObjectBase
pub:
	m ValueMap
}

pub fn (o &MapObject) repr() ObjectRepr {
	return .map
}

pub fn (o &MapObject) get_value(key Value) ?Value {
	return o.m.get(key)
}

pub fn (o &MapObject) enumerate() Enumerator {
	return Enumerator{
		kind: .rev_iter
		iter: values_iter(o.m.keys)
	}
}

pub fn (o &MapObject) len_hint() ?int {
	return o.m.len()
}

pub fn (o &MapObject) object_name() string {
	return 'IndexMap'
}

// KwargsObject holds keyword arguments, which a call passes as its last
// argument.
pub struct KwargsObject {
	ObjectBase
pub:
	m ValueMap
}

pub fn (o &KwargsObject) get_value(key Value) ?Value {
	return o.m.get(key)
}

pub fn (o &KwargsObject) enumerate() Enumerator {
	return enumerate_iter(values_iter(o.m.keys))
}

pub fn (o &KwargsObject) len_hint() ?int {
	return o.m.len()
}

pub fn (o &KwargsObject) object_name() string {
	return 'KwargsValues'
}

// kwargs_value wraps keyword arguments as the value a call passes.
fn kwargs_value(m ValueMap) Value {
	return from_object(&KwargsObject{
		m: m
	})
}

// clone is a copy of the map that changes on its own.
pub fn (m &ValueMap) clone() ValueMap {
	return ValueMap{
		keys:  m.keys.clone()
		vals:  m.vals.clone()
		index: m.index.clone()
	}
}
