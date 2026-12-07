module jinja

// The virtual machine that runs compiled templates, as MiniJinja's vm.

const include_recursion_cost = 10
const macro_recursion_cost = 4

fn prepare_blocks(blocks map[string]&Instructions) map[string]&BlockStack {
	mut rv := map[string]&BlockStack{}
	for name, instr in blocks {
		rv[name] = new_block_stack(instr)
	}
	return rv
}

fn normalize_filter_test_name(name string) string {
	mut has_ws := false
	for c in name.bytes() {
		if is_ascii_whitespace(c) {
			has_ws = true
			break
		}
	}
	if !has_ws {
		return name
	}
	mut out := []u8{}
	for c in name.bytes() {
		if !is_ascii_whitespace(c) {
			out << c
		}
	}
	return out.bytestr()
}

// vm_eval runs a template's instructions with a root context.
fn vm_eval(env &Environment, instructions &Instructions, root Value, blocks map[string]&Instructions, mut out Output, auto_escape AutoEscape) !(Value, &State) {
	checked_root := root.validate()!
	mut state := new_state(new_context_with_frame(env, new_frame(checked_root)), auto_escape,
		instructions, prepare_blocks(blocks))
	rv := eval_state(mut state, mut out)!
	return rv, state
}

// eval_macro runs a macro's body in a state of its own.
fn eval_macro(mut state State, macro_id int, mut out Output, closure Value, caller ?Value, args []Value) !Value {
	mut inner := macro_state(mut state, macro_id, closure, caller)!
	return do_eval(mut inner, mut out, Stack{
		values: args.clone()
	}, state.macros.refs[macro_id].offset)
}

// macro_state is the state a macro's body runs in.
@[noinline]
fn macro_state(mut state State, macro_id int, closure Value, caller ?Value) !&State {
	mref := state.macros.refs[macro_id]
	context_base := state.ctx.clone_base()
	mut ctx := new_context_with_frame(state.env, new_frame(context_base))
	ctx.push_frame(new_frame(closure))!
	if c := caller {
		ctx.store('caller', c)
	}
	ctx.incr_depth(state.ctx.depth() + macro_recursion_cost)!
	return &State{
		env:          state.env
		ctx:          ctx
		auto_escape:  state.auto_escape
		instructions: mref.instructions
		temps:        state.temps
		id:           state.id
		macros:       &MacroList{
			refs: state.macros.refs.clone()
		}
		fuel_tracker: state.fuel_tracker
	}
}

fn eval_state(mut state State, mut out Output) !Value {
	return do_eval(mut state, mut out, Stack{}, 0)
}

// process_err gives an error the template and line where it happened, and
// the debug information of the state.
fn process_err(err IError, pc int, state &State) TemplateError {
	mut e := as_template_error(err)
	if e.line() == none {
		if span := state.instructions.get_span(pc) {
			e.set_filename_and_span(state.instructions.name, span)
		} else if lineno := state.instructions.get_line(pc) {
			e.set_filename_and_line(state.instructions.name, lineno)
		}
	}
	if state.env.debug && e.debug_info == none {
		e.debug_info = &DebugInfo{
			...state.make_debug_info(pc, state.instructions)
		}
	}
	return e
}

// Machine is the state of one do_eval run. Each instruction runs in its own
// small method so that the frames on the path of a recursive call (macros,
// includes, blocks) stay small under every C compiler.
@[heap]
struct Machine {
mut:
	stack                    Stack
	pc                       int
	initial_auto_escape      AutoEscape
	undefined_behavior       UndefinedBehavior
	strict_undefined         bool
	auto_escape_stack        []AutoEscape
	next_loop_recursion_jump ?RecursionJump
	loaded_filters           map[int]Value
	loaded_tests             map[int]Value
	parent_instructions      ?&Instructions
}

// Flow says what the loop does after an instruction.
enum Flow {
	next // go on with the next instruction
	jump // pc was set
	done // stop evaluating
}

