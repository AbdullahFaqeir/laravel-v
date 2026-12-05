// MiniJinja's template snapshots (tests/test_templates.rs, test_vm).
module jinja

import os

fn render_error(prefix string, err IError) string {
	e := as_template_error(err)
	mut out := '${prefix}\n\n${e.debug()}\n\n${e.msg()}${e.display_debug_info()}\n'
	mut src := e.source
	for {
		s := src or { break }
		se := as_template_error(s)
		out += '\ncaused by: ${se.msg()}${se.display_debug_info()}\n'
		src = se.source
	}
	return out
}

// one_shot_iterator is an iterator that yields 0, 1, 2 once, across all
// its iterations, as the Rust harness's.
fn one_shot_iterator() Value {
	mut st := &SliceState{
		items: [from_i64(0), from_i64(1), from_i64(2)]
	}
	return make_iterable(fn [mut st] () ValueIter {
		return ValueIter{
			next_fn: fn [mut st] () ?Value {
				if st.pos >= st.items.len {
					return none
				}
				v := st.items[st.pos]
				st.pos++
				return v
			}
		}
	}, -1)
}

// insta_normalize is how insta compares snapshots: leading newlines and
// trailing whitespace don't count.
fn insta_normalize(s string) string {
	return s.trim_left('\r\n').trim_right(' \t\r\n').replace('\r\n', '\n')
}

fn tpl_snapshot_body(path string) string {
	text := os.read_file(path) or { panic(err) }
	parts := text.split_nth('\n---\n', 2)
	return parts[1].trim_right('\n')
}

fn snapshot_case(dir string, name string) ?string {
	contents := os.read_file(os.join_path(dir, 'inputs', name)) or { panic(err) }
	parts := contents.split_nth('\n---\n', 2)
	ctx := from_json(parts[0]) or { panic('${name}: ${err.msg()}') }
	mut doc := ctx
	settings := settings_of_value(doc)
	if settings.custom_syntax {
		return none
	}
	mut env := new_environment()
	env.add_function('get_args', fn (mut state State, args []Value) !Value {
		return from_seq(args)
	})
	// The Rust harness's closure prints with its Rust type name.
	env.globals['get_args'] = from_function('test_templates::test_vm::{{closure}}::{{closure}}',
		fn (mut state State, args []Value) !Value {
		return from_seq(args)
	})
	env.undefined_behavior = match settings.undefined {
		'strict' { UndefinedBehavior.strict }
		'chainable' { UndefinedBehavior.chainable }
		else { UndefinedBehavior.lenient }
	}
	env.ws_config = WhitespaceConfig{
		keep_trailing_newline: settings.keep_trailing_newline
		lstrip_blocks:         settings.lstrip_blocks
		trim_blocks:           settings.trim_blocks
	}
	refs := os.join_path(dir, 'inputs', 'refs')
	for ref in os.ls(refs) or { []string{} } {
		if ref.ends_with('.txt') || ref.ends_with('.html') {
			env.add_template(ref, os.read_file(os.join_path(refs, ref)) or { panic(err) }) or {
				panic('${ref}: ${err.msg()}')
			}
		}
	}
	content := parts[1]
	env.add_template(name, content) or { return render_error('!!!SYNTAX ERROR!!!', err) }
	tmpl := env.get_template(name) or { panic(err) }
	mut m := new_value_map()
	m.insert(from_str('one_shot_iterator'), one_shot_iterator())
	if o := ctx.as_object() {
		for p in object_try_iter_pairs(o) or { []Pair{} } {
			m.insert(p.key, p.value)
		}
	}
	rendered := tmpl.render(from_map(m)) or { return render_error('!!!ERROR!!!', err) }
	return rendered + '\n'
}

struct TplSettings {
mut:
	keep_trailing_newline bool
	lstrip_blocks         bool
	trim_blocks           bool
	custom_syntax         bool
	undefined             string
}

