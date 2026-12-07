module jinja

import sync.stdatomic

// The state of a rendering template, as MiniJinja's vm::state.

@[heap]
struct IdCounter {
mut:
	next u64
}

const state_ids = &IdCounter{}

// new_state_id numbers a state, so a macro knows the state it belongs to.
fn new_state_id() int {
	mut c := unsafe { state_ids }
	return int(stdatomic.add_u64(&c.next, 1))
}

struct MacroRef {
	instructions &Instructions
	offset       int
}

// BlockStack holds a block and the blocks it overrides, for super().
@[heap]
struct BlockStack {
mut:
	instructions []&Instructions
	depth        int
}

fn new_block_stack(i &Instructions) &BlockStack {
	return &BlockStack{
		instructions: [i]
	}
}

fn (b &BlockStack) current() &Instructions {
	return b.instructions[b.depth]
}

fn (mut b BlockStack) push() bool {
	if b.depth + 1 < b.instructions.len {
		b.depth++
		return true
	}
	return false
}

fn (mut b BlockStack) pop() {
	b.depth--
}

fn (mut b BlockStack) append(i &Instructions) {
	b.instructions << i
}

@[heap]
struct Temps {
mut:
	values map[string]Value
}

@[heap]
struct MacroList {
mut:
	refs []MacroRef
}

// State is a template's rendering state, which filters and functions
// receive.
@[heap]
pub struct State {
pub mut:
	env           &Environment
	auto_escape   AutoEscape
	current_block ?string
mut:
	ctx              Context
	instructions     &Instructions
	temps            &Temps
	blocks           map[string]&BlockStack
	loaded_templates map[string]bool
	id               int
	macros           &MacroList
	fuel_tracker     &FuelTracker = unsafe { nil }
}

fn new_state(ctx Context, auto_escape AutoEscape, instructions &Instructions, blocks map[string]&BlockStack) &State {
	id := new_state_id()
	return &State{
		env:          ctx.env
		ctx:          ctx
		auto_escape:  auto_escape
		instructions: instructions
		blocks:       blocks
		temps:        &Temps{}
		id:           id
		macros:       &MacroList{}
		fuel_tracker: new_fuel_tracker(ctx.env.fuel())
	}
}

pub fn (s &State) name() string {
	return s.instructions.name
}

pub fn (s &State) undefined_behavior() UndefinedBehavior {
	return s.env.undefined_behavior
}

pub fn (s &State) lookup(name string) ?Value {
	return s.ctx.load(name)
}

// get_template loads another template, by the environment's path join.
pub fn (s &State) get_template(name string) !&Template {
	return s.env.get_template(s.env.join_template_path(name, s.name()))
}

pub fn (mut s State) apply_filter(name string, args []Value) !Value {
	f := s.env.get_filter(name) or { return error_of(.unknown_filter) }
	return f.call(mut s, args)
}

pub fn (mut s State) perform_test(name string, args []Value) !bool {
	t := s.env.get_test(name) or { return error_of(.unknown_test) }
	return t.call(mut s, args)!.is_true()
}

// format prints a value as the template would.
pub fn (mut s State) format(value Value) !string {
	mut out := new_output()
	s.env.format(value, s, mut out)!
	return out.result()
}

pub fn (s &State) get_temp(name string) ?Value {
	return s.temps.values[name] or { return none }
}

pub fn (mut s State) set_temp(name string, value Value) {
	s.temps.values[name] = value
}

// get_or_set_temp returns a temp, setting it to what make returns first if
// it isn't set (Rust's get_or_set_temp_object).
pub fn (mut s State) get_or_set_temp(name string, make fn () Value) Value {
	if v := s.get_temp(name) {
		return v
	}
	v := make()
	s.set_temp(name, v)
	return v
}

// known_variables lists the variables the state can see, globals included.
pub fn (s &State) known_variables() []string {
	return s.ctx.known_variables(true)
}

// make_debug_info records what an error report shows about the state.
fn (s &State) make_debug_info(pc int, instructions &Instructions) DebugInfo {
	mut locals := map[string]Value{}
	mut order := []string{}
	for name in instructions.get_referenced_names(pc) {
		if v := s.lookup(name) {
			locals[name] = v
			order << name
		}
	}
	return DebugInfo{
		template_source:   instructions.source
		referenced_locals: locals
		referenced_order:  order
	}
}

// debug is the state as Rust's alternate Debug writes it, for debug().
fn (s &State) debug() string {
	mut vars := s.ctx.known_variables(false)
	vars.sort()
	mut ctx_lines := []string{}
	for key in vars {
		v := s.ctx.load(key) or { undefined }
		ctx_lines << '        ${debug_str(key)}: ${pretty_debug(v, 2)},'
	}
	current_block := if b := s.current_block { 'Some(${debug_str(b)})' } else { 'None' }
	mut lines := ['State {', '    name: ${debug_str(s.name())},', '    current_block: ${current_block},',
		'    auto_escape: ${s.auto_escape.debug_name()},']
	if ctx_lines.len == 0 {
		lines << '    ctx: {},'
	} else {
		lines << '    ctx: {'
		lines << ctx_lines
		lines << '    },'
	}
	lines << '    env: ${s.env.debug(1)},'
	lines << '}'
	return lines.join('\n')
}

// auto_escape is how the state escapes what it prints.
pub fn (s &State) current_auto_escape() AutoEscape {
	return s.auto_escape
}
