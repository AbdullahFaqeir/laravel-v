module jinja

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
		return .html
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
		return .html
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
		return .html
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
