module jinja

import sync

// The environment: templates, filters, tests and globals, as MiniJinja's.

const max_recursion_depth = 500

pub type FormatterFn = fn (mut out Output, state &State, value Value) !

pub type UnknownMethodFn = fn (mut state State, value Value, name string, args []Value) !Value

// LoaderFn returns a template's source, and false when there is none.
pub type LoaderFn = fn (name string) !(string, bool)

pub type PathJoinFn = fn (name string, parent string) string

pub type AutoEscapeFn = fn (name string) AutoEscape

@[heap]
pub struct Environment {
pub mut:
	filters                 map[string]Value
	tests                   map[string]Value
	globals                 map[string]Value
	undefined_behavior      UndefinedBehavior
	debug                   bool = true
	recursion_limit         int  = max_recursion_depth
	ws_config               WhitespaceConfig
	// syntax is the templates' syntax; see set_syntax.
	syntax SyntaxConfig
	// unicode lets identifiers be Unicode (XID_Start then XID_Continue)
	// and compares strings with case ignored by Unicode's case folding, as
	// MiniJinja's unicode feature. Off by default, as in MiniJinja.
	unicode bool
	default_auto_escape     AutoEscapeFn = default_auto_escape_callback
	formatter               FormatterFn  = unsafe { nil }
	unknown_method_callback ?UnknownMethodFn
	path_join_callback      ?PathJoinFn
	loader                  ?LoaderFn
mut:
	// fuel_limit limits how many instructions a render may run; see
	// set_fuel.
	fuel_limit ?u64
	templates  map[string]&CompiledTemplate
	// mu guards templates, so one environment may render for several
	// threads, each loading the templates it needs.
	mu &sync.RwMutex = sync.new_rwmutex()
}

// new_environment returns an environment with the built-in filters,
// tests and functions, as MiniJinja's Environment::new.
pub fn new_environment() &Environment {
	return &Environment{
		filters: builtin_filters()
		tests:   builtin_tests()
		globals: builtin_globals()
	}
}

// default_auto_escape_callback escapes HTML for .html, .htm and .xml
// templates and JSON for .json, .json5, .js, .yaml and .yml ones, looking
// past a .j2, .jinja2 or .jinja ending.
pub fn default_auto_escape_callback(name string) AutoEscape {
	mut n := name
	for ext in ['.j2', '.jinja2', '.jinja'] {
		if n.ends_with(ext) {
			n = n[..n.len - ext.len]
			break
		}
	}
	last := n.all_after_last('.')
	return match last {
		'html', 'htm', 'xml' { auto_escape_html }
		'json', 'json5', 'js', 'yaml', 'yml' { auto_escape_json }
		else { auto_escape_none }
	}
}

// add_template compiles a template and keeps it under a name.
pub fn (mut e Environment) add_template(name string, source string) ! {
	t := new_compiled_template(name, source, e.parse_config(), e.default_auto_escape)!
	e.mu.lock()
	e.templates[name] = t
	e.mu.unlock()
}

pub fn (mut e Environment) remove_template(name string) {
	e.mu.lock()
	e.templates.delete(name)
	e.mu.unlock()
}

pub fn (mut e Environment) clear_templates() {
	e.mu.lock()
	e.templates = map[string]&CompiledTemplate{}
	e.mu.unlock()
}

pub fn (mut e Environment) set_loader(f LoaderFn) {
	e.loader = f
}

pub fn (mut e Environment) add_filter(name string, f fn (mut state State, args []Value) !Value) {
	e.filters[name] = from_function(name, f)
}

pub fn (mut e Environment) add_test(name string, f fn (mut state State, args []Value) !Value) {
	e.tests[name] = from_function(name, f)
}

pub fn (mut e Environment) add_function(name string, f fn (mut state State, args []Value) !Value) {
	e.globals[name] = from_function(name, f)
}

pub fn (mut e Environment) add_global(name string, value Value) {
	e.globals[name] = value
}

// get_template returns a template by name, loading and compiling it with
// the loader the first time.
pub fn (mut e Environment) get_template(name string) !&Template {
	e.mu.rlock()
	cached := e.templates[name] or { unsafe { nil } }
	e.mu.runlock()
	if cached != unsafe { nil } {
		return &Template{
			env:      e
			compiled: cached
		}
	}
	loader := e.loader or { return new_not_found(name) }
	source, found := loader(name)!
	if !found {
		return new_not_found(name)
	}
	compiled := new_compiled_template(name, source, e.parse_config(), e.default_auto_escape)!
	// Another thread may have loaded it meanwhile; the first one stays.
	e.mu.lock()
	t := e.templates[name] or {
		e.templates[name] = compiled
		compiled
	}
	e.mu.unlock()
	return &Template{
		env:      e
		compiled: t
	}
}

// template_from_named_str compiles a template that isn't kept.
pub fn (e &Environment) template_from_named_str(name string, source string) !&Template {
	t := new_compiled_template(name, source, e.parse_config(), e.default_auto_escape)!
	return &Template{
		env:      unsafe { e }
		compiled: t
		owned:    true
	}
}

pub fn (e &Environment) template_from_str(source string) !&Template {
	return e.template_from_named_str('<string>', source)
}

pub fn (e &Environment) render_str(source string, ctx Value) !string {
	t := e.template_from_str(source)!
	return t.render(ctx)
}

fn (e &Environment) get_global(name string) ?Value {
	return e.globals[name] or { return none }
}

fn (e &Environment) get_filter(name string) ?Value {
	return e.filters[name] or { return none }
}

fn (e &Environment) get_test(name string) ?Value {
	return e.tests[name] or { return none }
}

