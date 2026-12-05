module validation

import strings
import time
import laravel.date
import laravel.numeric

// Kind is what a field holds, so size rules measure it the right way:
// characters for text, the value of a number, the items of a list and the
// kilobytes of an upload.
pub enum Kind {
	unknown
	text
	number
	list
	upload
}

fn (k Kind) message_key() string {
	return match k {
		.number { 'numeric' }
		.list { 'array' }
		.upload { 'file' }
		else { 'string' }
	}
}

// Field is one field that a rule checks: its path, its value, and what a
// rule needs to look at the fields around it.
pub struct Field {
pub:
	// path is the field's dot path in the input, such as items.2.sku.
	path string
	// value is the field's value: what the struct holds once the input
	// is bound into it, an upload, what the input sent for a Value field,
	// or null when the input left the field out or sent null.
	value Value = null
	// present reports whether the input had the field, null or not.
	// Validating a struct alone, every field is present but a Sometimes
	// the struct marks as left out.
	present bool
mut:
	segments    []string
	pointer     string
	rel_pattern string
	stars       []string
	// base holds the path of the struct whose rules check the field,
	// such as items, 2; nothing for the form itself.
	base      []string
	ftype     &Shape = unsafe { nil }
	transform string
	run       &Run = unsafe { nil }
}

// field_of returns a field holding value alone, for reading a value the
// way rules read it.
pub fn field_of(value Value) Field {
	return Field{
		value:   value
		present: true
	}
}

// with_value returns a copy of f holding value.
pub fn (f Field) with_value(value Value) Field {
	return Field{
		...f
		value: value
	}
}

// kind returns the field's Kind: from its struct field's type, or from its
// value when the type doesn't say, as for a Value field.
pub fn (f Field) kind() Kind {
	k := kind_of_type(f.ftype)
	if k != .unknown {
		return k
	}
	return kind_of_value(f.value)
}

fn kind_of_value(value Value) Kind {
	return match value {
		Null { .unknown }
		File { .upload }
		string { .text }
		i64, u64, f32, f64, Enum, numeric.Decimal { .number }
		[]Value, map[string]Value { .list }
		else { .unknown }
	}
}

fn kind_of_type(t &Shape) Kind {
	if isnil(t) {
		return .unknown
	}
	return match t.kind {
		.text { .text }
		.signed, .unsigned, .float, .enumeration, .decimal { .number }
		.list, .array, .dict { .list }
		else { .unknown }
	}
}

// shape returns the field's type, unwrapped, or nil when it isn't known,
// as below a Value field.
pub fn (f Field) shape() &Shape {
	return f.ftype
}

// is_unsigned reports whether the field is an unsigned integer.
pub fn (f Field) is_unsigned() bool {
	return !isnil(f.ftype) && f.ftype.kind == .unsigned
}

// bound returns the value bound into the struct for the field when the
// input had it, it bound cleanly and its type is fixed.
pub fn (f Field) bound() ?Value {
	if isnil(f.run) || !f.present || f.value is Null {
		return none
	}
	mut r := f.run
	ref := r.bound_at(f.path_segments(), f.pointer, f.ftype)?
	return value_of(ref)
}

// str returns the field's value as text.
pub fn (f Field) str() string {
	return f.value.text()
}

// text returns a value as text: text as it is, numbers and booleans
// written out, times in RFC 3339, an enum by its name, and nothing for
// anything else.
pub fn (v Value) text() string {
	return match v {
		Null { '' }
		string { v }
		f64 { format_float(v, `f`, 64) }
		f32 { format_float(f64(v), `f`, 32) }
		i64 { v.str() }
		u64 { v.str() }
		bool { if v { 'true' } else { 'false' } }
		time.Time { format_rfc3339_nano(v) }
		date.Date { v.str() }
		numeric.Decimal { v.str() }
		Enum { v.name }
		else { '' }
	}
}

// number_text returns a number as the request spelled it when known, or
// the field's text.
pub fn (f Field) number_text() string {
	if !isnil(f.run) && f.present {
		if text := f.run.numbers[f.pointer] {
			return text
		}
		if f.run.has_data {
			raw, ok := lookup_segments(f.run.data, f.path_segments())
			if ok && raw is string {
				return raw
			}
		}
	}
	return f.str()
}

