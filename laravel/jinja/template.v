module jinja

// Compiled templates, as MiniJinja's template module.

// CompiledTemplate is a template's instructions and blocks.
@[heap]
pub struct CompiledTemplate {
pub:
	instructions        &Instructions
	blocks              map[string]&Instructions
	buffer_size_hint    int
	initial_auto_escape AutoEscape
	syntax              SyntaxConfig
	unicode             bool
}

fn new_compiled_template(name string, source string, cfg ParseConfig, auto_escape AutoEscapeFn) !&CompiledTemplate {
	ast := parse_with(source, name, cfg) or {
		mut e := as_template_error(err)
		if e.debug_info == none {
			e.debug_info = &DebugInfo{
				template_source: source
			}
		}
		return e
	}
	mut g := new_code_generator(name, source)
	g.compile_stmt(ast)
	hint := g.buffer_size_hint()
	instructions, blocks := g.finish()
	return &CompiledTemplate{
		instructions:        instructions
		blocks:              blocks
		buffer_size_hint:    hint
		initial_auto_escape: auto_escape(name)
		syntax:              cfg.syntax
		unicode:             cfg.unicode
	}
}

// Template is a template of an environment.
pub struct Template {
pub:
	env      &Environment
	compiled &CompiledTemplate
	owned    bool
}

pub fn (t &Template) name() string {
	return t.compiled.instructions.name
}

pub fn (t &Template) source() string {
	return t.compiled.instructions.source
}

// render renders the template with a context, a map of values.
pub fn (t &Template) render(ctx Value) !string {
	mut out := new_output()
	t.eval(ctx, mut out)!
	return out.result()
}

// render_captured renders the template and returns its output and state,
// for rendering its blocks or calling its macros afterwards.
pub fn (t &Template) render_captured(ctx Value) !(string, &State) {
	mut out := new_output()
	_, state := t.eval(ctx, mut out)!
	return out.result(), state
}

fn (t &Template) eval(ctx Value, mut out Output) !(Value, &State) {
	return vm_eval(t.env, t.compiled.instructions, ctx, t.compiled.blocks, mut out, t.compiled.initial_auto_escape)
}

// undeclared_variables lists the variables the template reads that it
// doesn't set.
pub fn (t &Template) undeclared_variables(nested bool) []string {
	ast := parse_with(t.source(), t.name(), ParseConfig{
		syntax:  t.compiled.syntax
		unicode: t.compiled.unicode
	}) or { return [] }
	return find_undeclared(ast, nested)
}

// render_block renders one block of a state's template.
pub fn (mut s State) render_block(name string) !string {
	mut out := new_output()
	call_block(name, mut s, mut out)!
	return out.result()
}

// call_macro calls a macro the template defined.
pub fn (mut s State) call_macro(name string, args []Value) !string {
	f := s.lookup(name) or { return new_error(.unknown_function, 'macro not found') }
	return f.call(mut s, args)!.display()
}

// exports lists the top-level variables the template set.
pub fn (s &State) exports() []string {
	mut keys := s.ctx.exports().keys()
	keys.sort()
	return keys
}

// new_state is a state for the template without rendering it, for
// calling filters with the template's auto escaping.
pub fn (t &Template) new_state() &State {
	return new_state(new_context(t.env), t.compiled.initial_auto_escape, t.compiled.instructions,
		prepare_blocks(t.compiled.blocks))
}