fn (e &Environment) initial_auto_escape(name string) AutoEscape {
	return e.default_auto_escape(name)
}

// format prints a value with the environment's formatter.
fn (e &Environment) format(value Value, state &State, mut out Output) ! {
	if (e.undefined_behavior == .strict || e.undefined_behavior == .semi_strict)
		&& value.repr == .undefined && !value.flag {
		return error_of(.undefined_error)
	}
	if e.formatter == unsafe { nil } {
		write_escaped(mut out, state.auto_escape, value)!
		return
	}
	e.formatter(mut out, state, value)!
}

fn (e &Environment) join_template_path(name string, parent string) string {
	if cb := e.path_join_callback {
		return cb(name, parent)
	}
	return name
}

fn (e &Environment) parse_config() ParseConfig {
	return ParseConfig{
		syntax:  e.syntax
		ws:      e.ws_config
		unicode: e.unicode
	}
}

// set_syntax sets the syntax of templates added or loaded from now on.
pub fn (mut e Environment) set_syntax(syntax SyntaxConfig) {
	e.syntax = syntax
}

// set_fuel limits how many instructions each render may run, none for no
// limit, as MiniJinja's. A render that runs out fails with out_of_fuel.
pub fn (mut e Environment) set_fuel(fuel ?u64) {
	e.fuel_limit = fuel
}

// fuel is the fuel each render gets, if limited.
pub fn (e &Environment) fuel() ?u64 {
	return e.fuel_limit
}

// compile_expression compiles an expression, such as `user.age > 18`.
pub fn (e &Environment) compile_expression(expr string) !&Expression {
	ast := parse_expr_with(expr, e.unicode) or {
		mut te := as_template_error(err)
		te.debug_info = &DebugInfo{
			template_source: expr
		}
		return te
	}
	mut g := new_code_generator('<expression>', expr)
	g.compile_expr(ast)
	instructions, _ := g.finish()
	return &Expression{
		env:          unsafe { e }
		instructions: instructions
	}
}

fn sorted_keys(m map[string]Value) []string {
	mut keys := m.keys()
	keys.sort()
	return keys
}

// debug is the environment as Rust's alternate Debug writes it at a
// depth, for debug().
fn (e &Environment) debug(depth int) string {
	pad := '    '.repeat(depth)
	inner := '    '.repeat(depth + 1)
	item := '    '.repeat(depth + 2)
	mut lines := ['Environment {']
	globals := sorted_keys(e.globals)
	if globals.len == 0 {
		lines << '${inner}globals: {},'
	} else {
		lines << '${inner}globals: {'
		for k in globals {
			lines << '${item}${debug_str(k)}: ${pretty_debug(e.globals[k] or { undefined }, depth + 2)},'
		}
		lines << '${inner}},'
	}
	for label, names in {
		'tests':     sorted_keys(e.tests)
		'filters':   sorted_keys(e.filters)
		'templates': e.template_names()
	} {
		if names.len == 0 {
			lines << '${inner}${label}: [],'
			continue
		}
		lines << '${inner}${label}: ['
		for n in names {
			lines << '${item}${debug_str(n)},'
		}
		lines << '${inner}],'
	}
	lines << '${pad}}'
	return lines.join('\n')
}

fn (e &Environment) template_copy() map[string]&CompiledTemplate {
	e.mu.rlock()
	defer {
		e.mu.runlock()
	}
	return e.templates.clone()
}

fn (e &Environment) template_names() []string {
	e.mu.rlock()
	mut names := e.templates.keys()
	e.mu.runlock()
	names.sort()
	return names
}

// Expression is a compiled expression.
pub struct Expression {
	env          &Environment
	instructions &Instructions
}

// eval evaluates the expression with a context.
pub fn (x &Expression) eval(ctx Value) !Value {
	mut out := null_output()
	rv, _ := vm_eval(x.env, x.instructions, ctx, map[string]&Instructions{}, mut out, auto_escape_none)!
	return rv
}

// empty_state is a state with no template, for calling filters, tests and
// functions outside of a template.
pub fn (e &Environment) empty_state() &State {
	return new_state(new_context(e), auto_escape_none, new_instructions('<unknown>', ''), map[string]&BlockStack{})
}

// undeclared_variables lists the variables the expression reads, with
// their attribute paths when nested.
pub fn (x &Expression) undeclared_variables(nested bool) []string {
	expr := parse_expr_with(x.instructions.source, x.env.unicode) or { return [] }
	return find_undeclared(EmitExprStmt{
		expr: expr
	}, nested)
}

// clone is a copy of the environment that can change without changing
// this one.
pub fn (e &Environment) clone() &Environment {
	return &Environment{
		filters:                 e.filters.clone()
		tests:                   e.tests.clone()
		globals:                 e.globals.clone()
		undefined_behavior:      e.undefined_behavior
		debug:                   e.debug
		recursion_limit:         e.recursion_limit
		ws_config:               e.ws_config
		syntax:                  e.syntax
		unicode:                 e.unicode
		fuel_limit:              e.fuel_limit
		default_auto_escape:     e.default_auto_escape
		formatter:               e.formatter
		unknown_method_callback: e.unknown_method_callback
		path_join_callback:      e.path_join_callback
		loader:                  e.loader
		templates:               e.template_copy()
	}
}

// global_names lists the globals' names, sorted.
pub fn (e &Environment) global_names() []string {
	return sorted_keys(e.globals)
}

// templates lists the names of the templates the environment holds.
pub fn (e &Environment) templates() []string {
	return e.template_names()
}