// number reads the field as a finite number: a number, or text such as
// 42.5. NaN, infinities, 1_000 and 0x1p10 are not numbers.
pub fn (f Field) number() ?f64 {
	return number_of(f.value)
}

// number_of reads a value as a finite number.
pub fn number_of(value Value) ?f64 {
	match value {
		f64 {
			if is_finite(value) {
				return value
			}
		}
		f32 {
			if is_finite(f64(value)) {
				return f64(value)
			}
		}
		i64 {
			return f64(value)
		}
		u64 {
			return f64(value)
		}
		Enum {
			return f64(value.number)
		}
		numeric.Decimal {
			return parse_float(value.str())
		}
		string {
			return parse_float(value)
		}
		else {}
	}
	return none
}

fn is_finite(f f64) bool {
	return f == f && f - f == 0
}

// size returns the field's size for its Kind: characters of text, the
// value of a number, the items of a list or the kilobytes of an upload;
// none when the value doesn't fit the kind, such as words in a number
// field.
pub fn (f Field) size() ?f64 {
	match f.kind() {
		.text {
			if f.value is string {
				return f64(rune_count(f.value))
			}
			if f.value is Enum {
				return f64(rune_count(f.value.name))
			}
		}
		.number {
			return f.number()
		}
		.list {
			match f.value {
				[]Value { return f64(f.value.len) }
				map[string]Value { return f64(f.value.len) }
				else {}
			}
		}
		.upload {
			if file := f.file() {
				return f64(file.size()) / 1024
			}
		}
		else {}
	}
	return none
}

// file returns the upload the field holds.
pub fn (f Field) file() ?File {
	if f.value is File {
		return f.value
	}
	return none
}

// empty reports whether the field is missing, null, text with nothing but
// spaces, or an empty list or map. Zero and false are not empty.
pub fn (f Field) empty() bool {
	return is_empty(f.value)
}

// is_empty reports whether a value is null, blank text or an empty list or
// map.
pub fn is_empty(value Value) bool {
	return match value {
		Null { true }
		string { trim_space(value) == '' }
		[]Value { value.len == 0 }
		map[string]Value { value.len == 0 }
		else { false }
	}
}

// items returns the fields of a list's or map's items in order. For a
// fixed array that the input sent fewer items for than it holds, the
// rest are there too, not present and null.
pub fn (f Field) items() []Field {
	place, _ := walk(f.ftype, '*')
	base_segs := f.path_segments()
	mut base_ptr := f.pointer
	if base_ptr == '' && base_segs.len > 0 {
		base_ptr = pointer_of(base_segs)
	}
	if !isnil(f.run) && f.run.has_data {
		mut r := f.run
		data_node, data_present := lookup_segments(r.data, base_segs)
		if data_present && data_node !is Null && !is_blank(data_node) {
			mut keys := keys_of(data_node)
			if !isnil(f.ftype) && f.ftype.kind == .array && is_list_node(data_node)
				&& keys.len < f.ftype.len && all_index_keys(keys) {
				keys = array_keys(keys, f.ftype.len)
			}
			cur_target, _ := unwrap_target(r.target_value_at(base_segs))
			mut items := []Field{cap: keys.len}
			for i, key in keys {
				child_data, present := child_of(data_node, key)
				mut child_segs := base_segs.clone()
				child_segs << key
				child_ptr := append_token(base_ptr, key)
				mut child_target := Ref{}
				if cur_target.is_sequence() && i < cur_target.len() && keys.len == cur_target.len() {
					child_target = cur_target.index(i)
				} else {
					child_target = target_child(cur_target, data_node, key)
				}
				value, item_present, _ := r.leaf_value(child_ptr, child_data, child_target,
					present, false)
				mut stars := f.stars.clone()
				stars << key
				items << Field{
					path:        f.path + '.' + key
					value:       value
					present:     item_present
					segments:    child_segs
					pointer:     child_ptr
					rel_pattern: f.rel_pattern + '.*'
					stars:       stars
					base:        f.base
					ftype:       place.typ
					run:         f.run
				}
			}
			return items
		}
	}
	if is_list_node(f.value) {
		mut keys := keys_of(f.value)
		if !isnil(f.ftype) && f.ftype.kind == .array && keys.len < f.ftype.len
			&& all_index_keys(keys) {
			keys = array_keys(keys, f.ftype.len)
		}
		mut items := []Field{cap: keys.len}
		for key in keys {
			value, present := child_of(f.value, key)
			mut child_segs := base_segs.clone()
			child_segs << key
			mut stars := f.stars.clone()
			stars << key
			items << Field{
				path:        f.path + '.' + key
				value:       value
				present:     present
				segments:    child_segs
				pointer:     append_token(base_ptr, key)
				rel_pattern: f.rel_pattern + '.*'
				stars:       stars
				base:        f.base
				ftype:       place.typ
				run:         f.run
			}
		}
		return items
	}
	return []Field{}
}