fn do_eval(mut state State, mut out Output, initial_stack Stack, initial_pc int) !Value {
	undefined_behavior := state.undefined_behavior()
	mut m := &Machine{
		stack:               initial_stack
		pc:                  initial_pc
		initial_auto_escape: state.auto_escape
		undefined_behavior:  undefined_behavior
		strict_undefined:    undefined_behavior == .strict || undefined_behavior == .semi_strict
	}
	for {
		if m.pc >= state.instructions.instructions.len {
			if p := m.parent_instructions {
				state.instructions = p
				m.parent_instructions = none
				out.end_capture(auto_escape_none)
				m.pc = 0
				m.loaded_filters = map[int]Value{}
				m.loaded_tests = map[int]Value{}
				continue
			}
			break
		}
		if !isnil(state.fuel_tracker) {
			state.fuel_tracker.track(state.instructions.instructions[m.pc].op) or {
				return process_err(err, m.pc, state)
			}
		}
		flow := m.step(mut state, mut out) or { return process_err(err, m.pc, state) }
		match flow {
			.next { m.pc++ }
			.jump {}
			.done { break }
		}
	}
	return m.stack.try_pop() or { undefined }
}

// OpHandler runs one instruction.
type OpHandler = fn (mut m Machine, mut state State, mut out Output, instr &Instr) !Flow

fn (mut m Machine) step(mut state State, mut out Output) !Flow {
	instr := &state.instructions.instructions[m.pc]
	h := op_handler(instr.op)
	return h(mut m, mut state, mut out, instr)
}

// op_handler is the function that runs an instruction. Dispatching through
// it keeps step's frame (which is on the stack of every recursive call)
// to one call.
fn op_handler(op Op) OpHandler {
	return match op {
		.swap { run_swap }
		.emit_raw { run_emit_raw }
		.emit { run_emit }
		.store_local { run_store_local }
		.lookup { run_lookup }
		.get_attr { run_get_attr }
		.set_attr { run_set_attr }
		.get_item { run_get_item }
		.slice { run_slice }
		.load_const { run_load_const }
		.build_map, .build_kwargs { run_build_map }
		.merge_kwargs { run_merge_kwargs }
		.build_list { run_build_list }
		.unpack_list { run_unpack_list }
		.unpack_lists { run_unpack_lists }
		.add, .sub, .mul, .div, .int_div, .rem, .pow { run_add }
		.eq, .ne, .gt, .gte, .lt, .lte { run_eq }
		.not { run_not }
		.string_concat { run_string_concat }
		.in_ { run_in }
		.compare_and_preserve { run_compare_and_preserve }
		.neg { run_neg }
		.push_with { run_push_with }
		.pop_frame { run_pop_frame }
		.pop_loop_frame { run_pop_loop_frame }
		.is_undefined { run_is_undefined }
		.push_loop { run_push_loop }
		.iterate { run_iterate }
		.push_did_not_iterate { run_push_did_not_iterate }
		.jump { run_jump }
		.jump_if_false { run_jump_if_false }
		.jump_if_false_or_pop { run_jump_if_false_or_pop }
		.jump_if_true_or_pop { run_jump_if_true_or_pop }
		.push_auto_escape { run_push_auto_escape }
		.pop_auto_escape { run_pop_auto_escape }
		.begin_capture { run_begin_capture }
		.end_capture { run_end_capture }
		.apply_filter { run_apply_filter }
		.perform_test { run_perform_test }
		.call_function { run_call_function }
		.call_method { run_call_method }
		.call_object { run_call_object }
		.dup_top { run_dup_top }
		.discard_top { run_discard_top }
		.fast_super { run_fast_super }
		.fast_recurse { run_fast_recurse }
		.load_blocks { run_load_blocks }
		.include { run_include }
		.export_locals { run_export_locals }
		.call_block { run_call_block }
		.build_macro { run_build_macro }
		.return_ { run_return }
		.enclose { run_enclose }
		.get_closure { run_get_closure }
	}
}

fn run_swap(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		m.swap()
	return .next
}

fn run_emit_raw(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		out.write_str(instr.name)
	return .next
}

fn run_emit(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		m.emit(mut state, mut out)!
	return .next
}

fn run_store_local(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		state.ctx.store(instr.name, m.stack.pop())
	return .next
}

fn run_lookup(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		m.lookup(mut state, instr)!
	return .next
}

fn run_get_attr(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		m.get_attr(instr)!
	return .next
}

fn run_set_attr(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		m.set_attr(instr)!
	return .next
}

fn run_get_item(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		m.get_item()!
	return .next
}

fn run_slice(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		m.slice()!
	return .next
}

