module web

import laravel.date as civil
import laravel.numeric as num
import laravel.validation

// Binding, ported from the Go port's web/bind.go: request input decoded
// into a struct through its shape. A value that doesn't fit its field
// fails as the rule its field's type stands for, such as integer for an
// int, so the form's messages apply to it.

const max_bind_error_bytes = 256 << 10

// The types of upload fields: one upload, or several.
const upload_type = '?&web.Upload'
const uploads_type = '[]&web.Upload'

@[heap]
struct BindFailures {
mut:
	entries map[string]validation.Failure
	bytes   int
}

fn (mut f BindFailures) record(path string, failure validation.Failure) {
	if path in f.entries {
		f.entries[path] = failure
		return
	}
	if f.entries.len > 0 && f.bytes >= max_bind_error_bytes {
		return
	}
	f.entries[path] = failure
	f.bytes += path.len * 2 + 32
}

struct Binder {
	files       map[string][]&Upload
	mixed       map[string]bool
	number_text map[string]string
mut:
	failed            &BindFailures
	preserve_defaults bool
	transform         string
}

// mixed_input stands in for input at a path where uploads meet other
// input, which fails every field's type check.
struct MixedInput {}

fn (mut b Binder) fail(path string, rule string) {
	b.failed.record(path, validation.Failure{
		rule: rule
	})
}

fn set_zero(ptr voidptr, s &validation.Shape) {
	fresh := s.alloc()
	unsafe { vmemcpy(ptr, fresh, s.size) }
}

// is_plain_struct reports a struct that input fills field by field.
fn is_plain_struct(s &validation.Shape) bool {
	return s.kind == .structure && s.plain_struct
}

// holds_value reports a type whose zero value isn't null: everything but
// pointers, options, interfaces, lists and maps.
fn holds_value(s &validation.Shape) bool {
	return s.kind !in [.pointer, .option, .dynamic, .iface, .list, .dict]
}

fn is_blank_string(value validation.Value) bool {
	return value is string && validation.trim_space(value) == ''
}

// text_of returns the text of a form's value or of a JSON string or
// number, which a field that decodes text reads.
fn text_of(value validation.Value) ?string {
	return match value {
		string, f64, f32, i64, u64, num.Decimal { validation.field_of(value).str() }
		else { none }
	}
}