// other returns a field next to this one, relative to the struct whose
// rules are running, such as the field a rule compares with. Inside an
// item's own rules at items.2.price, other('cost') is items.2.cost.
pub fn (f Field) other(path string) Field {
	segments := path.split('.')
	mut concrete := []string{cap: f.base.len + segments.len}
	concrete << f.base
	concrete << segments
	ptr := pointer_of(concrete)
	mut value := null
	mut present := false
	mut ftype := &Shape(unsafe { nil })
	if !isnil(f.run) {
		mut r := f.run
		place, _ := walk_segments(r.root, concrete)
		ftype = place.typ
		if !r.has_data {
			value, present, _ = r.inspect_target(concrete)
		} else {
			data_val, data_present := lookup_segments(r.data, concrete)
			target_val := r.target_value_at(concrete)
			value, present, _ = r.leaf_value(ptr, data_val, target_val, data_present, false)
			mut from_data := present
			if (!present || value is Null) && r.defaults_from_target {
				if def_val := r.target_default_at(concrete) {
					value, present = def_val, true
					from_data = false
				}
			}
			other_path := concrete.join('.')
			if r.omitted_check.active {
				r.omitted_check.called = true
				if from_data || (present && !is_blank(value)) {
					r.omitted_check.any_found = true
				}
				if from_data && other_path !in r.omitted_check.submitted {
					r.omitted_check.submitted << other_path
				}
			}
			if r.tracking_reads && other_path !in r.other_reads {
				r.other_reads << other_path
			}
		}
	}
	return Field{
		path:        concrete.join('.')
		value:       value
		present:     present
		segments:    concrete
		pointer:     ptr
		rel_pattern: path
		stars:       f.stars
		base:        f.base
		ftype:       ftype
		run:         f.run
	}
}

// confirmation returns the field's confirmation field, <name>_confirmation,
// which confirmed compares with. When the form has no field for it, the
// field's transform applies to it too, so a lowercased email matches a
// confirmation sent with its original case.
pub fn (f Field) confirmation() Field {
	other := f.other(f.name() + '_confirmation')
	if f.transform != '' && other.present && isnil(other.ftype) {
		return other.with_value(transform_value_for_type(other.value, f.ftype, f.transform))
	}
	return other
}

// transform_value_for_type applies a transform only to values shaped like
// t, so a confirmation sent as an object for a text field stays as it is.
fn transform_value_for_type(value Value, t &Shape, transform string) Value {
	if value is Null || transform == '' || isnil(t) {
		return value
	}
	u := t.unwrap()
	match u.kind {
		.text {
			if value is string {
				return apply_transform(value, transform)
			}
			return value
		}
		.list, .array {
			match value {
				[]Value {
					return value.map(transform_value_for_type(it, u.elem, transform))
				}
				map[string]Value {
					mut out := map[string]Value{}
					for k, item in value {
						out[k] = transform_value_for_type(item, u.elem, transform)
					}
					return out
				}
				else {
					return value
				}
			}
		}
		.dict {
			if value is map[string]Value {
				mut out := map[string]Value{}
				for k, item in value {
					out[k] = transform_value_for_type(item, u.elem, transform)
				}
				return out
			}
			return value
		}
		else {
			return value
		}
	}
}

