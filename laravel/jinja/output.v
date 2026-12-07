module jinja

import strings

// AutoEscapeKind is a kind of auto escaping.
pub enum AutoEscapeKind {
	none_
	html
	json
	custom
}

// AutoEscape is how a template escapes what it prints, as MiniJinja's: not
// at all, for HTML, for JSON, or a custom format named for a formatter of
// the application's (`auto_escape_custom('markdown')`), which the default
// formatter refuses.
pub struct AutoEscape {
pub:
	kind AutoEscapeKind
	name string
}

pub const auto_escape_none = AutoEscape{}
pub const auto_escape_html = AutoEscape{
	kind: .html
}
pub const auto_escape_json = AutoEscape{
	kind: .json
}

// auto_escape_custom is a custom escaping format called name.
pub fn auto_escape_custom(name string) AutoEscape {
	return AutoEscape{
		kind: .custom
		name: name
	}
}

pub fn (a AutoEscape) debug_name() string {
	return match a.kind {
		.none_ { 'None' }
		.html { 'Html' }
		.json { 'Json' }
		.custom { 'Custom(${debug_str(a.name)})' }
	}
}

// UndefinedBehavior is how templates treat undefined values, as
// MiniJinja's.
pub enum UndefinedBehavior {
	lenient
	chainable
	semi_strict
	strict
}

fn (u UndefinedBehavior) handle_undefined(parent_was_undefined bool) !Value {
	if u == .chainable || !parent_was_undefined {
		return undefined
	}
	return error_of(.undefined_error)
}

fn (u UndefinedBehavior) is_true(v Value) !bool {
	if u == .strict && v.repr == .undefined && !v.flag {
		return error_of(.undefined_error)
	}
	return v.is_true()
}

fn (u UndefinedBehavior) try_iter(v Value) !ValueIter {
	u.assert_iterable(v)!
	return v.try_iter()
}

fn (u UndefinedBehavior) assert_iterable(v Value) ! {
	if (u == .strict || u == .semi_strict) && v.repr == .undefined && !v.flag {
		return error_of(.undefined_error)
	}
}

fn (u UndefinedBehavior) assert_value_not_undefined(v Value) ! {
	if (u == .strict || u == .semi_strict) && v.repr == .undefined && !v.flag {
		return error_of(.undefined_error)
	}
}

// Output is where a template writes, with captures for set blocks,
// filter blocks and macros.
pub struct Output {
mut:
	buf           strings.Builder = strings.new_builder(256)
	capture_stack []?strings.Builder
}

fn new_output() Output {
	return Output{}
}

// null_output writes nowhere.
fn null_output() Output {
	return Output{
		capture_stack: [?strings.Builder(none)]
	}
}

fn (mut o Output) begin_capture(mode CaptureMode) {
	o.capture_stack << if mode == .capture {
		?strings.Builder(strings.new_builder(64))
	} else {
		?strings.Builder(none)
	}
}

fn (mut o Output) end_capture(auto_escape AutoEscape) Value {
	top := o.capture_stack.pop()
	if mut captured := top {
		s := captured.str()
		if auto_escape.kind != .none_ {
			return from_safe_string(s)
		}
		return from_str(s)
	}
	return undefined
}

fn (o &Output) is_discarding() bool {
	if o.capture_stack.len == 0 {
		return false
	}
	return o.capture_stack.last() == none
}

pub fn (mut o Output) write_str(s string) {
	if o.capture_stack.len == 0 {
		o.buf.write_string(s)
		return
	}
	idx := o.capture_stack.len - 1
	if mut b := o.capture_stack[idx] {
		b.write_string(s)
		o.capture_stack[idx] = b
	}
}

fn (mut o Output) result() string {
	return o.buf.str()
}

// HTML escaping, as MiniJinja's HtmlEscape (from askama-escape).
fn html_escape(s string) string {
	mut out := strings.new_builder(s.len + 16)
	for c in s.bytes() {
		match c {
			`<` { out.write_string('&lt;') }
			`>` { out.write_string('&gt;') }
			`&` { out.write_string('&amp;') }
			`"` { out.write_string('&quot;') }
			`'` { out.write_string('&#x27;') }
			`/` { out.write_string('&#x2f;') }
			else { out.write_u8(c) }
		}
	}
	return out.str()
}

fn needs_html_escaping(s string) bool {
	for c in s.bytes() {
		if c in [`<`, `>`, `&`, `"`, `'`, `/`] {
			return true
		}
	}
	return false
}

// write_escaped prints a value as the auto-escape mode asks; a safe string
// is printed as it is.
fn write_escaped(mut out Output, auto_escape AutoEscape, value Value) ! {
	if value.repr == .string && value.flag {
		out.write_str(value.s)
		return
	}
	match auto_escape.kind {
		.none_ {
			out.write_str(value.display())
		}
		.html {
			match value.repr {
				.u64, .i64, .bool {
					out.write_str(value.display())
					return
				}
				else {}
			}
			if s := value.as_str() {
				if !needs_html_escaping(s) {
					out.write_str(s)
				} else {
					out.write_str(html_escape(s))
				}
			} else if value.kind() in [.undefined, .none_, .bool, .number] {
				out.write_str(value.display())
			} else {
				out.write_str(html_escape(value.display()))
			}
		}
		.json {
			out.write_str(to_json(value, -1)!)
		}
		.custom {
			return new_error(.invalid_operation, "Default formatter does not know how to format to custom format '${auto_escape.name}'")
		}
	}
}

// escape_formatter writes a value as templates print it by default:
// escaped for the state's auto escaping, as MiniJinja's escape_formatter.
pub fn escape_formatter(mut out Output, state &State, value Value) ! {
	write_escaped(mut out, state.auto_escape, value)!
}