fn (mut b Binder) decode(ptr voidptr, s &validation.Shape, value_in validation.Value, path string, mixed bool) {
	if s.kind == .sometimes {
		panic('validation: ${s.name} can only be used as a direct struct field')
	}
	mut value := value_in
	is_mixed := mixed || (b.mixed.len > 0 && b.mixed[path])
	files := b.files_at(path)
	if s.name == upload_type || s.name == uploads_type {
		b.decode_uploads(ptr, s, value, files, path, is_mixed)
		return
	}
	// A file where a value belongs fails the type checks below.
	if value is validation.Null && files.len > 0 && !is_mixed {
		value = validation.Value(validation.File(files[0]))
	}
	if !is_mixed && (value is validation.Null || (b.preserve_defaults && is_blank_string(value))) {
		if !b.preserve_defaults {
			if is_plain_struct(s) {
				b.decode_struct(ptr, s, map[string]validation.Value{}, false, path)
			} else {
				set_zero(ptr, s)
			}
			return
		}
		if is_plain_struct(s) {
			b.decode_struct(ptr, s, map[string]validation.Value{}, false, path)
		}
		return
	}
	match s.kind {
		.timestamp {
			if !is_mixed && value is string {
				if t := validation.parse_timestamp(value) {
					s.store(ptr, validation.Value(t))
					return
				}
			}
			b.fail(path, 'date')
		}
		.civil_date {
			if !is_mixed && value is string {
				if t := validation.parse_calendar_date(value) {
					s.store(ptr, validation.Value(civil.of(t)))
					return
				}
			}
			b.fail(path, 'date')
		}
		.decimal {
			if !is_mixed {
				if text := text_of(value) {
					mut t := text
					if value is f64 {
						t = b.number_text[path] or { text }
					}
					if d := num.parse(t) {
						s.store(ptr, validation.Value(d))
						return
					}
				}
			}
			b.fail(path, 'numeric')
		}
		.enumeration {
			// A V enum reads and writes its name, as a Go type with text
			// methods does.
			if !is_mixed {
				if text := text_of(value) {
					mut t := text
					if value is f64 {
						t = b.number_text[path] or { text }
					}
					for e in s.enum_values {
						if e.name == t {
							s.store(ptr, validation.Value(e.number))
							return
						}
					}
				}
			}
			b.fail(path, 'invalid')
		}
		.pointer {
			mut fresh := s.elem.alloc()
			if b.preserve_defaults && is_plain_struct(s.elem) {
				current := s.deref(ptr)
				if current != unsafe { nil } {
					unsafe { vmemcpy(fresh, current, s.elem.size) }
				}
			}
			b.decode(fresh, s.elem, value, path, is_mixed)
			s.put(ptr, fresh)
		}
		.option {
			mut fresh := s.elem.alloc()
			// An option holding a struct, or a pointer to one, starts from
			// what it holds, as Go's non-nil *T does; a held pointer is
			// cloned before it is written through, below.
			if b.preserve_defaults && (is_plain_struct(s.elem)
				|| (s.elem.kind == .pointer && is_plain_struct(s.elem.elem))) {
				current := s.deref(ptr)
				if current != unsafe { nil } {
					unsafe { vmemcpy(fresh, current, s.elem.size) }
				}
			}
			b.decode(fresh, s.elem, value, path, is_mixed)
			s.put(ptr, fresh)
		}
		.dynamic {
			if is_mixed {
				b.fail(path, 'invalid')
			} else {
				s.store(ptr, b.uploaded(value, path))
			}
		}
		.iface {
			if !b.preserve_defaults {
				set_zero(ptr, s)
			}
			b.fail(path, 'invalid')
		}
		.text {
			if !is_mixed && value is string {
				s.store(ptr, validation.Value(validation.apply_transform(value, b.transform)))
			} else {
				b.fail(path, 'string')
			}
		}
		.boolean {
			if !is_mixed {
				if truth := validation.parse_bool(value) {
					s.store(ptr, validation.Value(truth))
					return
				}
			}
			b.fail(path, 'boolean')
		}
		.signed {
			if !is_mixed {
				if n := validation.parse_int(value, b.number_text[path] or { '' }) {
					if fits_signed(n, s.bits) {
						s.store(ptr, validation.Value(n))
						return
					}
				}
			}
			b.fail(path, 'integer')
		}
		.unsigned {
			if is_mixed {
				b.fail(path, 'integer')
				return
			}
			u := validation.parse_uint(value, b.number_text[path] or { '' })
			if u.negative {
				b.failed.record(path, validation.Failure{
					rule:    'min'
					replace: {
						'min': '0'
					}
				})
			} else if u.ok && (s.bits >= 64 || u.value < (u64(1) << s.bits)) {
				s.store(ptr, validation.Value(u.value))
			} else {
				b.fail(path, 'integer')
			}
		}
		.float {
			if !is_mixed {
				if n := validation.field_of(value).number() {
					if s.bits >= 64 || (n <= 3.4028234663852886e38 && n >= -3.4028234663852886e38) {
						s.store(ptr, validation.Value(n))
						return
					}
				}
			}
			b.fail(path, 'numeric')
		}
		.structure {
			if !is_mixed && value is map[string]validation.Value {
				b.decode_struct(ptr, s, value, true, path)
			} else {
				b.fail(path, 'array')
			}
		}
		.list {
			keys, items, ok := list_of(value)
			if is_mixed || !ok {
				b.fail(path, 'list')
				return
			}
			s.list_resize(ptr, 0)
			s.list_resize(ptr, items.len)
			mut elem := b.clone_for_items()
			for i, item in items {
				elem.decode_item(s.list_at(ptr, i), s.elem, item, validation.append_token(path,
					keys[i]))
			}
		}
		.array {
			keys, items, ok := list_of(value)
			if is_mixed || !ok {
				b.fail(path, 'list')
				return
			}
			if items.len > s.len {
				b.failed.record(path, validation.Failure{
					rule:    'max'
					replace: {
						'max': s.len.str()
					}
				})
				return
			}
			mut elem := b.clone_for_items()
			for i, item in items {
				slot := validation.at(ptr, i * s.elem.size)
				set_zero(slot, s.elem)
				elem.decode_item(slot, s.elem, item, validation.append_token(path, keys[i]))
			}
			if items.len < s.len {
				mut used := map[string]bool{}
				for k in keys {
					used[k] = true
				}
				mut next_unused := 0
				require_slot := holds_value(s.elem) && !is_plain_struct(s.elem)
				for i in items.len .. s.len {
					set_zero(validation.at(ptr, i * s.elem.size), s.elem)
					mut key := i.str()
					if used[key] {
						for used[next_unused.str()] {
							next_unused++
						}
						key = next_unused.str()
						next_unused++
					}
					used[key] = true
					if require_slot {
						b.fail(validation.append_token(path, key), 'required')
					}
				}
			}
		}
		.dict {
			if is_mixed || value !is map[string]validation.Value {
				b.fail(path, 'array')
				return
			}
			fields := value as map[string]validation.Value
			s.map_init(ptr)
			mut elem := b.clone_for_items()
			for key, item in fields {
				fresh := s.elem.alloc()
				elem.decode_item(fresh, s.elem, item, validation.append_token(path, key))
				s.map_put(ptr, key, fresh)
			}
		}
		else {
			if !b.preserve_defaults {
				set_zero(ptr, s)
			}
			b.fail(path, 'invalid')
		}
	}
}