// input returns the whole input, uploads included, so a rule can look at
// fields outside its own struct.
pub fn (f Field) input() Value {
	if isnil(f.run) {
		return null
	}
	return f.run.data
}

// name returns the field's path relative to the struct whose rules check
// it, as other reads paths: a rule on an item at items.2.quantity sees
// quantity.
pub fn (f Field) name() string {
	return if f.rel_pattern != '' { f.rel_pattern } else { f.path }
}

fn (f Field) path_segments() []string {
	if f.segments.len > 0 {
		return f.segments
	}
	if f.path == '' {
		return []string{}
	}
	return f.path.split('.')
}

// repeated reports whether another field that the same wildcard rule
// checks holds the same value, such as another item of a list with
// rule.each(rule.distinct). Inside a nested struct's rules, items compare
// within that struct only.
pub fn (f Field) repeated() bool {
	if isnil(f.run) {
		return false
	}
	mut r := f.run
	base := if f.base.len > 0 { pointer_of(f.base) } else { '' }
	pattern := f.rel_pattern
	key := '${base}\x00${pattern}'
	if key !in r.counts {
		mut counts := map[string]int{}
		for found in r.expand(f.base, pattern) {
			if r.has_invalid_under(found.pointer) {
				continue
			}
			mut val := found.value
			if is_blank(val) && r.defaults_from_target {
				if def_val := r.target_default_at(found.segments) {
					val = def_val
				}
			}
			counts[r.sameness_key(found.segments, val, f.ftype)]++
		}
		r.counts[key] = &RepeatCounts{
			counts: counts
		}
	}
	segs := f.path_segments()
	if r.has_invalid_under(pointer_of(segs)) {
		return false
	}
	same := r.sameness_key(segs, f.value, f.ftype)
	held := r.counts[key] or { return false }
	return (held.counts[same] or { 0 }) > 1
}

// RepeatCounts counts the values of the fields one pattern matches, by
// sameness key, so repeated counts them once for all of them.
@[heap]
struct RepeatCounts {
mut:
	counts map[string]int
}

// has_invalid_under reports whether ptr, something above it or something
// below it failed to bind.
fn (r &Run) has_invalid_under(ptr string) bool {
	if r.invalid_inputs.len == 0 {
		return false
	}
	if ptr in r.invalid_inputs {
		return true
	}
	prefix := ptr + '/'
	for p, _ in r.invalid_inputs {
		if p.starts_with(prefix) || (p != '' && ptr.starts_with(p + '/')) {
			return true
		}
	}
	return false
}

// sameness_key returns a key that two values share when repeated counts
// them as the same: a bound value of a fixed type by what it holds, other
// values by their text.
fn (mut r Run) sameness_key(segments []string, value Value, typ &Shape) string {
	if !isnil(typ) && !typ.is_interface() && typ.kind != .text {
		ptr := pointer_of(segments)
		if bound := r.bound_at(segments, ptr, typ) {
			mut b := strings.new_builder(32)
			mut seen := map[voidptr]bool{}
			if write_canonical_key(mut b, bound, mut seen) {
				return 'K' + b.str()
			}
		}
	}
	if value is Null {
		return '='
	}
	return sameness(value)
}

// sameness returns a key that two values share when repeated counts them
// as the same.
fn sameness(value Value) string {
	return match value {
		time.Time { 'T:' + format_rfc3339_nano(to_utc(value)) + ';' }
		date.Date { 'D:' + value.str() + ';' }
		[]Value, map[string]Value { to_json(value) }
		else { '=' + value.text() }
	}
}