fn run_load_const(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		m.stack.push(instr.value)
	return .next
}

fn run_build_map(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		m.build_map(instr)
	return .next
}

fn run_merge_kwargs(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		m.merge_kwargs(state, instr)!
	return .next
}

fn run_build_list(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		m.build_list(instr)
	return .next
}

fn run_unpack_list(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		unpack_list(mut m.stack, instr.n)!
	return .next
}

fn run_unpack_lists(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		m.unpack_lists(instr)!
	return .next
}

fn run_add(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		m.binary(instr.op)!
	return .next
}

fn run_eq(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		m.compare(instr.op)!
	return .next
}

fn run_not(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		m.not()!
	return .next
}

fn run_string_concat(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		m.string_concat()!
	return .next
}

fn run_in(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		m.contains()!
	return .next
}

fn run_compare_and_preserve(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		m.compare_and_preserve(instr)!
	return .next
}

fn run_neg(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		m.neg()!
	return .next
}

fn run_push_with(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		state.ctx.push_frame(Frame{})!
	return .next
}

fn run_pop_frame(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		state.ctx.pop_frame()
	return .next
}

fn run_pop_loop_frame(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		return m.pop_loop_frame(mut state, mut out)
}

fn run_is_undefined(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		m.is_undefined()
	return .next
}

fn run_push_loop(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		m.push_loop(mut state)!
	return .next
}

fn run_iterate(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		return m.iterate(mut state, instr)
}

fn run_push_did_not_iterate(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		m.push_did_not_iterate(state)
	return .next
}

fn run_jump(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		m.pc = instr.n
		return .jump
}

fn run_jump_if_false(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		return m.jump_if_false(instr)
}

fn run_jump_if_false_or_pop(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		return m.jump_if_false_or_pop(instr)
}

fn run_jump_if_true_or_pop(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		return m.jump_if_true_or_pop(instr)
}

fn run_push_auto_escape(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		m.push_auto_escape(mut state)!
	return .next
}

fn run_pop_auto_escape(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		state.auto_escape = m.auto_escape_stack.pop()
	return .next
}

fn run_begin_capture(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		out.begin_capture(instr.mode)
	return .next
}

fn run_end_capture(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		m.stack.push(out.end_capture(state.auto_escape))
	return .next
}

fn run_apply_filter(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		m.apply_filter(mut state, instr)!
	return .next
}

fn run_perform_test(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		m.perform_test(mut state, instr)!
	return .next
}

fn run_call_function(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		return m.call_function(mut state, mut out, instr)
}

fn run_call_method(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		m.call_method(mut state, instr)!
	return .next
}

fn run_call_object(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		m.call_object(mut state, instr)!
	return .next
}

fn run_dup_top(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		m.stack.push(m.stack.peek())
	return .next
}

fn run_discard_top(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		m.stack.pop()
	return .next
}

fn run_fast_super(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		perform_super(mut state, mut out, false)!
	return .next
}

fn run_fast_recurse(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		return m.fast_recurse(state)
}

fn run_load_blocks(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		m.load_blocks(mut state, mut out)!
	return .next
}

fn run_include(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		m.include(mut state, mut out, instr)!
	return .next
}

fn run_export_locals(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		m.export_locals(state)
	return .next
}

fn run_call_block(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		if m.parent_instructions == none && !out.is_discarding() {
			call_block(instr.name, mut state, mut out)!
		}
	return .next
}

fn run_build_macro(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		build_macro(mut m.stack, mut state, instr.n, instr.name, instr.n2)
	return .next
}

fn run_return(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		return .done
}

fn run_enclose(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		m.enclose(mut state, instr)
	return .next
}

fn run_get_closure(mut m Machine, mut state State, mut out Output, instr &Instr) !Flow {
		m.get_closure(state)
	return .next
}

fn (mut m Machine) swap() {
	a := m.stack.pop()
	b := m.stack.pop()
	m.stack.push(a)
	m.stack.push(b)
}

fn (mut m Machine) emit(mut state State, mut out Output) ! {
	value := m.stack.pop()
	if state.env.formatter == unsafe { nil } {
		if m.strict_undefined && value.repr == .undefined && !value.flag {
			return error_of(.undefined_error)
		}
		write_escaped(mut out, state.auto_escape, value)!
	} else {
		state.env.format(value, state, mut out)!
	}
}

