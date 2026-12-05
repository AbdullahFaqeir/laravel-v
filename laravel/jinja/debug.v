module jinja

import strings

// DebugInfo is what an error keeps to show where it happened: the
// template's source and the variables it referenced.
pub struct DebugInfo {
pub mut:
	template_source   ?string
	referenced_locals map[string]Value
	referenced_order  []string
}

// pretty_debug writes a value as Rust's alternate Debug does ({:#?}),
// nested at a depth of four-space indents.
pub fn pretty_debug(v Value, depth int) string {
	if v.repr != .object {
		return v.debug()
	}
	o := v.obj or { return v.debug() }
	if s := o.render() {
		return s
	}
	inner := '    '.repeat(depth + 1)
	pad := '    '.repeat(depth)
	match o.repr() {
		.map {
			pairs := object_try_iter_pairs(o) or { []Pair{} }
			if pairs.len == 0 {
				return '{}'
			}
			mut out := strings.new_builder(64)
			out.write_string('{\n')
			for p in pairs {
				out.write_string(inner)
				out.write_string(pretty_debug(p.key, depth + 1))
				out.write_string(': ')
				out.write_string(pretty_debug(p.value, depth + 1))
				out.write_string(',\n')
			}
			out.write_string(pad)
			out.write_u8(`}`)
			return out.str()
		}
		.seq, .iterable {
			if _ := object_len(o) {
				mut it := object_try_iter(o) or { return '[]' }
				items := it.collect()
				return pretty_list(items, depth)
			}
		}
		else {}
	}
	return o.object_name()
}

fn pretty_list(items []Value, depth int) string {
	if items.len == 0 {
		return '[]'
	}
	inner := '    '.repeat(depth + 1)
	pad := '    '.repeat(depth)
	mut out := strings.new_builder(64)
	out.write_string('[\n')
	for item in items {
		out.write_string(inner)
		out.write_string(pretty_debug(item, depth + 1))
		out.write_string(',\n')
	}
	out.write_string(pad)
	out.write_u8(`]`)
	return out.str()
}

// centered pads text on both sides with fill to a width, as Rust's
// `{:-^79}`.
fn centered(text string, fill string, width int) string {
	n := text.runes().len
	if n >= width {
		return text
	}
	left := (width - n) / 2
	right := width - n - left
	return fill.repeat(left) + text + fill.repeat(right)
}

// rust_lines splits text into lines as Rust's str::lines does.
fn rust_lines(s string) []string {
	if s.len == 0 {
		return []
	}
	mut parts := s.split('\n')
	if s.ends_with('\n') {
		parts.pop()
	}
	return parts.map(if it.ends_with('\r') { it[..it.len - 1] } else { it })
}

// display_debug_info renders the source around an error and the
// variables it referenced, as MiniJinja's render_debug_info.
pub fn (e TemplateError) display_debug_info() string {
	info := e.debug_info or { return '' }
	mut out := strings.new_builder(512)
	if source := info.template_source {
		name := e.name or { '' }
		base := name.split_any('/\\').last()
		title := ' ${base} '
		out.write_u8(`\n`)
		out.write_string(centered(title, '-', 79))
		out.write_u8(`\n`)
		lines := rust_lines(source)
		idx := sat_sub(e.line() or { 1 }, 1)
		skip := sat_sub(idx, 3)
		take := if idx < 3 { idx } else { 3 }
		for i in skip .. skip + take {
			if i < lines.len {
				out.write_string('${i + 1:4} | ${lines[i]}\n')
			}
		}
		if idx < lines.len {
			out.write_string('${idx + 1:4} > ${lines[idx]}\n')
		}
		if span := e.span {
			if span.start_line == span.end_line {
				out.write_string('     i ${' '.repeat(span.start_col)}${'^'.repeat(span.end_col - span.start_col)} ${e.kind.description()}\n')
			}
		}
		for i in idx + 1 .. idx + 4 {
			if i < lines.len {
				out.write_string('${i + 1:4} | ${lines[i]}\n')
			}
		}
		out.write_string('~'.repeat(79))
	}
	out.write_u8(`\n`)
	if info.referenced_locals.len == 0 {
		out.write_string('No referenced variables')
	} else {
		mut keys := info.referenced_locals.keys()
		keys.sort()
		out.write_string('Referenced variables: {\n')
		for k in keys {
			out.write_string('    ${k}: ${pretty_debug(info.referenced_locals[k] or { undefined },
				1)},\n')
		}
		out.write_u8(`}`)
	}
	out.write_u8(`\n`)
	out.write_string('-'.repeat(79))
	return out.str()
}