fn settings_of_value(ctx Value) TplSettings {
	mut s := TplSettings{}
	st := ctx.get_attr('\$settings') or { return s }
	if st.is_undefined() {
		return s
	}
	for key in ['markers', 'line_statement_prefix', 'line_comment_prefix'] {
		v := st.get_attr(key) or { undefined }
		if !v.is_undefined() && !v.is_none() {
			s.custom_syntax = true
		}
	}
	s.keep_trailing_newline = (st.get_attr('keep_trailing_newline') or { undefined }).is_true()
	s.lstrip_blocks = (st.get_attr('lstrip_blocks') or { undefined }).is_true()
	s.trim_blocks = (st.get_attr('trim_blocks') or { undefined }).is_true()
	u := st.get_attr('undefined') or { undefined }
	if us := u.as_str() {
		s.undefined = us
	}
	return s
}

fn test_template_snapshots() {
	dir := os.join_path(@DIR, 'testdata')
	only := os.getenv('JINJA_ONLY')
	mut checked := 0
	mut failures := []string{}
	mut names := os.ls(os.join_path(dir, 'inputs')) or { panic(err) }
	names.sort()
	for name in names {
		if os.is_dir(os.join_path(dir, 'inputs', name)) {
			continue
		}
		if only != '' && name != only {
			continue
		}
		got := snapshot_case(dir, name) or { continue }
		want := tpl_snapshot_body(os.join_path(dir, 'snapshots', 'test_templates__vm@${name}.snap'))
		if insta_normalize(got) != insta_normalize(want) {
			failures << '=== ${name}\n--- got\n${got}\n--- want\n${want}'
		}
		checked++
	}
	if failures.len > 0 {
		os.write_file('/tmp/jinja_failures.txt', failures.join('\n\n')) or {}
	}
	assert failures.len == 0, '${failures.len} of ${checked} snapshots differ (see /tmp/jinja_failures.txt); first:\n${failures[0]}'
}

// fragment_case renders the "fragment" block of a fragment-inputs case
// after rendering the whole template, as the Rust test_vm_block_fragments.
fn fragment_case(dir string, name string) string {
	contents := os.read_file(os.join_path(dir, 'fragment-inputs', name)) or { panic(err) }
	parts := contents.split_nth('\n---\n', 2)
	ctx := from_json(parts[0]) or { panic('${name}: ${err.msg()}') }
	mut env := new_environment()
	refs := os.join_path(dir, 'fragment-inputs', 'refs')
	for ref in os.ls(refs) or { []string{} } {
		if ref.ends_with('.txt') || ref.ends_with('.html') {
			env.add_template(ref, os.read_file(os.join_path(refs, ref)) or { panic(err) }) or {
				panic('${ref}: ${err.msg()}')
			}
		}
	}
	env.add_template(name, parts[1]) or { return render_error('!!!SYNTAX ERROR!!!', err) }
	tmpl := env.get_template(name) or { panic(err) }
	_, st := tmpl.render_captured(ctx) or { return render_error('!!!ERROR!!!', err) }
	mut state := unsafe { st }
	rendered := state.render_block('fragment') or { return render_error('!!!ERROR!!!', err) }
	return rendered + '\n'
}

fn test_block_fragment_snapshots() {
	dir := os.join_path(@DIR, 'testdata')
	mut failures := []string{}
	mut checked := 0
	for name in os.ls(os.join_path(dir, 'fragment-inputs')) or { []string{} } {
		if os.is_dir(os.join_path(dir, 'fragment-inputs', name)) {
			continue
		}
		got := fragment_case(dir, name)
		want := tpl_snapshot_body(os.join_path(dir, 'snapshots', 'test_templates__vm_block_fragments@${name}.snap'))
		if insta_normalize(got) != insta_normalize(want) {
			failures << '=== ${name}\n--- got\n${got}\n--- want\n${want}'
		}
		checked++
	}
	assert checked == 6
	assert failures.len == 0, failures.join('\n\n')
}
