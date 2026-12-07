module jinja

import math
import math.big

// Ported from the inline tests of MiniJinja's tests: test_templates.rs,
// test_undefined.rs and the files named above their sections.

// ctx builds a context from JSON.
fn ctx(json string) Value {
	return from_json(json) or { panic(err) }
}

fn empty_ctx() Value {
	return from_map(new_value_map())
}

// rnd is MiniJinja's render! macro: a template rendered in a new
// environment.
fn rnd(source string, c Value) string {
	env := new_environment()
	return env.render_str(source, c) or { panic(err.msg()) }
}

fn test_custom_filter() {
	mut env := new_environment()
	env.add_filter('test', fn (mut state State, args []Value) !Value {
		mut a := new_args(args, false)
		v := a.value()!
		a.done()!
		return from_str('[${v.display()}]')
	})
	env.add_template('test', '{{ var|test }}')!
	tmpl := env.get_template('test')!
	assert tmpl.render(ctx('{"var": 42}'))! == '[42]'
}

fn test_dotted_integer_lookup() {
	assert rnd('{{ [1, 2].0 }}', empty_ctx()) == '1'
	assert rnd('{{ [1, 2].1 }}', empty_ctx()) == '2'
}

fn test_chained_comparisons() {
	assert rnd('{{ x not in y != z }}', ctx('{"x": "foo", "y": "bar", "z": "foo"}')) == 'True'
	assert rnd('{{ x not in y != y }}', ctx('{"x": "foo", "y": "bar"}')) == 'False'
	assert rnd('{{ lhs != rhs != lhs }}', ctx('{"lhs": 1, "rhs": 2}')) == 'True'
	assert rnd('{{ needle in haystack in seq }}', ctx('{"needle": "o", "haystack": "foo", "seq": ["foo"]}')) == 'True'
	assert rnd('{{ needle in haystack == true }}', ctx('{"needle": "f", "haystack": "foo"}')) == 'False'

	mut env := new_environment()
	env.add_function('inc', fn (mut state State, args []Value) !Value {
		old := state.get_temp('chained_comparison_counter') or { from_i64(0) }
		new := from_i64((old.as_i64() or { 0 }) + 1)
		state.set_temp('chained_comparison_counter', new)
		return new
	})
	assert env.render_str('{{ 0 < inc() < 2 }}', empty_ctx())! == 'True'
	assert env.render_str('{{ 2 < inc() < fail() }}', empty_ctx())! == 'False'
}

fn test_dotted_integer_lookup_midchain() {
	assert rnd('{{ msgs.0.role }}', ctx('{"msgs": [{"role": "user"}]}')) == 'user'
	mut rows := []string{}
	for i in 0 .. 11 {
		rows << '{"name": "r${i}"}'
	}
	assert rnd('{{ rows.10.name }}', ctx('{"rows": [${rows.join(',')}]}')) == 'r10'
	mut many := []string{}
	for _ in 0 .. 1001 {
		many << '{"name": "r1000"}'
	}
	assert rnd('{{ rows.1_000.name }}', ctx('{"rows": [${many.join(',')}]}')) == 'r1000'
	assert rnd('{{ data.0._meta }}', ctx('{"data": [{"_meta": "x"}]}')) == 'x'
	assert rnd('{{ 1.0 + 0 }}', empty_ctx()) == '1.0'
	assert rnd('{{ 42. + 0 }}', empty_ctx()) == '42.0'
	assert rnd('{{ 1.e5 }}', empty_ctx()) == '100000.0'
	assert rnd('{{ 1.E5 }}', empty_ctx()) == '100000.0'
	assert rnd('{{ 1.e+5 }}', empty_ctx()) == '100000.0'
	assert rnd('{{ 1.E-3 }}', empty_ctx()) == '0.001'
}

// LetterStruct is the Rust tests' MyStruct: attributes a and b, listed in
// a given order.
struct LetterStruct {
	ObjectBase
	values map[string]string
	order  []string
}

fn (o &LetterStruct) get_value(key Value) ?Value {
	k := key.as_str()?
	return from_str(o.values[k] or { return none })
}

fn (o &LetterStruct) enumerate() Enumerator {
	return enumerate_values(o.order.map(from_str(it)))
}

fn test_items_and_dictsort_with_structs() {
	x := from_object(&LetterStruct{
		values: {
			'a': 'A'
			'b': 'B'
		}
		order:  ['b', 'a']
	})
	mut m := new_value_map()
	m.insert(from_str('x'), x)
	assert rnd('{{ x|items }}', from_map(m)) == '[["b", "B"], ["a", "A"]]'
	assert rnd('{{ x|dictsort }}', from_map(m)) == '[["a", "A"], ["b", "B"]]'
}

fn test_urlencode_with_struct() {
	x := from_object(&LetterStruct{
		values: {
			'a': 'a 1'
			'b': 'b 2'
		}
		order:  ['a', 'b']
	})
	mut m := new_value_map()
	m.insert(from_str('x'), x)
	assert rnd('{{ x|urlencode }}', from_map(m)) == 'a=a%201&b=b%202'
}

fn test_single() {
	mut env := new_environment()
	env.add_template('simple', 'Hello {{ name }}!')!
	tmpl := env.get_template('simple')!
	assert tmpl.render(ctx('{"name": "Peter"}'))! == 'Hello Peter!'
}

fn test_values_scientific_notation() {
	mut env := new_environment()
	env.add_template('sci1', 'VALUE = {{ value or -12.4E-4 }}')!
	mut tmpl := env.get_template('sci1')!
	assert tmpl.render(ctx('{"value": -12.4E-3}'))! == 'VALUE = -0.0124'
	tmpl.render(empty_ctx())!
	for i, src in ['VALUE = {{ value or 1.4E4 }}', 'VALUE = {{ value or 1.4e+4}}', 'VALUE = {{ 1.4+4}}',
		'VALUE = {{ 1.4+1E-1}}', 'VALUE = {{ 1.0E0+1.0}}'] {
		env.add_template('sci${i + 2}', src)!
		tmpl = env.get_template('sci${i + 2}')!
		tmpl.render(empty_ctx())!
	}
}

fn test_auto_escaping() {
	mut env := new_environment()
	env.add_template('index.html', '{{ var }}')!
	env.add_template('index.js', '{{ var }}')!
	env.add_template('index.txt', '{{ var }}')!
	mut tmpl := env.get_template('index.html')!
	assert tmpl.render(ctx('{"var": "<script>"}'))! == '&lt;script&gt;'
	tmpl = env.get_template('index.js')!
	assert tmpl.render(ctx('{"var": "foo\\"bar\'baz"}'))! == '"foo\\"bar\'baz"'
	assert tmpl.render(ctx('{"var": [true, "<foo>", null]}'))! == '[true,"<foo>",null]'
	tmpl = env.get_template('index.txt')!
	assert tmpl.render(ctx('{"var": "foo\\"bar\'baz"}'))! == 'foo"bar\'baz'
}

fn test_loop_changed() {
	rv := rnd('
        {%- for i in items -%}
          {% if loop.changed(i) %}{{ i }}{% endif %}
        {%- endfor -%}
        ',
		ctx('{"items": [1, 1, 1, 2, 3, 4, 4, 5]}'))
	assert rv == '12345'
}

