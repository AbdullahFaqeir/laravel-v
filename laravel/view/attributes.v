module view

import laravel.jinja

// AttrKind is what an attribute's value is: text, escaped when it prints;
// markup, printed as written but for `"`; or a flag, which prints its bare
// name when true and leaves the attribute out when false.
pub enum AttrKind {
	text
	html
	flag
}

pub struct AttributeValue {
pub:
	kind AttrKind
	text string
	flag bool
}

// Attributes are an element's attributes, such as a component's. They
// print as HTML, each value escaped unless it is markup.
pub struct Attributes {
pub mut:
	names  []string
	values []AttributeValue
}

// is_attribute_name reports whether a name is an attribute name, as HTML
// defines it: anything but controls, spaces, quotes, >, /, = and
// noncharacters.
pub fn is_attribute_name(name string) bool {
	if name == '' {
		return false
	}
	for r in name.runes() {
		code := u32(r)
		if code < 0x20 || (code >= 0x7f && code <= 0x9f) {
			return false
		}
		if r in [` `, `"`, `'`, `>`, `/`, `=`] {
			return false
		}
		if (code >= 0xfdd0 && code <= 0xfdef) || code & 0xfffe == 0xfffe {
			return false
		}
	}
	return true
}

// insert sets an attribute. One that is there keeps its place, and a new
// one goes last. A name that isn't an attribute name is an error, since it
// could add attributes of its own.
pub fn (mut a Attributes) insert(name string, value AttributeValue) ! {
	if !is_attribute_name(name) {
		return error('`${name}` isn\'t a valid attribute name')
	}
	i := a.names.index(name)
	if i >= 0 {
		a.values[i] = value
	} else {
		a.names << name
		a.values << value
	}
}

pub fn (a &Attributes) get(name string) ?AttributeValue {
	i := a.names.index(name)
	if i < 0 {
		return none
	}
	return a.values[i]
}

pub fn (a &Attributes) has(name string) bool {
	return name in a.names
}

pub fn (a &Attributes) is_empty() bool {
	return a.names.len == 0
}

// only keeps the attributes with the given names.
pub fn (a &Attributes) only(names []string) Attributes {
	return a.filter(fn [names] (name string) bool {
		return name in names
	})
}

// except leaves out the attributes with the given names.
pub fn (a &Attributes) except(names []string) Attributes {
	return a.filter(fn [names] (name string) bool {
		return name !in names
	})
}

fn (a &Attributes) filter(keep fn (string) bool) Attributes {
	mut out := Attributes{}
	for i, name in a.names {
		if keep(name) {
			out.names << name
			out.values << a.values[i]
		}
	}
	return out
}

// merge merges these attributes with a component's defaults. A given class
// or style adds to its default: given classes follow the default ones,
// skipping those already there, and given styles follow the default ones,
// each ending with `;`. Other given attributes take the place of their
// defaults. The defaults come first, in their order, then the rest of the
// given attributes.
pub fn (a &Attributes) merge(defaults Attributes) Attributes {
	mut merged := Attributes{
		names:  defaults.names.clone()
		values: defaults.values.clone()
	}
	for i, name in a.names {
		value := a.values[i]
		j := merged.names.index(name)
		if j >= 0 {
			merged.values[j] = if name in ['class', 'style'] {
				append_value(name, merged.values[j], value)
			} else {
				value
			}
		} else {
			merged.names << name
			merged.values << value
		}
	}
	return merged
}

fn append_value(name string, default AttributeValue, given AttributeValue) AttributeValue {
	if given.kind == .flag && !given.flag {
		return default
	}
	if default.kind == .flag || given.kind == .flag {
		return given
	}
	if default.kind == .text && given.kind == .text {
		return AttributeValue{
			kind: .text
			text: join_values(name, default.text, given.text)
		}
	}
	markup := fn (v AttributeValue) string {
		return if v.kind == .text { escape(v.text) } else { v.text }
	}
	return AttributeValue{
		kind: .html
		text: join_values(name, markup(default), markup(given))
	}
}

fn join_values(name string, default string, given string) string {
	if name == 'class' {
		mut classes := []string{}
		for class in default.fields() {
			if class !in classes {
				classes << class
			}
		}
		for class in given.fields() {
			if class !in classes {
				classes << class
			}
		}
		return classes.join(' ')
	}
	mut styles := []string{}
	for style in [default, given] {
		s := style.trim_space()
		if s == '' {
			continue
		}
		styles << if s.ends_with(';') { s } else { s + ';' }
	}
	return styles.join(' ')
}

// str prints the attributes as HTML.
pub fn (a &Attributes) str() string {
	mut parts := []string{}
	for i, name in a.names {
		value := a.values[i]
		match value.kind {
			.flag {
				if value.flag {
					parts << name
				}
			}
			.text {
				parts << '${name}="${escape(value.text)}"'
			}
			.html {
				parts << '${name}="${value.text.replace('"', '&quot;')}"'
			}
		}
	}
	return parts.join(' ')
}

// TemplateAttributes are attributes in a template, from attributes(..).
struct TemplateAttributes {
	jinja.ObjectBase
	attributes Attributes
}