// files_at returns the uploads at path; most requests have none, and a
// long path costs a lookup.
fn (b &Binder) files_at(path string) []&Upload {
	if b.files.len == 0 {
		return []&Upload{}
	}
	return b.files[path] or { []&Upload{} }
}

fn fits_signed(n i64, bits int) bool {
	if bits >= 64 {
		return true
	}
	limit := i64(1) << (bits - 1)
	return n >= -limit && n < limit
}

fn (b &Binder) clone_for_items() Binder {
	return Binder{
		files:             b.files
		mixed:             b.mixed
		number_text:       b.number_text
		failed:            b.failed
		preserve_defaults: false
		transform:         b.transform
	}
}

// decode_uploads decodes the uploads at path into a field for one upload
// or a list of them.
fn (mut b Binder) decode_uploads(ptr voidptr, s &validation.Shape, value validation.Value, files []&Upload, path string, mixed bool) {
	if mixed || value !is validation.Null || (s.name == upload_type && files.len > 1) {
		// Validation sees several uploads as a list, so a field for one
		// would hold an upload no rule measured.
		b.fail(path, 'file')
		return
	}
	if s.name == uploads_type {
		s.list_resize(ptr, 0)
		s.list_resize(ptr, files.len)
		for i, f in files {
			slot := s.list_at(ptr, i)
			unsafe {
				*(&&Upload(slot)) = f
			}
		}
		return
	}
	if files.len > 0 {
		mut holder := files[0]
		s.put(ptr, voidptr(&holder))
		return
	}
	if !b.preserve_defaults {
		set_zero(ptr, s)
	}
}

// uploaded returns value with the uploads at and beneath path in place of
// the nulls that shaped holds their places with, as validation sees them.
fn (b &Binder) uploaded(value validation.Value, path string) validation.Value {
	if b.files.len == 0 {
		return value
	}
	files := b.files[path] or { []&Upload{} }
	if files.len == 1 {
		return validation.File(files[0])
	}
	if files.len > 1 {
		mut list := []validation.Value{}
		for f in files {
			list << validation.File(f)
		}
		return list
	}
	match value {
		map[string]validation.Value {
			mut out := map[string]validation.Value{}
			for key, item in value {
				out[key] = b.uploaded(item, validation.append_token(path, key))
			}
			return out
		}
		[]validation.Value {
			mut out := []validation.Value{cap: value.len}
			for i, item in value {
				out << b.uploaded(item, validation.append_token(path, i.str()))
			}
			return out
		}
		else {
			return value
		}
	}
}

// decode_item decodes an item of a list or map, or the value of a
// Sometimes the input sends. Rules skip a null, so one that a type with a
// zero value would hold fails as required instead.
fn (mut b Binder) decode_item(ptr voidptr, s &validation.Shape, item validation.Value, path string) {
	files := b.files_at(path)
	if item is validation.Null && files.len == 0 && !(b.mixed.len > 0 && b.mixed[path]) {
		if holds_value(s) {
			if !b.preserve_defaults {
				set_zero(ptr, s)
			}
			b.fail(path, 'required')
			return
		}
		set_zero(ptr, s)
		return
	}
	b.decode(ptr, s, item, path, false)
}