fn (mut m Machine) lookup(mut state State, instr &Instr) ! {
	v := state.lookup(instr.name) or { undefined }
	m.stack.push(v.validate()!)
}

fn (mut m Machine) get_attr(instr &Instr) ! {
	a := m.stack.pop()
	if value := a.get_attr_fast(instr.name) {
		m.stack.push(value.validate()!)
	} else {
		m.stack.push(m.undefined_behavior.handle_undefined(a.is_undefined())!)
	}
}

fn (mut m Machine) set_attr(instr &Instr) ! {
	b := m.stack.pop()
	a := m.stack.pop()
	if o := b.as_object() {
		mut c := o
		if mut c is NamespaceObject {
			c.set_value(instr.name, a)
			return
		}
	}
	return new_error(.invalid_operation, 'can only assign to namespaces, not ${b.kind()}')
}

fn (mut m Machine) get_item() ! {
	a := m.stack.pop()
	b := m.stack.pop()
	if value := b.get_item_opt(a) {
		m.stack.push(value.validate()!)
	} else {
		m.stack.push(m.undefined_behavior.handle_undefined(b.is_undefined())!)
	}
}

fn (mut m Machine) slice() ! {
	step := m.stack.pop()
	stop := m.stack.pop()
	b := m.stack.pop()
	a := m.stack.pop()
	if a.is_undefined() && m.undefined_behavior == .strict {
		return error_of(.undefined_error)
	}
	m.stack.push(op_slice(a, b, stop, step)!)
}

fn (mut m Machine) build_map(instr &Instr) {
	mut vm := new_value_map()
	m.stack.reverse_top(instr.n * 2)
	for _ in 0 .. instr.n {
		key := m.stack.pop()
		value := m.stack.pop()
		vm.insert(key, value)
	}
	m.stack.push(if instr.op == .build_map { from_map(vm) } else { kwargs_value(vm) })
}

fn (mut m Machine) merge_kwargs(state &State, instr &Instr) ! {
	mut sources := []Value{}
	for _ in 0 .. instr.n {
		sources << m.stack.pop()
	}
	sources = sources.reverse()
	m.stack.push(merge_kwargs(state.env, sources)!)
}

fn (mut m Machine) build_list(instr &Instr) {
	count := if instr.has_count { instr.n } else { m.stack.pop().as_usize() or { 0 } }
	mut v := []Value{cap: count}
	for _ in 0 .. count {
		v << m.stack.pop()
	}
	m.stack.push(from_seq(v.reverse()))
}

fn (mut m Machine) unpack_lists(instr &Instr) ! {
	mut lists := []Value{}
	for _ in 0 .. instr.n {
		lists << m.stack.pop()
	}
	mut n := 0
	for i := lists.len - 1; i >= 0; i-- {
		mut it := lists[i].try_iter()!
		for {
			item := it.next() or { break }
			m.stack.push(item)
			n++
		}
	}
	m.stack.push(from_u64(u64(n)))
}

fn (mut m Machine) binary(o Op) ! {
	b := m.stack.pop()
	a := m.stack.pop()
	m.stack.push(binary_op(o, a, b)!)
}

fn (mut m Machine) compare(o Op) ! {
	b := m.stack.pop()
	a := m.stack.pop()
	m.undefined_behavior.assert_value_not_undefined(a)!
	m.undefined_behavior.assert_value_not_undefined(b)!
	m.stack.push(from_bool(compare_by(o, a, b)))
}

fn (mut m Machine) not() ! {
	a := m.stack.pop()
	t := m.undefined_behavior.is_true(a)!
	m.stack.push(from_bool(!t))
}

fn (mut m Machine) string_concat() ! {
	a := m.stack.pop()
	b := m.stack.pop()
	m.undefined_behavior.assert_value_not_undefined(b)!
	m.undefined_behavior.assert_value_not_undefined(a)!
	m.stack.push(string_concat(b, a))
}

fn (mut m Machine) contains() ! {
	a := m.stack.pop()
	b := m.stack.pop()
	m.undefined_behavior.assert_iterable(a)!
	m.undefined_behavior.assert_value_not_undefined(b)!
	m.stack.push(op_contains(a, b)!)
}

