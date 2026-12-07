// MiniJinja's optional features: custom_syntax, fuel and unicode
// (tests/test_templates.rs, tests/test_fuel.rs).
module jinja

fn test_custom_syntax() {
	mut env := new_environment()
	env.set_syntax(SyntaxConfig.builder()
		.block_delimiters('{', '}')
		.variable_delimiters('\${', '}')
		.comment_delimiters('{*', '*}')
		.build()!)
	value := env.render_str('{for x in range(3)}\${x}{endfor}{* nothing *}', from_json('{}')!)!
	assert value == '012'
}

fn test_custom_syntax_raw_and_latex() {
	mut env := new_environment()
	env.set_syntax(SyntaxConfig.builder()
		.block_delimiters('\\BLOCK{', '}')
		.variable_delimiters('\\VAR{', '}')
		.comment_delimiters('\\#{', '}')
		.build()!)
	src := '\\begin{itemize}\n\\BLOCK{for item in seq}\n  \\item \\VAR{item}\n\\BLOCK{endfor}\n\\end{itemize}'
	got := env.render_str(src, from_json('{"seq":[1,2]}')!)!
	assert got == '\\begin{itemize}\n\n  \\item 1\n\n  \\item 2\n\n\\end{itemize}'
	raw := env.render_str('\\BLOCK{raw}\\VAR{x}\\BLOCK{endraw}', from_json('{}')!)!
	assert raw == '\\VAR{x}'
}

// The line statement and line comment example of syntax.rs's docs.
fn test_line_statements_and_comments() {
	mut env := new_environment()
	env.set_syntax(SyntaxConfig.builder()
		.line_statement_prefix('#')
		.line_comment_prefix('##')
		.build()!)
	src := '## This block is\n## completely removed\n<ul>\n  # for item in [1, 2]\n    ## this is a comment that is also removed including leading whitespace\n    <li>{{ item }}\n  # endfor\n</ul>'
	got := env.render_str(src, from_json('{}')!)!
	assert got == '<ul>\n    <li>1\n    <li>2\n</ul>'
	// A line statement spans lines inside brackets, and the end of the
	// source ends one.
	got2 := env.render_str('# set x = [1,\n  2]\n{{ x }}\n# if true\nyes\n# endif', from_json('{}')!)!
	assert got2 == '[1, 2]\nyes\n'
}

fn test_basic_fuel() {
	mut env := new_environment()
	assert env.fuel() == none
	env.set_fuel(100)
	assert env.fuel()? == 100
	env.add_template('test', '{% for x in seq %}{{ x }}\n{% endfor %}')!
	t := env.get_template('test')!
	rv := t.render(from_json('{"seq":[0,1,2,3,4,5,6,7,8,9,10,11,12,13,14]}')!)!
	assert rv.split_into_lines().len == 15
	t.render(from_json('{"seq":[0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19]}')!) or {
		e := as_template_error(err)
		assert e.kind == .out_of_fuel
		assert e.kind.description() == 'engine ran out of fuel'
		return
	}
	assert false, 'rendered'
}

fn test_macro_fuel() {
	mut env := new_environment()
	env.set_fuel(100)
	env.add_template('test', '
        {% macro x() %}{% for item in range(5) %}...{% endfor %}{% endmacro %}
        {% for count in range(macros) %}{{ x() }}{% endfor %}
    ')!
	t := env.get_template('test')!
	t.render(from_json('{"macros":3}')!)!
	t.render(from_json('{"macros":5}')!) or {
		assert as_template_error(err).kind == .out_of_fuel
		return
	}
	assert false, 'rendered'
}

fn test_fuel_levels() {
	mut env := new_environment()
	env.add_template('t', '{{ 1 }}')!
	t := env.get_template('t')!
	assert t.new_state().fuel_levels() == none
	env.set_fuel(10)
	t2 := env.get_template('t')!
	_, state := t2.render_captured(from_json('{}')!)!
	consumed, remaining := state.fuel_levels() or { panic('no fuel') }
	assert consumed > 0
	assert consumed + remaining == 10
}

fn test_dotted_integer_lookup_midchain_unicode() {
	mut env := new_environment()
	env.unicode = true
	assert env.render_str('{{ data.0.α }}', from_json('{"data":[{"α":"ok"}]}')!)! == 'ok'
	// Without it, α is not an identifier.
	env.unicode = false
	env.render_str('{{ data.0.α }}', from_json('{"data":[{"α":"ok"}]}')!) or {
		assert as_template_error(err).kind == .syntax_error
		return
	}
	assert false, 'rendered'
}

fn test_unicode_sort() {
	mut env := new_environment()
	ctx := from_json('{"x":["Äb","äa"]}')!
	// By default only ASCII letters are lowered: Ä sorts before ä.
	assert env.render_str('{{ x|sort }}', ctx)! == '["Äb", "äa"]'
	env.unicode = true
	assert env.render_str('{{ x|sort }}', ctx)! == '["äa", "Äb"]'
	assert env.render_str('{{ x|sort(case_sensitive=true) }}', ctx)! == '["Äb", "äa"]'
}

// test_filters.rs's test_escape_filter_custom_formatter.
fn test_escape_filter_custom_formatter() {
	mut env := new_environment()
	env.default_auto_escape = fn (name string) AutoEscape {
		return auto_escape_custom('Markdown')
	}
	env.formatter = fn (mut out Output, state &State, value Value) ! {
		if value.is_safe() && value.kind() == .string {
			out.write_str(value.as_str() or { '' })
			return
		}
		ae := state.current_auto_escape()
		if ae.kind == .custom && ae.name == 'Markdown' {
			out.write_str(value.str().replace('*', '\\*'))
			return
		}
		escape_formatter(mut out, state, value)!
	}
	ctx := from_json('{"value":"*"}')!
	assert env.template_from_str('{{ value|e }}')!.render(ctx)! == '\\*'
	assert env.template_from_str('{% autoescape false %}{{ value|e }}{% endautoescape %}')!.render(ctx)! == '\\*'
	mut m := new_value_map()
	m.insert(from_str('value'), from_str('*'))
	m.insert(from_str('values'), from_seq([from_safe_string('ok'), from_str('end')]))
	tmpl := env.template_from_str("{{ '%s'|safe|format(value) }}|{{ values|join('*') }}")!
	assert tmpl.render(from_map(m))! == '\\*|ok\\*end'
	// The default formatter refuses a custom format.
	mut plain := new_environment()
	plain.default_auto_escape = fn (name string) AutoEscape {
		return auto_escape_custom('Markdown')
	}
	plain.render_str('{{ 1 }}', ctx) or {
		assert err.msg().contains("Default formatter does not know how to format to custom format 'Markdown'"), err.msg()
		assert auto_escape_custom('Markdown').debug_name() == 'Custom("Markdown")'
		return
	}
	assert false, 'rendered'
}