fn write_canonical_key(mut b strings.Builder, start Ref, mut seen map[voidptr]bool) bool {
	mut ref := start
	if !ref.is_valid() {
		b.write_string('nil;')
		return true
	}
	if ref.is_value {
		return write_canonical_value(mut b, ref.value)
	}
	for {
		match ref.shape.kind {
			.pointer {
				target := ref.shape.deref(ref.ptr)
				if isnil(target) {
					b.write_string('nil;')
					return true
				}
				if seen[target] {
					b.write_string('cycle;')
					return true
				}
				seen[target] = true
				ok := write_canonical_key(mut b, Ref{
					ptr:   target
					shape: ref.shape.elem
				}, mut seen)
				seen.delete(target)
				return ok
			}
			.option {
				copy := ref.shape.deref(ref.ptr)
				if isnil(copy) {
					b.write_string('nil;')
					return true
				}
				ref = Ref{
					ptr:   copy
					shape: ref.shape.elem
				}
				continue
			}
			.dynamic {
				return write_canonical_value(mut b, ref.shape.read(ref.ptr))
			}
			else {}
		}
		break
	}
	s := ref.shape
	match s.kind {
		.sometimes {
			if !unsafe { *(&bool(at(ref.ptr, s.present_offset))) } {
				b.write_string('absent;')
				return true
			}
			b.write_string('present(')
			if !write_canonical_key(mut b, Ref{
				ptr:   ref.ptr
				shape: s.elem
			}, mut seen)
			{
				return false
			}
			b.write_string(');')
		}
		.timestamp, .civil_date, .decimal {
			return write_canonical_value(mut b, s.read(ref.ptr))
		}
		.enumeration {
			v := s.read(ref.ptr)
			if v is Enum {
				write_tagged(mut b, `M`, v.name)
			}
		}
		.boolean, .text, .signed, .unsigned, .float {
			return write_canonical_value(mut b, s.read(ref.ptr))
		}
		.list, .array {
			n := ref.len()
			b.write_string('L:${n}:[')
			for i in 0 .. n {
				if !write_canonical_key(mut b, ref.index(i), mut seen) {
					return false
				}
			}
			b.write_string('];')
		}
		.dict {
			mut keys := s.map_keys(ref.ptr)
			mut entries := []string{cap: keys.len}
			mut by_key := map[string]string{}
			for key in keys {
				mut kb := strings.new_builder(16)
				write_tagged(mut kb, `S`, key)
				mut vb := strings.new_builder(16)
				if !write_canonical_key(mut vb, Ref{
					ptr:   s.map_at(ref.ptr, key)
					shape: s.elem
				}, mut seen)
				{
					return false
				}
				k := kb.str()
				entries << k
				by_key[k] = vb.str()
			}
			entries.sort()
			b.write_string('D:${entries.len}:{')
			for k in entries {
				b.write_string(k)
				b.write_u8(`=`)
				b.write_string(by_key[k] or { '' })
			}
			b.write_string('};')
		}
		.structure {
			b.write_string('O:{')
			for field in s.every_field() {
				write_tagged(mut b, `K`, '${field.position}:${field.name}')
				b.write_u8(`=`)
				if field.hidden && field.shape.kind in [.timestamp, .civil_date, .decimal] {
					// Go can't read an unexported time, date or decimal:
					// only a zero one has a key.
					if !is_zero_ref(Ref{
						ptr:   at(ref.ptr, field.offset)
						shape: field.shape
					}) {
						return false
					}
					b.write_string('zero;')
					continue
				}
				if !write_canonical_key(mut b, Ref{
					ptr:   at(ref.ptr, field.offset)
					shape: field.shape
				}, mut seen)
				{
					return false
				}
			}
			b.write_string('};')
		}
		.iface {
			v := s.read(ref.ptr)
			if v is File {
				write_tagged(mut b, `U`, '${v.name()}:${v.size()}')
			} else {
				b.write_string('nil;')
			}
		}
		else {
			return false
		}
	}
	return true
}