fn (mut m Machine) compare_and_preserve(instr &Instr) ! {
	b := m.stack.pop()
	a := m.stack.pop()
	mut result := false
	if instr.cmp in [.in_, .not_in] {
		m.undefined_behavior.assert_iterable(b)!
		m.undefined_behavior.assert_value_not_undefined(a)!
		contains := op_contains(b, a)!.is_true()
		result = if instr.cmp == .not_in { !contains } else { contains }
	} else {
		m.undefined_behavior.assert_value_not_undefined(a)!
		m.undefined_behavior.assert_value_not_undefined(b)!
		result = match instr.cmp {
			.eq { values_equal(a, b) }
			.ne { !values_equal(a, b) }
			.lt { compare_values(a, b) < 0 }
			.lte { compare_values(a, b) <= 0 }
			.gt { compare_values(a, b) > 0 }
			else { compare_values(a, b) >= 0 }
		}
	}
	m.stack.push(b)
	m.stack.push(from_bool(result))
}

fn (mut m Machine) neg() ! {
	a := m.stack.pop()
	m.stack.push(op_neg(a)!)
}

fn (mut m Machine) pop_loop_frame(mut state State, mut out Output) Flow {
	frame := state.ctx.pop_frame()
	mut l := frame.current_loop or { panic('pop_loop_frame without a loop') }
	if jump := l.current_recursion_jump {
		l.current_recursion_jump = none
		m.pc = jump.target
		if jump.capture {
			m.stack.push(out.end_capture(state.auto_escape))
		}
		return .jump
	}
	return .next
}

fn (mut m Machine) is_undefined() {
	a := m.stack.pop()
	m.stack.push(from_bool(a.is_undefined()))
}

fn (mut m Machine) push_loop(mut state State) ! {
	a := m.stack.pop()
	instr := &state.instructions.instructions[m.pc]
	jump := m.next_loop_recursion_jump
	m.next_loop_recursion_jump = none
	push_loop(mut state, a, instr.n, m.pc, jump)!
}

fn (mut m Machine) iterate(mut state State, instr &Instr) !Flow {
	if item := state.ctx.next_loop_item() {
		m.stack.push(item.validate()!)
		return .next
	}
	m.pc = instr.n
	return .jump
}

fn (mut m Machine) push_did_not_iterate(state &State) {
	l := state.ctx.current_loop() or { panic('no loop') }
	m.stack.push(from_bool(l.did_not_iterate()))
}

fn (mut m Machine) jump_if_false(instr &Instr) !Flow {
	a := m.stack.pop()
	if !m.undefined_behavior.is_true(a)! {
		m.pc = instr.n
		return .jump
	}
	return .next
}

fn (mut m Machine) jump_if_false_or_pop(instr &Instr) !Flow {
	if !m.undefined_behavior.is_true(m.stack.peek())! {
		m.pc = instr.n
		return .jump
	}
	m.stack.pop()
	return .next
}

fn (mut m Machine) jump_if_true_or_pop(instr &Instr) !Flow {
	if m.undefined_behavior.is_true(m.stack.peek())! {
		m.pc = instr.n
		return .jump
	}
	m.stack.pop()
	return .next
}

fn (mut m Machine) push_auto_escape(mut state State) ! {
	a := m.stack.pop()
	m.auto_escape_stack << state.auto_escape
	state.auto_escape = derive_auto_escape(a, m.initial_auto_escape)!
}

fn (mut m Machine) apply_filter(mut state State, instr &Instr) ! {
	name := normalize_filter_test_name(instr.name)
	filter := lookup_cached(mut m.loaded_filters, instr.n2, state.env.filters, name) or {
		return new_error(.unknown_filter, 'filter ${name} is unknown')
	}
	args := m.stack.get_call_args(instr)
	r := filter.call(mut state, args)!
	m.stack.drop_top(args.len)
	m.stack.push(r)
}

fn (mut m Machine) perform_test(mut state State, instr &Instr) ! {
	name := normalize_filter_test_name(instr.name)
	test := lookup_cached(mut m.loaded_tests, instr.n2, state.env.tests, name) or {
		return new_error(.unknown_test, 'test ${name} is unknown')
	}
	args := m.stack.get_call_args(instr)
	r := test.call(mut state, args)!
	m.stack.drop_top(args.len)
	m.stack.push(from_bool(r.is_true()))
}