// decode_struct decodes fields into the fields of a struct that input
// names. present is false for a struct the input doesn't send.
fn (mut b Binder) decode_struct(ptr voidptr, s &validation.Shape, fields map[string]validation.Value, present bool, path string) {
	for named in s.named {
		field := validation.at(ptr, named.offset)
		value := fields[named.name] or { validation.null }
		mut sent := named.name in fields
		child := validation.append_token(path, named.name)
		mut fb := Binder{
			files:             b.files
			mixed:             b.mixed
			number_text:       b.number_text
			failed:            b.failed
			preserve_defaults: b.preserve_defaults
			transform:         named.transform
		}
		if named.shape.kind == .sometimes {
			child_files := b.files_at(child)
			sent = sent || child_files.len > 0
			if sent {
				if b.preserve_defaults && child_files.len == 0 && is_blank_string(value) {
					continue
				}
				present_ptr := unsafe { &bool(validation.at(field, named.shape.present_offset)) }
				if b.preserve_defaults && !unsafe { *present_ptr } {
					set_zero(field, named.shape.elem)
				}
				unsafe {
					*present_ptr = true
				}
				fb.decode_item(field, named.shape.elem, value, child)
			} else if !b.preserve_defaults {
				set_zero(field, named.shape)
			}
			continue
		}
		fb.decode(field, named.shape, value, child, false)
	}
	_ = present
}

// shaped returns data with an entry at each step of a file's path that
// the text leaves out, so a list, map or struct that holds only files has
// an item to bind each file into. It also returns the paths where uploads
// meet other input.
fn shaped(data map[string]validation.Value, files map[string][]&Upload) (map[string]validation.Value, map[string]bool) {
	mut mixed := map[string]bool{}
	if files.len == 0 {
		return data, mixed
	}
	mut out := validation.Value(data)
	mut keys := files.keys()
	keys.sort()
	for key in keys {
		out = place(out, '', validation.segments_of(key), files, mut mixed)
	}
	return out as map[string]validation.Value, mixed
}

fn place(node validation.Value, at string, steps []string, files map[string][]&Upload, mut mixed map[string]bool) validation.Value {
	if steps.len == 0 {
		if node !is validation.Null {
			mixed[at] = true
		}
		return node
	}
	if (files[at] or { []&Upload{} }).len > 0 {
		mixed[at] = true
	}
	key := steps[0]
	rest := steps[1..]
	child := validation.append_token(at, key)
	match node {
		validation.Null {
			mut m := map[string]validation.Value{}
			m[key] = place(validation.null, child, rest, files, mut mixed)
			return m
		}
		map[string]validation.Value {
			mut m := map[string]validation.Value{}
			for k, v in node {
				m[k] = v
			}
			existing := m[key] or { validation.null }
			m[key] = place(existing, child, rest, files, mut mixed)
			return m
		}
		[]validation.Value {
			if index := validation.atoi(key) {
				if index >= 0 && index < node.len && index.str() == key {
					mut list := []validation.Value{cap: node.len}
					for item in node {
						list << item
					}
					list[index] = place(list[index], child, rest, files, mut mixed)
					return list
				}
			}
			mut m := map[string]validation.Value{}
			for i, item in node {
				m[i.str()] = item
			}
			m[key] = place(validation.null, child, rest, files, mut mixed)
			return m
		}
		else {
			mixed[at] = true
			return node
		}
	}
}

// list_of returns value as a list, with the key of each item in the input.
// A form sends items[0], items[1] as a map keyed by index, which is a list
// in all but shape.
fn list_of(value validation.Value) ([]string, []validation.Value, bool) {
	match value {
		[]validation.Value {
			mut keys := []string{cap: value.len}
			for i in 0 .. value.len {
				keys << i.str()
			}
			return keys, value, true
		}
		map[string]validation.Value {
			mut indexed := []IndexedKey{}
			for key, _ in value {
				index := validation.atoi(key) or { return []string{}, []validation.Value{}, false }
				if index < 0 || index.str() != key {
					return []string{}, []validation.Value{}, false
				}
				indexed << IndexedKey{key, index}
			}
			indexed.sort(a.index < b.index)
			mut keys := []string{cap: indexed.len}
			mut items := []validation.Value{cap: indexed.len}
			for k in indexed {
				keys << k.key
				items << value[k.key] or { validation.null }
			}
			return keys, items, true
		}
		else {
			return []string{}, []validation.Value{}, false
		}
	}
}

struct IndexedKey {
	key   string
	index i64
}