// write_canonical_value writes the key of a value a Value field holds.
fn write_canonical_value(mut b strings.Builder, value Value) bool {
	match value {
		Null {
			b.write_string('nil;')
		}
		bool {
			b.write_string('B:${value};')
		}
		string {
			write_tagged(mut b, `S`, value)
		}
		i64 {
			b.write_string('N:${value}/1;')
		}
		u64 {
			b.write_string('N:${value}/1;')
		}
		f32 {
			write_canonical_float(mut b, f64(value), 32)
		}
		f64 {
			write_canonical_float(mut b, value, 64)
		}
		time.Time {
			b.write_string('T:' + format_rfc3339_nano(to_utc(value)) + ';')
		}
		date.Date {
			write_tagged(mut b, `M`, value.str())
		}
		numeric.Decimal {
			b.write_string('N:')
			if rat := parse_rat(value.str()) {
				b.write_string(rat.rat_string())
			} else {
				b.write_string(value.str())
			}
			b.write_u8(`;`)
		}
		Enum {
			write_tagged(mut b, `M`, value.name)
		}
		[]Value {
			b.write_string('L:${value.len}:[')
			for item in value {
				if !write_canonical_value(mut b, item) {
					return false
				}
			}
			b.write_string('];')
		}
		map[string]Value {
			mut entries := []string{}
			mut by_key := map[string]string{}
			for key, item in value {
				mut kb := strings.new_builder(16)
				write_tagged(mut kb, `S`, key)
				mut vb := strings.new_builder(16)
				if !write_canonical_value(mut vb, item) {
					return false
				}
				entries << kb.str()
				by_key[kb.str()] = vb.str()
			}
			entries.sort()
			b.write_string('D:${entries.len}:{')
			for k in entries {
				b.write_string(k)
				b.write_u8(`=`)
				b.write_string(by_key[k] or { '' })
			}
			b.write_string('};')
		}
		File {
			write_tagged(mut b, `U`, '${value.name()}:${value.size()}')
		}
		Object {
			return write_canonical_key(mut b, Ref{
				ptr:   value.ptr
				shape: value.shape
			}, mut map[voidptr]bool{})
		}
	}
	return true
}

// canonical_key returns a key that two values share when they hold the
// same thing, structs field by field; none for a value that has none.
pub fn canonical_key(value Value) ?string {
	mut b := strings.new_builder(32)
	if !write_canonical_value(mut b, value) {
		return none
	}
	return b.str()
}

fn write_canonical_float(mut b strings.Builder, f f64, bits int) {
	text := format_float(f, `g`, bits)
	if rat := parse_rat(text) {
		b.write_string('N:' + rat.rat_string() + ';')
	} else {
		write_tagged(mut b, `F`, text)
	}
}

fn write_tagged(mut b strings.Builder, tag u8, s string) {
	b.write_u8(tag)
	b.write_u8(`:`)
	b.write_string(s.len.str())
	b.write_u8(`:`)
	b.write_string(s)
	b.write_u8(`;`)
}

// label returns the name of the field in messages: the label its rules
// gave it, with :index and :position filled in, or its path in lowercase
// words, so last_name and lastName read "last name".
pub fn (f Field) label() string {
	text := if !isnil(f.run) {
		f.run.label_of(f.path, f.path_segments())
	} else {
		default_label(f.path, f.path_segments())
	}
	return replace(text, f.positions())
}

// fail returns a Failure with message, for a custom rule. The message may
// hold :attribute for the field's label.
pub fn (f Field) fail(message string) IError {
	return Failure{
		message: message
	}
}

// format_rfc3339_nano writes t as Go's time.RFC3339Nano does, without
// trailing zeros in the fraction.
pub fn format_rfc3339_nano(t time.Time) string {
	mut b := strings.new_builder(35)
	b.write_string('${t.year:04d}-${t.month:02d}-${t.day:02d}T${t.hour:02d}:${t.minute:02d}:${t.second:02d}')
	if t.nanosecond != 0 {
		frac := '${t.nanosecond:09d}'.trim_right('0')
		b.write_u8(`.`)
		b.write_string(frac)
	}
	if t.is_local {
		offset := time.offset()
		if offset == 0 {
			b.write_u8(`Z`)
		} else {
			sign := if offset < 0 { `-` } else { `+` }
			abs := if offset < 0 { -offset } else { offset }
			b.write_u8(sign)
			b.write_string('${abs / 3600:02d}:${(abs % 3600) / 60:02d}')
		}
	} else {
		b.write_u8(`Z`)
	}
	return b.str()
}

// to_utc returns t in UTC.
pub fn to_utc(t time.Time) time.Time {
	if t.is_local {
		return t.local_to_utc()
	}
	return t
}