fn (mut m Machine) call_function(mut state State, mut out Output, instr &Instr) !Flow {
	if instr.name == 'super' {
		return m.call_super(mut state, mut out, instr)
	}
	func := state.lookup(instr.name) or {
		return new_error(.unknown_function, '${instr.name} is unknown')
	}
	if func.is_loop_object() {
		return m.call_loop(mut out, instr, func)
	}
	args := m.stack.get_call_args(instr)
	rv := func.call(mut state, args)!
	m.stack.drop_top(args.len)
	m.stack.push(rv)
	return .next
}

@[noinline]
fn (mut m Machine) call_super(mut state State, mut out Output, instr &Instr) !Flow {
	args := m.stack.get_call_args(instr)
	if args.len > 0 {
		return new_error(.invalid_operation, 'super() takes no arguments')
	}
	rv := perform_super(mut state, mut out, true)!
	m.stack.drop_top(args.len)
	m.stack.push(rv)
	return .next
}

// call_loop starts a recursive loop: loop(items) jumps back to the loop's
// start instead of calling anything.
@[noinline]
fn (mut m Machine) call_loop(mut out Output, instr &Instr, func Value) !Flow {
	args := m.stack.get_call_args(instr)
	o := func.as_object() or { return new_error(.invalid_operation, 'not a loop') }
	if o is LoopObject {
		if args.len != 1 {
			return new_error(.invalid_operation, 'loop() takes one argument')
		}
		target := o.recurse_jump_target or {
			return new_error(.invalid_operation, 'cannot recurse outside of recursive loop')
		}
		m.next_loop_recursion_jump = RecursionJump{m.pc + 1, true}
		out.begin_capture(.capture)
		m.pc = target
		return .jump
	}
	return new_error(.invalid_operation, 'not a loop')
}

fn (mut m Machine) call_method(mut state State, instr &Instr) ! {
	args := m.stack.get_call_args(instr)
	mut recv := args[0]
	a := recv.call_method(mut state, instr.name, args[1..])!
	m.stack.drop_top(args.len)
	m.stack.push(a)
}

fn (mut m Machine) call_object(mut state State, instr &Instr) ! {
	args := m.stack.get_call_args(instr)
	a := args[0].call(mut state, args[1..])!
	m.stack.drop_top(args.len)
	m.stack.push(a)
}

fn (mut m Machine) fast_recurse(state &State) !Flow {
	l := state.ctx.current_loop() or { return new_error(.unknown_function, 'loop is unknown') }
	target := l.object.recurse_jump_target or {
		return new_error(.invalid_operation, 'cannot recurse outside of recursive loop')
	}
	m.next_loop_recursion_jump = RecursionJump{m.pc + 1, false}
	m.pc = target
	return .jump
}

fn (mut m Machine) load_blocks(mut state State, mut out Output) ! {
	a := m.stack.pop()
	if _ := m.parent_instructions {
		return new_error(.invalid_operation, 'tried to extend a second time in a template')
	}
	m.parent_instructions = load_blocks(a, mut state)!
	out.begin_capture(.discard)
}

fn (mut m Machine) include(mut state State, mut out Output, instr &Instr) ! {
	a := m.stack.pop()
	perform_include(a, mut state, mut out, instr.flag)!
}

fn (mut m Machine) export_locals(state &State) {
	captured := m.stack.pop()
	frame := state.ctx.stack[state.ctx.stack.len - 1]
	mut values := new_value_map()
	for key in frame.sorted_local_keys() {
		values.insert(from_str(key), frame.locals[key] or { undefined })
	}
	m.stack.push(from_object(&ModuleObject{
		values:   values
		captured: captured
	}))
}

fn (mut m Machine) enclose(mut state State, instr &Instr) {
	if state.ctx.closure() == none {
		closure := &ClosureObject{}
		state.ctx.reset_closure(closure)
	}
	state.ctx.enclose(instr.name)
}

fn (mut m Machine) get_closure(state &State) {
	if c := state.ctx.closure() {
		m.stack.push(from_object(c))
	} else {
		m.stack.push(undefined)
	}
}