fn (t &TemplateAttributes) markup() string {
	return t.attributes.str()
}

fn (t &TemplateAttributes) repr() jinja.ObjectRepr {
	return .plain
}

fn (t &TemplateAttributes) truth() ?bool {
	return !t.attributes.is_empty()
}

fn (t &TemplateAttributes) render() ?string {
	return t.attributes.str()
}

fn (t &TemplateAttributes) call_method(mut state jinja.State, method string, args []jinja.Value) !jinja.Value {
	match method {
		'merge' {
			positional, kwargs := jinja.split_kwargs(args)
			if positional.len > 1 {
				return jinja.error_of(.too_many_arguments)
			}
			mut defaults := Attributes{}
			if positional.len == 1 && !positional[0].is_none() {
				insert_map(mut defaults, positional[0])!
			}
			mut kw := unsafe { kwargs }
			for name in kw.keys() {
				insert_attribute(mut defaults, name, kw.get(name) or { jinja.none_value })!
			}
			return jinja.from_object(&TemplateAttributes{
				attributes: t.attributes.merge(defaults)
			})
		}
		'only', 'except' {
			names := strings_of(args)!
			return jinja.from_object(&TemplateAttributes{
				attributes: if method == 'only' {
					t.attributes.only(names)
				} else {
					t.attributes.except(names)
				}
			})
		}
		'has' {
			name := jinja.string_arg(state, one_arg(args)!)!
			return jinja.from_bool(t.attributes.has(name))
		}
		'get' {
			name := jinja.string_arg(state, one_arg(args)!)!
			value := t.attributes.get(name) or { return jinja.none_value }
			return match value.kind {
				.text { jinja.from_str(value.text) }
				.html { jinja.from_safe_string(value.text) }
				.flag { jinja.from_bool(value.flag) }
			}
		}
		else {
			return jinja.error_of(.unknown_method)
		}
	}
}

// attributes_helper is `attributes(attrs)`: a component's attributes from
// a map of names and values, or the attributes it was given.
fn attributes_helper(mut state jinja.State, args []jinja.Value) !jinja.Value {
	if args.len > 1 {
		return jinja.error_of(.too_many_arguments)
	}
	if args.len == 1 {
		given := args[0]
		if o := given.as_object() {
			if o is TemplateAttributes {
				return given
			}
		}
		if !given.is_undefined() && !given.is_none() {
			mut attributes := Attributes{}
			insert_map(mut attributes, given)!
			return jinja.from_object(&TemplateAttributes{
				attributes: attributes
			})
		}
	}
	return jinja.from_object(&TemplateAttributes{})
}

fn insert_map(mut attributes Attributes, m jinja.Value) ! {
	if m.kind() != .map {
		return jinja.new_error(.invalid_operation, 'attributes are a map of names and values, not ${m.kind()}')
	}
	mut it := m.try_iter()!
	for {
		name := it.next() or { break }
		value := m.get_item(name)!
		insert_attribute(mut attributes, name.display(), value)!
	}
}

fn insert_attribute(mut attributes Attributes, name string, value jinja.Value) ! {
	kind := value.kind()
	attribute := match kind {
		.undefined, .none_ {
			AttributeValue{
				kind: .flag
				flag: false
			}
		}
		.bool {
			AttributeValue{
				kind: .flag
				flag: value.is_true()
			}
		}
		.string {
			if value.is_safe() {
				AttributeValue{
					kind: .html
					text: value.display()
				}
			} else {
				AttributeValue{
					kind: .text
					text: value.display()
				}
			}
		}
		.seq, .map {
			if name != 'class' {
				return jinja.new_error(.invalid_operation, 'the attribute `${name}` is a ${kind}: only `class` may be a list or map')
			}
			AttributeValue{
				kind: .text
				text: classes(value)!.join(' ')
			}
		}
		.number {
			AttributeValue{
				kind: .text
				text: value.display()
			}
		}
		else {
			return jinja.new_error(.invalid_operation, 'the attribute `${name}` is a ${kind}: only `class` may be a list or map')
		}
	}
	attributes.insert(name, attribute) or { return jinja.new_error(.invalid_operation, err.msg()) }
}

fn classes(value jinja.Value) ![]string {
	mut out := []string{}
	match value.kind() {
		.map {
			mut it := value.try_iter()!
			for {
				class := it.next() or { break }
				if value.get_item(class)!.is_true() {
					out << class.display()
				}
			}
		}
		.seq {
			mut it := value.try_iter()!
			for {
				item := it.next() or { break }
				out << classes_of(item)!
			}
		}
		else {
			out << classes_of(value)!
		}
	}
	return out
}

fn classes_of(item jinja.Value) ![]string {
	return match item.kind() {
		.map {
			classes(item)!
		}
		.undefined, .none_ {
			[]string{}
		}
		.bool {
			if item.is_true() {
				return jinja.new_error(.invalid_operation, 'a class is a string, or a map of classes to conditions, not a bool')
			}
			[]string{}
		}
		.string, .number {
			[item.display()]
		}
		else {
			return jinja.new_error(.invalid_operation, 'a class is a string, or a map of classes to conditions, not a ${item.kind()}')
		}
	}
}
