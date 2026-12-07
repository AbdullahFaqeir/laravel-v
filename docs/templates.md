# Templates

- [Introduction](#introduction)
- [Displaying Data](#displaying-data)
    - [Filters](#filters)
    - [Tests](#tests)
    - [Escaping](#escaping)
- [Control Structures](#control-structures)
    - [If Statements](#if-statements)
    - [Loops](#loops)
    - [The Loop Variable](#the-loop-variable)
    - [Assignments](#assignments)
    - [Comments](#comments)
    - [Whitespace Control](#whitespace-control)
- [Layouts](#layouts)
    - [Template Inheritance](#template-inheritance)
    - [Includes](#includes)
- [Macros](#macros)
    - [Call Blocks](#call-blocks)
- [Extending Templates](#extending-templates)
    - [Custom Filters and Functions](#custom-filters-and-functions)
- [Using the Engine Directly](#using-the-engine-directly)
    - [Custom Syntax](#custom-syntax)
    - [Fuel](#fuel)

<a name="introduction"></a>
## Introduction

Laravel for V's templates are [Jinja](https://jinja.palletsprojects.com),
rendered by `laravel.jinja`, a port of [MiniJinja](https://github.com/mitsuhiko/minijinja)
2.24, the engine the Rust port uses. It has the lexer, parser, compiler
and VM, every built-in filter, test and function, template inheritance,
includes, imports, macros, `call` blocks, recursive loops and auto
escaping, and it renders MiniJinja's own test suite byte for byte.

If you know Blade, the ideas map directly: `{{ }}` prints, `{% %}` runs a
statement, layouts use `extends` and `block`, and components are macros.

<a name="displaying-data"></a>
## Displaying Data

```html
Hello, {{ name }}.
The current UNIX timestamp is {{ now | date('%s') }}.
{{ user.profile.city }} {{ items[0] }} {{ settings['theme'] }}
```

<a name="filters"></a>
### Filters

Filters transform a value, and chain:

```html
{{ name | upper }}
{{ title | title }}
{{ tags | join(', ') }}
{{ bio | default('No bio yet.') }}
{{ price | round(2) }}
{{ items | length }}
```

The built-in filters are MiniJinja's: `abs`, `attr`, `batch`, `bool`,
`capitalize`, `chain`, `count`, `default` (or `d`), `dictsort`, `escape`
(or `e`), `first`, `float`, `format`, `groupby`, `indent`, `int`,
`items`, `join`, `last`, `length`, `lines`, `list`, `lower`, `map`,
`max`, `min`, `pprint`, `reject`, `rejectattr`, `replace`, `reverse`,
`round`, `safe`, `select`, `selectattr`, `slice`, `sort`, `split`,
`string`, `sum`, `title`, `tojson`, `trim`, `unique`, `upper`,
`urlencode` and `zip`. [Views](views.md#view-helpers)
add `date`, `for_humans`, `compact_for_humans` and `js`.

<a name="tests"></a>
### Tests

```html
{% if user is defined and user.age is number %}...{% endif %}
{% if loop.index is even %}...{% endif %}
{% if name is startingwith('Dr') %}...{% endif %}
```

<a name="escaping"></a>
### Escaping

Views escape everything they print as HTML. A value you trust prints as
it is with `safe`, or give the view markup with `with_html` (see
[Views](views.md#trusted-markup)):

```html
{{ trusted_html | safe }}
```

A template whose name ends in `.json` escapes as JSON, and a
`{% autoescape false %}` block turns escaping off inside it.

<a name="control-structures"></a>
## Control Structures

<a name="if-statements"></a>
### If Statements

```html
{% if records | length == 1 %}
    I have one record!
{% elif records %}
    I have multiple records!
{% else %}
    I don't have any records!
{% endif %}

{{ 'dark' if appearance == 'dark' else 'light' }}
```

<a name="loops"></a>
### Loops

```html
{% for user in users %}
    <p>This is user {{ user.id }}</p>
{% else %}
    <p>No users</p>
{% endfor %}

{% for key, value in settings | items %}
    {{ key }}: {{ value }}
{% endfor %}

{% for user in users if user.active %}...{% endfor %}
```

<a name="the-loop-variable"></a>
### The Loop Variable

Inside a loop, `loop` tells you where you are: `loop.index` (from 1),
`loop.index0`, `loop.first`, `loop.last`, `loop.length`,
`loop.revindex`, `loop.previtem`, `loop.nextitem`, `loop.depth` and
`loop.cycle('odd', 'even')`. A `recursive` loop calls `loop(children)` to
walk a tree.

<a name="assignments"></a>
### Assignments

```html
{% set total = items | sum(attribute='price') %}
{% set navigation %}<a href="/">Home</a>{% endset %}
{% with greeting = 'Hello' %}{{ greeting }}{% endwith %}
```

<a name="comments"></a>
### Comments

```html
{# This comment will not be present in the rendered HTML #}
```

<a name="whitespace-control"></a>
### Whitespace Control

A `-` beside a delimiter trims the whitespace on that side:
`{%- if x -%}`. `{% raw %}...{% endraw %}` prints its contents untouched,
for templates of a JavaScript framework.

<a name="layouts"></a>
## Layouts

<a name="template-inheritance"></a>
### Template Inheritance

A layout defines blocks:

```html
<!-- resources/views/layouts/app.html -->
<html>
    <head>
        <title>App Name - {% block title %}{% endblock %}</title>
    </head>
    <body>
        {% block sidebar %}
            This is the master sidebar.
        {% endblock %}

        <div class="container">
            {% block content %}{% endblock %}
        </div>
    </body>
</html>
```

A page extends it and fills them; `super()` prints the layout's own
content of a block:

```html
<!-- resources/views/child.html -->
{% extends 'layouts.app' %}

{% block title %}Page Title{% endblock %}

{% block sidebar %}
    {{ super() }}
    <p>This is appended to the master sidebar.</p>
{% endblock %}

{% block content %}
    <p>This is my body content.</p>
{% endblock %}
```

<a name="includes"></a>
### Includes

```html
{% include 'shared.errors' %}
{% include 'shared.banner' ignore missing %}
{% include ['custom.header', 'default.header'] %}
```

An included template sees the variables of the one that includes it.

<a name="macros"></a>
## Macros

Macros are Jinja's components: functions of a template that render
markup:

```html
<!-- resources/views/components/forms.html -->
{% macro input(name, value='', type='text') -%}
    <input type="{{ type }}" name="{{ name }}" value="{{ value }}">
{%- endmacro %}
```

```html
{% import 'components.forms' as forms %}
{{ forms.input('email', old('email'), type='email') }}

{% from 'components.forms' import input %}
{{ input('password', type='password') }}
```

The `attributes(...)` helper gives a component Blade's attribute bag:
the attributes its caller passed, merged with its defaults (classes and
styles add up).

<a name="call-blocks"></a>
### Call Blocks

A `call` block passes markup to a macro, which prints it with `caller()`,
as a Blade component's slot:

```html
{% macro alert(type) %}
    <div class="alert alert-{{ type }}">{{ caller() }}</div>
{% endmacro %}

{% call alert('danger') %}
    <strong>Whoops!</strong> Something went wrong.
{% endcall %}
```

<a name="extending-templates"></a>
## Extending Templates

<a name="custom-filters-and-functions"></a>
### Custom Filters and Functions

Filters, tests and functions are V functions of the template's state and
their arguments. Add them to the views' environment in the `with_views`
option:

```v
laravel.Options{
	with_views: fn (mut v view.Config, _ &config.Config) {
		v.jinja(fn (mut env jinja.Environment) {
			env.add_filter('money', fn (mut state jinja.State, args []jinja.Value) !jinja.Value {
				cents := args[0].as_i64() or { 0 }
				return jinja.from_str('$${cents / 100}.${cents % 100:02}')
			})
			env.add_function('year', fn (mut state jinja.State, args []jinja.Value) !jinja.Value {
				return jinja.from_i64(2026)
			})
		})
	}
}
```

```html
{{ order.total_cents | money }} &copy; {{ year() }}
```

`jinja.string_arg` and its relatives read arguments as MiniJinja's typed
parameters do, and `jinja.split_kwargs` separates keyword arguments.
`jinja.deserialize[T](value)` reads a template value into a V struct, and
`jinja.to_value(v)` turns a V value into one.

<a name="using-the-engine-directly"></a>
## Using the Engine Directly

The engine works without the application, for any text you render:

```v
import laravel.jinja

fn main() {
	mut env := jinja.new_environment()
	env.add_template('hello.html', 'Hello {{ name }}!')!
	tmpl := env.get_template('hello.html')!
	println(tmpl.render(jinja.from_json('{"name": "<World>"}')!)!) // Hello &lt;World&gt;!
}
```

`env.render_str(source, ctx)` renders a string without naming it.
Undefined variables print nothing by default; set
`env.undefined_behavior` to `.chainable`, `.semi_strict` or `.strict` to
change that.

<a name="custom-syntax"></a>
### Custom Syntax

Change the delimiters, or add line statements, when the default syntax
clashes with the text you render:

```v
env.set_syntax(jinja.SyntaxConfig.builder()
	.block_delimiters('<%', '%>')
	.variable_delimiters('${', '}')
	.line_statement_prefix('#')
	.build()!)
```

<a name="fuel"></a>
### Fuel

Templates written by your users can loop forever. Fuel limits how many
instructions a render may run, and fails it with `out_of_fuel` past that:

```v
env.set_fuel(10_000)
```