fn compare_by(o Op, a Value, b Value) bool {
	return match o {
		.eq { values_equal(a, b) }
		.ne { !values_equal(a, b) }
		.gt { compare_values(a, b) > 0 }
		.gte { compare_values(a, b) >= 0 }
		.lt { compare_values(a, b) < 0 }
		else { compare_values(a, b) <= 0 }
	}
}

// lookup_cached finds a filter or test by name, keeping it by its local id.
fn lookup_cached(mut cache map[int]Value, id int, table map[string]Value, name string) ?Value {
	if id == 255 {
		return table[name] or { return none }
	}
	if v := cache[id] {
		return v
	}
	v := table[name] or { return none }
	cache[id] = v
	return v
}

fn merge_kwargs(env &Environment, values []Value) !Value {
	mut rv := new_value_map()
	for value in values {
		env.undefined_behavior.assert_iterable(value)!
		o := value.as_object() or {
			return new_error(.invalid_operation, 'attempted to apply keyword arguments from non map (got ${value.kind()})')
		}
		if o.repr() != .map {
			return new_error(.invalid_operation, 'attempted to apply keyword arguments from non map (got ${value.kind()})')
		}
		pairs := object_try_iter_pairs(o) or {
			return new_error(.invalid_operation, 'attempted to apply keyword arguments from non map (got ${value.kind()})')
		}
		for p in pairs {
			rv.insert(p.key, p.value)
		}
	}
	return kwargs_value(rv)
}

fn perform_include(name Value, mut state State, mut out Output, ignore_missing bool) ! {
	mut choices := []Value{}
	if o := name.as_object() {
		if mut it := object_try_iter(o) {
			choices = it.collect()
		}
	} else {
		choices = [name]
	}
	mut templates_tried := []Value{}
	for choice in choices {
		choice_name := choice.as_str() or {
			return new_error(.invalid_operation, 'template name was not a string')
		}
		tmpl := state.get_template(choice_name) or {
			if is_kind(err, .template_not_found) {
				templates_tried << choice
				continue
			}
			return err
		}
		old_escape := state.auto_escape
		state.auto_escape = tmpl.compiled.initial_auto_escape
		old_instructions := state.instructions
		state.instructions = tmpl.compiled.instructions
		old_blocks := state.blocks.clone()
		state.blocks = prepare_blocks(tmpl.compiled.blocks)
		old_loaded := state.loaded_templates.clone()
		state.ctx.incr_depth(include_recursion_cost)!
		old_closure := state.ctx.take_closure()
		rv := eval_state(mut state, mut out)
		state.ctx.reset_closure(old_closure)
		state.ctx.decr_depth(include_recursion_cost)
		state.loaded_templates = old_loaded.clone()
		state.auto_escape = old_escape
		state.instructions = old_instructions
		state.blocks = old_blocks.clone()
		rv or {
			return new_error(.bad_include, 'error in "${tmpl.name()}"').with_source(err)
		}
		return
	}
	if templates_tried.len > 0 && !ignore_missing {
		if templates_tried.len == 1 {
			return new_error(.template_not_found, 'tried to include non-existing template ${templates_tried[0].debug()}')
		}
		return new_error(.template_not_found, 'tried to include one of multiple templates, none of which existed ${from_seq(templates_tried).display()}')
	}
}

fn perform_super(mut state State, mut out Output, capture bool) !Value {
	name := state.current_block or {
		return new_error(.invalid_operation, 'cannot super outside of block')
	}
	mut block_stack := state.blocks[name] or { panic('missing block ${name}') }
	if !block_stack.push() {
		return new_error(.invalid_operation, 'no parent block exists')
	}
	if capture {
		out.begin_capture(.capture)
	}
	old_instructions := state.instructions
	state.instructions = block_stack.current()
	state.ctx.push_frame(Frame{})!
	rv := eval_state(mut state, mut out)
	state.ctx.pop_frame()
	state.instructions = old_instructions
	block_stack.pop()
	rv or { return new_error(.eval_block, 'error in super block').with_source(err) }
	if capture {
		return out.end_capture(state.auto_escape)
	}
	return undefined
}