fn sorted_set(items []string) []string {
	mut s := items.clone()
	s.sort()
	return s
}

fn test_undeclared_variables() {
	mut env := new_environment()
	env.add_template('demo', '{% set x = foo %}{{ x }}{{ bar.baz }}{{ bar.blub }}
        {% macro blah() %}{{ macro_x }}{{ caller() }}{% endmacro %}')!
	tmpl := env.get_template('demo')!
	assert sorted_set(tmpl.undeclared_variables(false)) == sorted_set(['foo', 'bar', 'macro_x'])
	assert sorted_set(tmpl.undeclared_variables(true)) == sorted_set(['foo', 'bar.baz', 'bar.blub',
		'macro_x'])
}

fn test_undeclared_variables_bug() {
	mut env := new_environment()
	env.add_template('demo', '
        {% for item in content.products.items() %}
          {{ foo.bar }}
          {{ item.name }}  // this used to cause a loop
        {% endfor %}
    ')!
	tmpl := env.get_template('demo')!
	assert sorted_set(tmpl.undeclared_variables(true)) == sorted_set(['foo.bar', 'content.products.items'])
}

fn test_undeclared_variables_macro_bug() {
	mut env := new_environment()
	env.add_template('demo', '
        {% macro bar(a) %}
            {{ a }}
        {% endmacro %}
        {% call (b) bar() %}
            {{ b }}
        {% endcall %}
        {{ a }} {{ b }}
    ')!
	tmpl := env.get_template('demo')!
	assert sorted_set(tmpl.undeclared_variables(true)) == ['a', 'b']
}

fn test_block_fragments() {
	mut env := new_environment()
	env.add_template('demo', 'I am outside the fragment{% block foo %}foo{% endblock %}So am I!')!
	tmpl := env.get_template('demo')!
	assert tmpl.render(empty_ctx())! == 'I am outside the fragmentfooSo am I!'
	_, st := tmpl.render_captured(empty_ctx())!
	mut state := unsafe { st }
	assert state.render_block('foo')! == 'foo'
}

fn test_state() {
	mut env := new_environment()
	env.add_template('foo.html', '
        {% set global = variable * 2 %}
        {% macro something() %}{{ global }}{% endmacro %}
        {% block baz %}[{{ global }}]{% endblock %}
    ')!
	template := env.get_template('foo.html')!
	_, st := template.render_captured(ctx('{"variable": 23}'))!
	mut state := unsafe { st }
	assert state.lookup('range') != none
	assert 'range' !in state.exports()
	g := state.lookup('global') or { panic('no global') }
	assert values_equal(g, from_i64(46))
	assert state.call_macro('something', [])! == '46'
	assert state.render_block('baz')! == '[46]'
}

fn test_render_and_return_state() {
	env := new_environment()
	tmpl := env.template_from_str('{% for x in range(3) %}Hello {{ name }}!\n{% endfor %}{% set x = 1 %}')!
	rv, state := tmpl.render_captured(ctx('{"name": "Foo"}'))!
	assert rv == 'Hello Foo!\nHello Foo!\nHello Foo!\n'
	x := state.lookup('x') or { panic('no x') }
	assert values_equal(x, from_i64(1))
}

fn test_loop_locals_do_not_persist_between_iterations() {
	assert rnd('{% for x in [1, 2] %}{% if loop.first %}{% set y = x %}{% endif %}[{{ y }}]{% endfor %}',
		empty_ctx()) == '[1][]'
}

fn test_render_captured() {
	env := new_environment()
	tmpl := env.template_from_str('{% set foo = 42 %}{% macro bar() %}x{{ foo }}{% endmacro %}')!
	out, st := tmpl.render_captured(empty_ctx())!
	assert out == ''
	foo := st.lookup('foo') or { panic('no foo') }
	assert values_equal(foo, from_i64(42))
	mut state := unsafe { st }
	assert state.call_macro('bar', [])! == 'x42'
}

fn test_primitive_rendering() {
	assert rnd('{{ none }}|{{ true }}|{{ false }}', empty_ctx()) == 'None|True|False'
	assert rnd('{{ [none, true, false] }}', empty_ctx()) == '[None, True, False]'
	mut env := new_environment()
	env.default_auto_escape = fn (name string) AutoEscape {
		return auto_escape_html
	}
	assert env.render_str('{{ none }}|{{ true }}|{{ false }}', empty_ctx())! == 'None|True|False'
}

fn test_functions() {
	mut m := new_value_map()
	m.insert(from_str('f'), from_function('f', fn (mut state State, args []Value) !Value {
		return from_i64(42)
	}))
	c := from_map(m)
	assert rnd('{{ f() }}', c) == '42'
	assert rnd("{{ {'f': f}.f() }}", c) == '42'
	mut n := new_value_map()
	n.insert(from_str('f'), from_function('f', fn (mut state State, args []Value) !Value {
		return none_value
	}))
	assert rnd('{{ f() }}', from_map(n)) == 'None'
}

// FailingIteration yields 0 to 3 and then an invalid value.
struct FailingIteration {
	ObjectBase
}

fn (o &FailingIteration) repr() ObjectRepr {
	return .iterable
}

fn (o &FailingIteration) enumerate() Enumerator {
	mut items := [from_i64(0), from_i64(1), from_i64(2), from_i64(3)]
	items << from_error(new_error(.invalid_operation, 'failed during iteration'))
	return enumerate_values(items)
}

fn test_invalid_value_iteration() {
	env := new_environment()
	t := env.template_from_str('{% for item in iter %}[{{ item }}]{% endfor %}')!
	mut m := new_value_map()
	m.insert(from_str('iter'), from_object(&FailingIteration{}))
	mut out := new_output()
	if _, _ := t.eval(from_map(m), mut out) {
		assert false, 'expected an error'
	} else {
		e := as_template_error(err)
		assert out.result() == '[0][1][2][3]'
		assert e.kind == .invalid_operation
		assert e.detail or { '' } == 'failed during iteration'
	}
}

fn test_multiple_extended_includes_in_loop() {
	mut env := new_environment()
	env.add_template('dummy.txt', '{% block blk %}{% endblock %}')!
	env.add_template('include.txt', "{% extends 'dummy.txt' %}{% block blk %}{{ item }}{% endblock %}")!
	env.add_template('main.txt', "{% for item in range(3) %}{% include 'include.txt' %}{% endfor %}")!
	assert env.get_template('main.txt')!.render(empty_ctx())! == '012'
}

fn test_filter_caching() {
	mut env := new_environment()
	env.add_template('parent.txt', "{{ 'Hello Foo' | lower }}")!
	env.add_template('child.txt', "{% extends 'parent.txt' %}{% set dummy = 'a' | upper %}")!
	assert env.get_template('child.txt')!.render(empty_ctx())! == 'hello foo'
}

fn test_test_caching() {
	mut env := new_environment()
	env.add_template('parent.txt', '{{ 42 is odd }}')!
	env.add_template('child.txt', "{% extends 'parent.txt' %}{% set dummy = 23 is even %}")!
	assert env.get_template('child.txt')!.render(empty_ctx())! == 'False'
}


fn render_kind(env &Environment, source string, c Value) ErrorKind {
	if rv := env.render_str(source, c) {
		panic('expected an error, got ${rv}')
	} else {
		return as_template_error(err).kind
	}
}

fn env_with(behavior UndefinedBehavior) Environment {
	mut env := new_environment()
	env.undefined_behavior = behavior
	env.add_filter('test_rest_join', fn (mut state State, args []Value) !Value {
		return from_str(string_rest_args(state, args)!.join('|'))
	})
	env.add_filter('test_vec_join', fn (mut state State, args []Value) !Value {
		mut a := new_args(args, false)
		v := a.value()!
		a.done()!
		return from_str(string_list_arg(state, v)!.join('|'))
	})
	return env
}

fn add_echo_filter(mut env Environment, want UndefinedBehavior) {
	if want == .lenient {
		env.add_filter('test', fn (mut state State, args []Value) !Value {
			assert state.undefined_behavior() == .lenient
			value := string_arg(state, args[0])!
			assert value == ''
			return from_str(value)
		})
	} else {
		env.add_filter('test', fn (mut state State, args []Value) !Value {
			assert state.undefined_behavior() == .chainable
			value := string_arg(state, args[0])!
			assert value == ''
			return from_str(value)
		})
	}
}

fn test_lenient_undefined() {
	mut env := new_environment()
	add_echo_filter(mut env, .lenient)
	e := empty_ctx()
	assert env.undefined_behavior == .lenient
	assert env.render_str('<{{ true.missing_attribute }}>', e)! == '<>'
	assert render_kind(env, '{{ undefined.missing_attribute }}', e) == .undefined_error
	assert env.render_str('<{% for x in undefined %}...{% endfor %}>', e)! == '<>'
	assert env.render_str("{{ 'foo' is in(undefined) }}", e)! == 'False'
	assert env.render_str('<{{ undefined }}>', e)! == '<>'
	assert env.render_str('{{ not undefined }}', e)! == 'True'
	assert env.render_str('{{ undefined is undefined }}', e)! == 'True'
	assert env.render_str('{{ x.foo is undefined }}', ctx('{"x": {}}'))! == 'True'
	assert env.render_str('{{ undefined|list }}', e)! == '[]'
	assert env.render_str('<{{ undefined|test }}>', e)! == '<>'
	assert env.render_str('{{ 42 in undefined }}', e)! == 'False'
}

fn test_semi_strict_undefined() {
	env := env_with(.semi_strict)
	e := empty_ctx()
	assert render_kind(env, '{{ true.missing_attribute }}', e) == .undefined_error
	assert render_kind(env, '{{ undefined.missing_attribute }}', e) == .undefined_error
	assert render_kind(env, '<{% for x in undefined %}...{% endfor %}>', e) == .undefined_error
	assert render_kind(env, "{{ 'foo' is in(undefined) }}", e) == .undefined_error
	assert env.render_str('<{% if undefined %}42{% endif %}>', e)! == '<>'
	assert render_kind(env, '<{{ undefined }}>', e) == .undefined_error
	assert env.render_str('{{ not undefined }}', e)! == 'True'
	assert env.render_str('{{ undefined is undefined }}', e)! == 'True'
	assert env.render_str('<{{ 42 if false }}>', e)! == '<>'
	assert env.render_str('{{ x.foo is undefined }}', ctx('{"x": {}}'))! == 'True'
	assert env.render_str('<{% if x.foo %}...{% endif %}>', ctx('{"x": {}}'))! == '<>'
	assert render_kind(env, '{{ undefined|list }}', e) == .invalid_operation
	assert render_kind(env, '{{ 42 in undefined }}', e) == .undefined_error
	assert render_kind(env, '{{ undefined|upper }}', e) == .undefined_error
	assert render_kind(env, '{{ undefined|int }}', e) == .undefined_error
	assert render_kind(env, '{{ undefined|float }}', e) == .undefined_error
	assert render_kind(env, '{{ undefined|string }}', e) == .undefined_error
	assert render_kind(env, '{{ undefined|test_rest_join }}', e) == .undefined_error
	assert render_kind(env, '{{ [undefined]|test_vec_join }}', e) == .undefined_error
	assert env.render_str('{{ undefined|bool }}', e)! == 'False'
	assert env.render_str('{{ none|int }}', e)! == '0'
	assert env.render_str("{{ undefined|default('FALLBACK') }}", e)! == 'FALLBACK'
	assert render_kind(env, "{{ foo == 'foo' }}", e) == .undefined_error
	assert render_kind(env, "{{ foo ~ 'x' }}", e) == .undefined_error
	assert render_kind(env, '{{ foo|default(bar) }}', e) == .undefined_error
}

fn test_strict_undefined() {
	env := env_with(.strict)
	e := empty_ctx()
	assert render_kind(env, '{{ true.missing_attribute }}', e) == .undefined_error
	assert render_kind(env, '{{ undefined.missing_attribute }}', e) == .undefined_error
	assert render_kind(env, '<{% for x in undefined %}...{% endfor %}>', e) == .undefined_error
	assert render_kind(env, "{{ 'foo' is in(undefined) }}", e) == .undefined_error
	assert render_kind(env, '<{% if undefined %}42{% endif %}>', e) == .undefined_error
	assert render_kind(env, '<{{ undefined }}>', e) == .undefined_error
	assert render_kind(env, '<{{ not undefined }}>', e) == .undefined_error
	assert env.render_str('{{ undefined is undefined }}', e)! == 'True'
	assert env.render_str('<{{ 42 if false }}>', e)! == '<>'
	assert env.render_str('{{ x.foo is undefined }}', ctx('{"x": {}}'))! == 'True'
	assert render_kind(env, '{% if x.foo %}...{% endif %}', ctx('{"x": {}}')) == .undefined_error
	assert render_kind(env, '{{ undefined|list }}', e) == .invalid_operation
	assert render_kind(env, '{{ 42 in undefined }}', e) == .undefined_error
	assert render_kind(env, '{{ undefined in [1, 2, 3] }}', e) == .undefined_error
	assert render_kind(env, "{{ undefined in 'abc' }}", e) == .undefined_error
	assert render_kind(env, '{{ undefined|upper }}', e) == .undefined_error
	assert render_kind(env, '{{ undefined|int }}', e) == .undefined_error
	assert render_kind(env, '{{ undefined|float }}', e) == .undefined_error
	assert render_kind(env, '{{ undefined|bool }}', e) == .undefined_error
	assert render_kind(env, '{{ undefined|string }}', e) == .undefined_error
	assert render_kind(env, '{{ undefined|test_rest_join }}', e) == .undefined_error
	assert render_kind(env, '{{ [undefined]|test_vec_join }}', e) == .undefined_error
	assert env.render_str('{{ none|int }}', e)! == '0'
	assert env.render_str("{{ undefined|default('FALLBACK') }}", e)! == 'FALLBACK'
}

fn test_chainable_undefined() {
	mut env := new_environment()
	env.undefined_behavior = .chainable
	add_echo_filter(mut env, .chainable)
	e := empty_ctx()
	assert env.render_str('<{{ true.missing_attribute }}>', e)! == '<>'
	assert env.render_str('<{{ undefined.missing_attribute }}>', e)! == '<>'
	assert env.render_str('<{% for x in undefined %}...{% endfor %}>', e)! == '<>'
	assert env.render_str('{{ x.foo is undefined }}', ctx('{"x": {}}'))! == 'True'
	assert env.render_str("{{ 'foo' is in(undefined) }}", e)! == 'False'
	assert env.render_str('<{{ undefined }}>', e)! == '<>'
	assert env.render_str('{{ not undefined }}', e)! == 'True'
	assert env.render_str('{{ undefined is undefined }}', e)! == 'True'
	assert env.render_str('{{ undefined|list }}', e)! == '[]'
	assert env.render_str('<{{ undefined|test }}>', e)! == '<>'
	assert env.render_str('{{ 42 in undefined }}', e)! == 'False'
}

// From test_macros.rs.

fn test_macro_passing() {
	env := new_environment()
	tmpl := env.template_from_str('{% macro m(a) %}{{ a }}{% endmacro %}')!
	_, st := tmpl.render_captured(empty_ctx())!
	mut state := unsafe { st }
	m := state.lookup('m') or { panic('no macro') }
	assert (m.get_attr('name')!).as_str() or { '' } == 'm'
	rv := m.call(mut state, [from_i64(42)])!
	assert rv.as_str() or { '' } == '42'
	mut empty := env.empty_state()
	if _ := m.call(mut empty, [from_i64(42)]) {
		assert false, 'expected an error'
	} else {
		e := as_template_error(err)
		assert e.kind == .invalid_operation
		assert e.detail or { '' } == 'cannot call this macro. template state went away.'
	}
}

fn test_no_leak_output() {
	mut env := new_environment()
	env.add_template('x', '{% macro meh() %}{{ x }}{{ meh }}{% endmacro %}')!
	rv := env.render_str('
        {%- from \'x\' import meh %}
        {{- meh() }}
        {%- set closure = x %}
        {%- macro foo() %}{{ foo }}{{ closure }}{% endmacro %}
        {{- foo() -}}

        {%- for y in range(3) %}
            {%- set closure = x %}
            {%- macro foo() %}{{ foo }}{{ closure }}{% endmacro %}
            {{- foo() -}}
        {%- endfor -%}
    ',
		ctx('{"x": {}}'))!
	assert rv == '{}<macro meh><macro foo>{}<macro foo>{}<macro foo>{}<macro foo>{}'
}

fn test_nested_macro_bug() {
	rv := rnd('
    {% set a = 42 %}
    {% macro m1(var) -%}
      {{ var }}
    {%- endmacro %}

    {% macro m2(x=a) -%}
      {{ m1(x) }}
    {%- endmacro %}

    {{ m2() }}
    ',
		empty_ctx())
	assert rv.trim_space() == '42'
}

fn test_caller_bug() {
	rv := rnd('
    {% set a = 42 %}
    {% set b = 23 %}

    {% macro m1(var) -%}
      {{ caller(var) }}
    {%- endmacro %}

    {% macro m2(x=a) -%}
      {% call(var) m1(x) %}{{ var }}|{{ b }}{% endcall %}
    {%- endmacro %}

    {{ m2() }}
    ',
		empty_ctx())
	assert rv.trim_space() == '42|23'
}

fn test_unenclosed_resolve() {
	mut env := new_environment()
	env.add_global('ctx_global', from_str('ctx global'))
	env.add_function('resolve', fn (mut state State, args []Value) !Value {
		mut a := new_args(args, false)
		v := arg_str(a.value()!)!
		a.done()!
		return state.lookup(v) or { undefined }
	})
	rv := env.render_str("
    {%- set template_global = 'template global' %}
    {%- macro wrapper() %}{{ caller() }}{% endmacro %}
    {%- call wrapper() %}
        {{- resolve('render_global') }}|
        {{- resolve('ctx_global') }}|
        {{- resolve('template_global') }}
    {%- endcall -%}
    ",
		ctx('{"render_global": "render global"}'))!
	assert rv == 'render global|ctx global|'
}

// From test_filters.rs.

fn test_filter_with_none() {
	mut env := new_environment()
	env.add_filter('filter', fn (mut state State, args []Value) !Value {
		v := if args.len > 0 { args[0] } else { undefined }
		s := if v.is_undefined() || v.is_none() { '' } else { arg_string(v)! }
		return from_str('[${s}]')
	})
	mut state := env.empty_state()
	assert values_equal(state.apply_filter('filter', [undefined])!, from_str('[]'))
	assert values_equal(state.apply_filter('filter', [none_value])!, from_str('[]'))
	assert values_equal(state.apply_filter('filter', [from_str('wat')])!, from_str('[wat]'))
}

fn test_dotted_filter_name() {
	mut env := new_environment()
	env.add_filter('foo.bar.baz', fn (mut state State, args []Value) !Value {
		return from_str('<${string_arg(state, args[0])!}>')
	})
	assert env.template_from_str("{{ 'hello'|foo.bar.baz }}")!.render(empty_ctx())! == '<hello>'
	assert env.template_from_str("{{ 'hello'|foo . bar . baz }}")!.render(empty_ctx())! == '<hello>'
}

fn test_indent() {
	env := new_environment()
	mut state := env.empty_state()
	cases := [
		['\n', '', '', ''],
		['test\n', '', '', 'test'],
		['test\ntest1\n\ntest2\n', '', '', 'test\n  test1\n\n  test2'],
		['test\ntest1\n\ntest2\n', 'true', '', '  test\n  test1\n\n  test2'],
		['test\ntest1\n\ntest2\n', '', 'true', 'test\n  test1\n  \n  test2'],
		['test\ntest1\n\ntest2\n', 'true', 'true', '  test\n  test1\n  \n  test2'],
	]
	for c in cases {
		mut args := [from_str(c[0]), from_i64(2)]
		if c[1] != '' || c[2] != '' {
			args << if c[1] != '' { from_bool(true) } else { none_value }
		}
		if c[2] != '' {
			args << from_bool(true)
		}
		result := state.apply_filter('indent', args)!
		assert result.as_str() or { '<none>' } == c[3]
	}
}

fn test_indent_preserves_safe_input() {
	mut env := new_environment()
	env.default_auto_escape = fn (name string) AutoEscape {
		return auto_escape_html
	}
	mut state := env.empty_state()
	assert state.apply_filter('indent', [from_safe_string('<p>one</p>'), from_i64(2)])!.is_safe()
	assert !state.apply_filter('indent', [from_str('<p>one</p>'), from_i64(2)])!.is_safe()
	tmpl := env.template_from_str('{% filter indent(2) %}<p>one</p>\n<p>two</p>{% endfilter %}')!
	assert tmpl.render(empty_ctx())! == '<p>one</p>\n  <p>two</p>'
}

fn test_string_filters_preserve_safety() {
	env := new_environment()
	mut state := env.empty_state()
	safe := from_safe_string(' Hello\nWorld ')
	plain := from_str(' Hello\nWorld ')
	for filter in ['upper', 'lower', 'capitalize', 'reverse', 'trim', 'last'] {
		assert state.apply_filter(filter, [safe])!.is_safe(), filter
		assert !state.apply_filter(filter, [plain])!.is_safe(), filter
	}
	for filter in ['split', 'lines'] {
		mut it := state.apply_filter(filter, [safe])!.try_iter()!
		for {
			item := it.next() or { break }
			assert item.is_safe(), filter
		}
		mut it2 := state.apply_filter(filter, [plain])!.try_iter()!
		for {
			item := it2.next() or { break }
			assert !item.is_safe(), filter
		}
	}
}

fn test_byte_string_filter_semantics() {
	env := new_environment()
	mut state := env.empty_state()
	reversed := state.apply_filter('reverse', [from_bytes('éa'.bytes())])!
	assert reversed.kind() == .bytes
	assert reversed.as_bytes() or { []u8{} } == [u8(`a`), 0xa9, 0xc3]
	bytes := from_bytes([u8(`a`), 0xff, `b`, `\n`, `c`])
	for filter in ['split', 'lines'] {
		mut it := state.apply_filter(filter, [bytes])!.try_iter()!
		mut items := []string{}
		for {
			item := it.next() or { break }
			items << item.display()
		}
		assert items == ['a�b', 'c'], filter
	}
}

fn test_composing_filters_escape_unsafe_fragments() {
	mut env := new_environment()
	env.default_auto_escape = fn (name string) AutoEscape {
		return auto_escape_html
	}
	template := env.template_from_str("{{ source|replace('x', replacement) }}|{{ values|join(delimiter) }}|{{ format_string|format(user) }}")!
	mut m := new_value_map()
	m.insert(from_str('source'), from_safe_string('<b>x</b>'))
	m.insert(from_str('replacement'), from_str('<i>y</i>'))
	m.insert(from_str('values'), from_seq([from_safe_string('<b>a</b>'), from_str('<i>b</i>')]))
	m.insert(from_str('delimiter'), from_str('<hr>'))
	m.insert(from_str('format_string'), from_safe_string('<b>%s</b>'))
	m.insert(from_str('user'), from_str('<i>x</i>'))
	assert template.render(from_map(m))! == '<b>&lt;i&gt;y&lt;&#x2f;i&gt;</b>|<b>a</b>&lt;hr&gt;&lt;i&gt;b&lt;&#x2f;i&gt;|<b>&lt;i&gt;x&lt;&#x2f;i&gt;</b>'

	mut state := template.new_state()
	mut result := state.apply_filter('replace', [from_str('<b>TEXT</b>'), from_str('TEXT'),
		from_safe_string('<i>y</i>')])!
	assert result.is_safe()
	assert result.as_str() or { '' } == '&lt;b&gt;<i>y</i>&lt;&#x2f;b&gt;'
	result = state.apply_filter('join', [from_seq([from_str('<b>a</b>'), from_str('<i>b</i>')]),
		from_safe_string('<hr>')])!
	assert result.is_safe()
	assert result.as_str() or { '' } == '&lt;b&gt;a&lt;&#x2f;b&gt;<hr>&lt;i&gt;b&lt;&#x2f;i&gt;'
	assert !state.apply_filter('replace', [from_str('<b>x</b>'), from_str('x'), from_str('y')])!.is_safe()
	assert !state.apply_filter('join', [from_seq([from_str('<b>a</b>')]), from_str(',')])!.is_safe()
	assert !state.apply_filter('format', [from_str('<b>%s</b>'), from_safe_string('<i>x</i>')])!.is_safe()
}

fn test_safe_format_escapes_without_autoescape() {
	env := new_environment()
	mut state := env.empty_state()
	mut result := state.apply_filter('format', [from_safe_string('<b>%(user)s</b>'), ctx('{"user": "<i>x</i>"}')])!
	assert result.is_safe()
	assert result.as_str() or { '' } == '<b>&lt;i&gt;x&lt;&#x2f;i&gt;</b>'
	result = state.apply_filter('format', [from_safe_string('%d'), from_i64(42)])!
	assert result.is_safe()
	assert result.as_str() or { '' } == '42'
	result = state.apply_filter('format', [from_safe_string('%.5s'), from_str('<é')])!
	assert result.is_safe()
	assert result.as_str() or { '' } == '&lt;é'
	if _ := state.apply_filter('format', [from_safe_string('%c'), from_i64(60)]) {
		assert false, 'expected an error'
	} else {
		assert err.msg().contains('character formatting is not supported for safe format strings')
	}
}

fn test_abs_overflow() {
	env := new_environment()
	mut state := env.empty_state()
	ok := state.apply_filter('abs', [from_i64(min_i64)])!
	assert ok.display() == '9223372036854775808'
	if _ := state.apply_filter('abs', [from_i128(i128_min)]) {
		assert false, 'expected an error'
	} else {
		assert err.msg() == 'invalid operation: overflow on abs'
	}
}

fn rs(source string) string {
	env := new_environment()
	return env.template_from_str(source) or { panic(err) }.render(empty_ctx()) or { panic(err) }
}

fn test_chain_and_zip() {
	assert rs('{{ [1, 2] | chain([3, 4]) | list }}') == '[1, 2, 3, 4]'
	assert rs('{{ [1, 2] | chain([3, 4, 5]) | length }}') == '5'
	assert rs("{{ {'a': 1} | chain({'b': 2}) | items | list }}") == '[["a", 1], ["b", 2]]'
	assert rs("{{ ({'a': 1} | chain({'a': 2}))['a'] }}") == '2'
	assert rs('{{ [1] | chain([2], [3, 4]) | list }}') == '[1, 2, 3, 4]'
	assert rs('{% for item in [1, 2] | chain([3, 4]) %}{{ item }}{% endfor %}') == '1234'
	assert rs('{{ ([1, 2] | chain([3, 4]))[2] }}') == '3'
	assert rs("{{ [1, 2, 3] | zip(['a', 'b', 'c']) | list }}") == '[[1, "a"], [2, "b"], [3, "c"]]'
	assert rs("{{ [1, 2] | zip(['a', 'b', 'c']) | list }}") == '[[1, "a"], [2, "b"]]'
	assert rs("{{ [1, 2, 3] | zip(['a', 'b', 'c'], ['x', 'y', 'z']) | list }}") == '[[1, "a", "x"], [2, "b", "y"], [3, "c", "z"]]'
	assert rs("{% for num, letter in [1, 2, 3] | zip(['a', 'b', 'c']) %}{{ num }}{{ letter }}{% endfor %}") == '1a2b3c'
	assert rs('{{ [] | zip([1, 2, 3]) | list }}') == '[]'
	assert rs('{{ [1, 2, 3] | zip() | list }}') == '[[1], [2], [3]]'
	env := new_environment()
	tmpl := env.template_from_str('{{ [1, 2, 3] | zip(42) | list }}')!
	if _ := tmpl.render(empty_ctx()) {
		assert false, 'expected an error'
	} else {
		assert err.msg().contains('zip filter argument must be iterable')
	}
}

fn test_sort_attributes() {
	assert rs("{{ [{'a': 1, 'b': 2, 'c': 5}, {'a': 2, 'b': 1, 'c': 6}] | sort(attribute='b,a') }}") == '[{"a": 2, "b": 1, "c": 6}, {"a": 1, "b": 2, "c": 5}]'
	env := new_environment()
	c := ctx('{"cities": [{"name": "Sydney", "country": "Australia"}, {"name": "Sydney", "country": "Canada"}, {"name": "Kochi", "country": "India"}, {"name": "Kochi", "country": "Japan"}]}')
	tmpl := env.template_from_str("{{ cities | sort(attribute='name, country', reverse=true) | map(attribute='country')}}")!
	assert tmpl.render(c)! == '["Canada", "Australia", "Japan", "India"]'
	assert rs("{{ [{'a': 1, 'b': 2}, {'a': 2, 'b': 1}] | sort(attribute='b,') }}") == '[{"a": 2, "b": 1}, {"a": 1, "b": 2}]'
}

fn test_sort_stable_reverse() {
	cases := [
		['[[1, 2], [1, 3], [1, 4]]', '[[1, 2], [1, 3], [1, 4]]'],
		['[[1, 2], [1, 3], [2, 4]]', '[[2, 4], [1, 2], [1, 3]]'],
		['[[3, 1], [2, 2], [1, 3]]', '[[3, 1], [2, 2], [1, 3]]'],
		['[[3, 3], [2, 2], [1, 1]]', '[[3, 3], [2, 2], [1, 1]]'],
		['[[1, 2], [2, 2], [3, 2]]', '[[3, 2], [2, 2], [1, 2]]'],
		['[[1, 2], [3, 3], [2, 4], [3, 4]]', '[[3, 3], [3, 4], [2, 4], [1, 2]]'],
		['[[1, 2], [2, 2], [3, 2], [1, 1], [2, 2], [3, 3]]',
			'[[3, 2], [3, 3], [2, 2], [2, 2], [1, 2], [1, 1]]'],
	]
	for c in cases {
		assert rs("{{ ${c[0]} | sort(attribute='0', reverse=true) }}") == c[1]
	}
	assert rs("{{ [{'a': 1, 'b': 1, 'c': 1}, {'a': 1, 'b': 1, 'c': 2}] | sort(attribute='a,b', reverse=true) }}") == '[{"a": 1, "b": 1, "c": 1}, {"a": 1, "b": 1, "c": 2}]'
}

fn test_sort_strings() {
	assert rs("{{ ['aa', 'CC', 'bb'] | sort }}") == '["aa", "bb", "CC"]'
	assert rs("{{ ['aa', 'CC', 'bb'] | sort(reverse=True) }}") == '["CC", "bb", "aa"]'
	assert rs("{{ ['aa', 'CC', 'bb'] | sort(case_sensitive=True) }}") == '["CC", "aa", "bb"]'
	assert rs("{{ ['aa', 'CC', 'bb'] | sort(case_sensitive=True, reverse=True) }}") == '["bb", "aa", "CC"]'
}

// From test_vm.rs: deep macro recursion stops at the recursion limit with
// an error instead of overflowing the stack.
fn test_deep_recursion_is_limited() {
	env := new_environment()
	tmpl := env.template_from_str('
        {%- macro foo(i) -%}
            {%- if i < limit %}{{ i }}|{{ foo(i + 1) }}{%- endif -%}
        {%- endmacro -%}
        {{- foo(0) -}}
    ')!
	rv := tmpl.render(ctx('{"limit": 50}'))!
	assert rv.split('|').filter(it != '').map(it.int()) == []int{len: 50, init: index}
	if _ := tmpl.render(ctx('{"limit": 100000}')) {
		assert false, 'expected an error'
	} else {
		assert as_template_error(err).kind == .invalid_operation
		assert err.msg().contains('recursion limit exceeded')
	}
}

// From test_tests.rs.

fn test_tests_basics() {
	mut env := new_environment()
	env.add_test('test', fn (mut state State, args []Value) !Value {
		a := arg_u32(args[0])!
		b := arg_u32(args[1])!
		assert a == 23
		return from_bool(a == b)
	})
	mut state := env.empty_state()
	assert state.perform_test('test', [from_i64(23), from_i64(23)])!
}

fn arg_u32(v Value) !u32 {
	i := v.as_i64() or { return unsupported_conversion(v.kind(), 'u32') }
	if i < 0 || i > max_u32 {
		return unsupported_conversion(v.kind(), 'u32')
	}
	return u32(i)
}

fn test_dotted_test_name() {
	mut env := new_environment()
	env.add_test('foo.bar.baz', fn (mut state State, args []Value) !Value {
		return from_bool((args[0].as_i64() or { 0 }) == 42)
	})
	assert env.template_from_str('{{ 42 is foo.bar.baz }}')!.render(empty_ctx())! == 'True'
	assert env.template_from_str('{{ 42 is foo . bar . baz }}')!.render(empty_ctx())! == 'True'
}

// From test_set_unpacking.rs.

fn test_set_unpacking() {
	env := new_environment()
	assert env.render_str('{%- set x = 42 -%}x={{ x }}', empty_ctx())! == 'x=42'
	assert env.render_str('{%- set (a, b) = (1, 2) -%}a={{ a }}, b={{ b }}', empty_ctx())! == 'a=1, b=2'
	assert env.render_str("{%- set a, b, c, d = '', '', true, \"default\" -%}values: a={{ a }}, b={{ b }}, c={{ c }}, d={{ d }}",
		empty_ctx())! == 'values: a=, b=, c=True, d=default'
}

// From test_state.rs.

fn test_state_lookup_global() {
	mut env := new_environment()
	env.add_function('lookup_global', fn (mut state State, args []Value) !Value {
		return state.lookup('the_global') or { undefined }
	})
	env.add_global('the_global', from_bool(true))
	assert env.render_str('[{{ lookup_global() }}]', empty_ctx())! == '[True]'
}

fn test_state_temps() {
	mut env := new_environment()
	env.add_function('inc', fn (mut state State, args []Value) !Value {
		old := state.get_temp('my_counter') or { from_i64(0) }
		new := from_i64((old.as_i64() or { 0 }) + 1)
		state.set_temp('my_counter', new)
		return new
	})
	env.add_template('inc.txt', '{{ inc() }}')!
	assert env.render_str("{{ inc() }}|{% include 'inc.txt' %}|{% if true %}{{ inc() }}{% endif %}",
		empty_ctx())! == '1|2|3'
}

@[heap]
struct CounterObject {
	ObjectBase
mut:
	n int
}

fn test_state_object_temps() {
	mut env := new_environment()
	env.add_function('inc', fn (mut state State, args []Value) !Value {
		v := state.get_or_set_temp('my_counter', fn () Value {
			return from_object(&CounterObject{})
		})
		mut o := v.as_object() or { panic('no object') }
		if mut o is CounterObject {
			o.n++
			return from_i64(o.n)
		}
		panic('not a counter')
	})
	env.add_template('inc.txt', '{{ inc() }}')!
	assert env.render_str("{{ inc() }}|{% include 'inc.txt' %}|{% if true %}{{ inc() }}{% endif %}",
		empty_ctx())! == '1|2|3'
}

fn test_known_variables() {
	mut env := new_environment()
	env.add_global('foo', from_i64(42))
	state := env.empty_state()
	mut vars := state.known_variables()
	vars.sort()
	assert vars == ['debug', 'dict', 'foo', 'namespace', 'range']
}

// From test_loader.rs.

fn test_loader_basic() {
	mut env := new_environment()
	env.add_template('hello', 'Hello World!')!
	assert env.get_template('hello')!.render(empty_ctx())! == 'Hello World!'
}

fn test_loader_dynamic() {
	mut env := new_environment()
	env.add_template('hello2', 'Hello World 2!')!
	env.set_loader(fn (name string) !(string, bool) {
		if name == 'hello' {
			return 'Hello World!', true
		}
		return '', false
	})
	assert env.get_template('hello')!.render(empty_ctx())! == 'Hello World!'
	assert env.get_template('hello2')!.render(empty_ctx())! == 'Hello World 2!'
	if _ := env.get_template('missing') {
		assert false, 'expected an error'
	} else {
		assert err.msg() == 'template not found: template "missing" does not exist'
	}
}

fn test_source_replace() {
	mut env := new_environment()
	env.add_template('a', '1')!
	env.add_template('a', '2')!
	assert env.get_template('a')!.render(empty_ctx())! == '2'
	env.set_loader(fn (name string) !(string, bool) {
		return '', false
	})
	assert env.get_template('a')!.render(empty_ctx())! == '2'
}

// From test_environment.rs.

fn test_environment_basic() {
	mut env := new_environment()
	env.add_template('test', '{% for x in seq %}[{{ x }}]{% endfor %}')!
	assert env.get_template('test')!.render(ctx('{"seq": [0, 1, 2]}'))! == '[0][1][2]'
}

fn test_expression() {
	env := new_environment()
	expr := env.compile_expression('foo + bar')!
	assert values_equal(expr.eval(ctx('{"foo": 42, "bar": 23}'))!, from_i64(65))
}

fn test_trailing_garbage_rejected() {
	env := new_environment()
	if _ := env.compile_expression('42 blahadsf') {
		assert false, 'expected an error'
	}
}

fn test_int_method_call_compiles() {
	env := new_environment()
	expr := env.compile_expression('42.blahadsf()')!
	if _ := expr.eval(empty_ctx()) {
		assert false, 'expected an error'
	}
}

fn test_expression_lifetimes() {
	mut env := new_environment()
	env.add_template('test', '')!
	expr := env.compile_expression('1 + 1')!
	assert expr.eval(empty_ctx())!.display() == '2'
}

fn test_expression_undeclared_variables() {
	env := new_environment()
	expr := env.compile_expression('[foo, bar.baz]')!
	assert sorted_set(expr.undeclared_variables(false)) == ['bar', 'foo']
	assert sorted_set(expr.undeclared_variables(true)) == ['bar.baz', 'foo']
}

fn test_clone() {
	mut env := new_environment()
	env.add_template('test', 'a')!
	mut env2 := env.clone()
	assert env2.get_template('test')!.render(empty_ctx())! == 'a'
	env2.add_template('test', 'b')!
	assert env2.get_template('test')!.render(empty_ctx())! == 'b'
	assert env.get_template('test')!.render(empty_ctx())! == 'a'
}

fn test_globals() {
	mut env := new_environment()
	env.add_global('a', from_i64(42))
	env.add_template('test', '{{ a }}')!
	assert env.get_template('test')!.render(empty_ctx())! == '42'
	assert env.global_names() == ['a', 'debug', 'dict', 'namespace', 'range']
}

fn test_template_removal() {
	mut env := new_environment()
	env.add_template('test', '{{ a }}')!
	env.remove_template('test')
	if _ := env.get_template('test') {
		assert false, 'expected an error'
	}
}

fn test_path_join() {
	mut env := new_environment()
	env.add_template('x/a/foo.txt', "{% include '../b/bar.txt' %}")!
	env.add_template('x/b/bar.txt', 'bar.txt')!
	env.path_join_callback = fn (name string, parent string) string {
		mut rv := parent.split('/')
		rv.pop()
		for segment in name.split('/') {
			match segment {
				'.' {}
				'..' { rv.pop() }
				else { rv << segment }
			}
		}
		return rv.join('/')
	}
	assert env.get_template('x/a/foo.txt')!.render(empty_ctx())! == 'bar.txt'
}

fn test_keep_trailing_newlines() {
	mut env := new_environment()
	env.add_template('foo.txt', 'blub\r\n')!
	assert env.render_str('blub\r\n', empty_ctx())! == 'blub'
	env.ws_config.keep_trailing_newline = true
	env.add_template('foo_keep.txt', 'blub\r\n')!
	assert env.get_template('foo.txt')!.render(empty_ctx())! == 'blub'
	assert env.get_template('foo_keep.txt')!.render(empty_ctx())! == 'blub\r\n'
	assert env.render_str('blub\r\n', empty_ctx())! == 'blub\r\n'
}

fn test_unknown_method_callback() {
	mut env := new_environment()
	env.unknown_method_callback = fn (mut state State, value Value, method string, args []Value) !Value {
		if value.kind() == .map && method == 'items' {
			if args.len > 0 {
				return error_of(.too_many_arguments)
			}
			return state.apply_filter('items', [value])
		}
		return error_of(.unknown_method)
	}
	assert env.render_str("{{ {'x': 42}.items() }}", empty_ctx())! == '[["x", 42]]'
	assert env.render_str("{{ {'items': 'field', 'x': 42}.items() | length }}", empty_ctx())! == '2'
	if _ := env.render_str('{{ [].does_not_exist() }}', empty_ctx()) {
		assert false, 'expected an error'
	} else {
		e := as_template_error(err)
		assert e.kind == .unknown_method
		assert e.detail or { '' } == 'sequence has no method named does_not_exist'
	}
}

fn test_iter_templates() {
	mut env := new_environment()
	env.add_template('hello', 'Hello {{ name }}!')!
	env.add_template('goodbye', 'Goodbye {{ name }}!')!
	mut renders := []string{}
	for name in env.templates() {
		renders << name + ':' + env.get_template(name)!.render(ctx('{"name": "World"}'))!
	}
	assert renders.len == 2
	assert 'hello:Hello World!' in renders
	assert 'goodbye:Goodbye World!' in renders
}

// From test_value.rs.

fn sorted_values(values []Value) []Value {
	mut v := values.clone()
	v.sort_with_compare(fn (a &Value, b &Value) int {
		return compare_values(*a, *b)
	})
	return v
}

fn seq_of(items []i64) Value {
	return from_seq(items.map(from_i64(it)))
}

fn map_of(key string, v i64) Value {
	mut m := new_value_map()
	m.insert(from_str(key), from_i64(v))
	return from_map(m)
}

fn test_value_sort() {
	v := sorted_values([from_u64(100), from_u64(80), from_i64(30), from_bool(true), from_bool(false),
		from_i128(big.integer_from_int(99)), from_f64(1000)])
	assert pretty_list(v, 0) == '[
    False,
    True,
    30,
    80,
    99,
    100,
    1000.0,
]'
}

fn test_sort_different_types() {
	v := sorted_values([from_u64(100), from_str('bar'), from_i64(1), seq_of([1, 2]), from_u64(80),
		from_i64(30), map_of('a', 3), map_of('a', 2), map_of('b', 0), map_of('b', 3), seq_of([0, 2]),
		from_bool(true), undefined, from_str('zzz'), from_bool(false), from_i64(-100), from_f64(-50.0),
		from_f64(-75.0), from_i128(big.integer_from_int(99)), from_f64(1000), seq_of([0, 1]),
		seq_of([1, 1]), from_str('foo'), none_value, from_i64(0), from_f64(math.inf(-1)),
		from_f64(math.nan()), from_f64(math.inf(1))])
	assert pretty_list(v, 0) == '[
    undefined,
    None,
    False,
    True,
    -inf,
    -100,
    -75.0,
    -50.0,
    0,
    1,
    30,
    80,
    99,
    100,
    1000.0,
    inf,
    NaN,
    "bar",
    "foo",
    "zzz",
    [
        0,
        1,
    ],
    [
        0,
        2,
    ],
    [
        1,
        1,
    ],
    [
        1,
        2,
    ],
    {
        "a": 2,
    },
    {
        "a": 3,
    },
    {
        "b": 0,
    },
    {
        "b": 3,
    },
]'
}

fn test_float_to_string() {
	assert from_f64(42.4242).display() == '42.4242'
	assert from_f64(f64(f32(42.0))).display() == '42.0'
}

fn test_value_as_bytes() {
	assert from_str('foo').as_bytes() or { []u8{} } == 'foo'.bytes()
	assert from_bytes('foo'.bytes()).as_bytes() or { []u8{} } == 'foo'.bytes()
}

fn test_value_by_index() {
	val := seq_of([1, 2, 3])
	assert values_equal(val.get_item_by_index(0)!, from_i64(1))
	assert val.get_item_by_index(4)!.is_undefined()
}

fn test_map_eq() {
	t1 := from_object(&LetterStruct{
		values: {
			'a': '1'
			'b': '2'
		}
		order:  ['a', 'b']
	})
	t2 := from_object(&LetterStruct{
		values: {
			'a': '1'
			'b': '2'
		}
		order:  ['b', 'a']
	})
	assert t1.display() == '{"a": "1", "b": "2"}'
	assert t2.display() == '{"b": "2", "a": "1"}'
	assert values_equal(t1, t2)
}

fn test_float_eq() {
	two53 := big.integer_from_u64(u64(1) << 53)
	assert values_equal(from_i128(two53), from_f64(math.pow(2.0, 53.0)))
	assert !values_equal(from_i128(big.integer_from_i64(max_i64)), from_f64(f64(max_i64)))
}

fn test_eq_regression() {
	vars := from_map(new_value_map())
	assert vars.len() or { -1 } == 0
	// MadMap: a map whose keys come from an iterator of unknown length.
	mad_map := make_mad_map()
	assert mad_map.len() == none
	normal := ctx('{"a": 1, "b": 2}')
	assert values_equal(mad_map, normal)
	assert values_equal(normal, mad_map)
	assert !values_equal(mad_map, ctx('{"a": 1, "b": 2, "c": 3}'))
	assert !values_equal(mad_map, ctx('{"a": 1}'))
}

struct MadMap {
	ObjectBase
}

fn (o &MadMap) get_value(key Value) ?Value {
	k := key.as_str()?
	return match k {
		'a' { from_i64(1) }
		'b' { from_i64(2) }
		else { none }
	}
}

fn (o &MadMap) enumerate() Enumerator {
	mut st := &SliceState{
		items: [from_str('a'), from_str('b')]
	}
	return enumerate_iter(ValueIter{
		next_fn: fn [mut st] () ?Value {
			if st.pos >= st.items.len {
				return none
			}
			st.pos++
			return st.items[st.pos - 1]
		}
	})
}

fn make_mad_map() Value {
	return from_object(&MadMap{})
}

fn test_sorting() {
	v := sorted_values([from_f64(math.inf(-1)), from_f64(1.0), from_f64(math.nan()), from_f64(math.inf(1)),
		from_f64(42.0), from_i64(41), from_i64(128), from_i64(-2), from_f64(-5.0), from_i64(32),
		from_bool(true), from_bool(false), seq_of([1, 2, 3]), seq_of([1, 2, 3, 4]), seq_of([1]),
		from_str('whatever'), from_str('floats'), from_str('the'), from_str('boat'), undefined,
		none_value, from_error(new_error(.invalid_operation, 'shit hit the fan'))])
	assert pretty_list(v, 0) == '[
    undefined,
    None,
    False,
    True,
    -inf,
    -5.0,
    -2,
    1.0,
    32,
    41,
    42.0,
    128,
    inf,
    NaN,
    "boat",
    "floats",
    "the",
    "whatever",
    [
        1,
    ],
    [
        1,
        2,
        3,
    ],
    [
        1,
        2,
        3,
        4,
    ],
    <invalid value: invalid operation: shit hit the fan>,
]'
}

fn test_value_bytes() {
	byte_value := from_bytes([u8(1), 2, 3, 4])
	assert byte_value.kind() == .bytes
	if _ := byte_value.try_iter() {
		assert false, 'bytes are not iterable'
	}
	assert byte_value.debug() == "b'\\x01\\x02\\x03\\x04'"
	assert values_equal(byte_value.get_item_by_index(0)!, from_i64(1))
	assert values_equal(byte_value.reverse()!, from_bytes([u8(4), 3, 2, 1]))
	mut m := new_value_map()
	m.insert(from_str('x'), from_bytes([u8(1), 76, 65, 4]))
	assert rnd('{{ x[1:-1] }}', from_map(m)) == 'LA'
	not_bytes := seq_of([1, 2, 3, 4])
	assert not_bytes.kind() == .seq
	assert not_bytes.debug() == '[1, 2, 3, 4]'
	assert from_bytes('\'foo"'.bytes()).debug() == 'b\'\\\'foo"\''
}

// PlainNumber is a plain object that renders as its number; Comparable ones
// also compare by it.
struct PlainNumber {
	ObjectBase
	n          int
	comparable bool
}

fn (o &PlainNumber) repr() ObjectRepr {
	return .plain
}

fn (o &PlainNumber) render() ?string {
	return o.n.str()
}

fn (o &PlainNumber) custom_cmp(other Object) ?int {
	if !o.comparable {
		return none
	}
	if other is PlainNumber {
		return if o.n < other.n {
			-1
		} else if o.n > other.n {
			1
		} else {
			0
		}
	}
	return none
}

fn test_plain_object_compare() {
	v1 := from_object(&PlainNumber{
		n: 4
	})
	v1_clone := v1
	v2 := from_object(&PlainNumber{
		n: 0
	})
	assert values_equal(v1, v1_clone)
	assert compare_values(v1, v1_clone) >= 0
	assert compare_values(v2, v1) < 0
	assert !values_equal(v2, v1)
	assert !values_equal(v1, seq_of([1, 2, 3]))
	assert compare_values(v1, seq_of([1, 2, 3])) > 0
}

fn test_custom_object_compare() {
	mut nums := []Value{}
	for i := 4; i >= 0; i-- {
		nums << from_object(&PlainNumber{
			n:          i
			comparable: true
		})
	}
	mut m := new_value_map()
	m.insert(from_str('seq'), from_seq(nums))
	assert rnd("{{ seq|sort|join('|') }}", from_map(m)) == '0|1|2|3|4'
}