fn load_blocks(name Value, mut state State) !&Instructions {
	n := name.as_str() or { return new_error(.invalid_operation, 'template name was not a string') }
	if n in state.loaded_templates {
		return new_error(.invalid_operation, 'cycle in template inheritance. ${debug_str(n)} was referenced more than once')
	}
	tmpl := state.get_template(n)!
	state.loaded_templates[tmpl.compiled.instructions.name] = true
	for block_name, instr in tmpl.compiled.blocks {
		if mut bs := state.blocks[block_name] {
			bs.append(instr)
		} else {
			state.blocks[block_name] = &BlockStack{
				instructions: [instr]
			}
		}
	}
	return tmpl.compiled.instructions
}

// call_block renders a block of the template.
fn call_block(name string, mut state State, mut out Output) !Value {
	block_stack := state.blocks[name] or {
		return new_error(.unknown_block, "block '${name}' not found")
	}
	if block_stack.instructions.len == 1 && block_stack.current().required_block {
		return new_error(.invalid_operation, "Required block '${name}' not found")
	}
	old_block := state.current_block
	state.current_block = name
	old_instructions := state.instructions
	state.instructions = block_stack.current()
	state.ctx.push_frame(Frame{})!
	rv := eval_state(mut state, mut out) or {
		state.ctx.pop_frame()
		state.instructions = old_instructions
		state.current_block = old_block
		return err
	}
	state.ctx.pop_frame()
	state.instructions = old_instructions
	state.current_block = old_block
	return rv
}

fn derive_auto_escape(value Value, initial AutoEscape) !AutoEscape {
	s := value.as_str()
	is_true := values_equal(value, from_bool(true))
	if text := s {
		match text {
			'html' { return auto_escape_html }
			'json' { return auto_escape_json }
			'none' { return auto_escape_none }
			else {}
		}
	} else {
		if !is_true {
			return auto_escape_none
		}
		return if initial.kind == .none_ { auto_escape_html } else { initial }
	}
	return new_error(.invalid_operation, 'invalid value to autoescape tag')
}

fn push_loop(mut state State, iterable Value, flags int, pc int, current_recursion_jump ?RecursionJump) ! {
	iter := state.undefined_behavior().try_iter(iterable) or {
		if jump := current_recursion_jump {
			inner := process_err(err, pc, state)
			call_err := process_err(new_error(.invalid_operation, 'cannot recurse because of non-iterable value'),
				jump.target - 1, state)
			return call_err.with_source(inner)
		}
		return process_err(err, pc, state)
	}
	mut depth := 0
	if l := state.ctx.current_loop() {
		if _ := l.object.recurse_jump_target {
			depth = l.object.depth + 1
		}
	}
	recurse_target := if flags & loop_flag_recursive != 0 { ?int(pc) } else { ?int(none) }
	state.ctx.push_frame(Frame{
		current_loop: new_loop_state(iter, depth, flags & loop_flag_with_loop_var != 0, recurse_target,
			current_recursion_jump)
	}) or { return process_err(err, pc, state) }
}

fn unpack_list(mut stack Stack, count int) ! {
	top := stack.pop()
	o := top.as_object() or { return new_error(.cannot_unpack, 'value is not iterable') }
	mut it := object_try_iter(o) or { return new_error(.cannot_unpack, 'value is not iterable') }
	mut n := 0
	for {
		item := it.next() or { break }
		stack.push(item)
		n++
	}
	if n == count {
		stack.reverse_top(n)
		return
	}
	return new_error(.cannot_unpack, 'sequence of wrong length (expected ${count}, got ${n})')
}

fn build_macro(mut stack Stack, mut state State, offset int, name string, flags int) {
	mut spec_it := stack.pop().try_iter() or { empty_iter() }
	arg_spec := spec_it.collect()
	closure := stack.pop()
	macro_ref_id := state.macros.refs.len
	state.macros.refs << MacroRef{state.instructions, offset}
	stack.push(from_object(&MacroObject{
		name:             from_str(name)
		arg_spec:         arg_spec
		macro_ref_id:     macro_ref_id
		state_id:         state.id
		closure:          closure
		caller_reference: flags & macro_caller != 0
	}))
}

fn binary_op(o Op, a Value, b Value) !Value {
	return match o {
		.add { op_add(a, b)! }
		.sub { op_sub(a, b)! }
		.mul { op_mul(a, b)! }
		.div { op_div(a, b)! }
		.int_div { op_int_div(a, b)! }
		.rem { op_rem(a, b)! }
		else { op_pow(a, b)! }
	}
}
