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
	mref := state.macros.refs[macro_id]
	context_base := state.ctx.clone_base()
	mut ctx := new_context_with_frame(state.env, new_frame(context_base))
	ctx.push_frame(new_frame(closure))!
	if c := caller {
		ctx.store('caller', c)
	}
	ctx.incr_depth(state.ctx.depth() + macro_recursion_cost)!
	mut inner := &State{
		env:          state.env
		ctx:          ctx
		auto_escape:  state.auto_escape
		instructions: mref.instructions
		temps:        state.temps
		id:           state.id
		macros:       &MacroList{
			refs: state.macros.refs.clone()
		}
	}
	return do_eval(mut inner, mut out, Stack{
		values: args.clone()
	}, mref.offset)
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
				out.end_capture(.none_)
				m.pc = 0
				m.loaded_filters = map[int]Value{}
				m.loaded_tests = map[int]Value{}
				continue
			}
			break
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

fn (mut m Machine) step(mut state State, mut out Output) !Flow {
	instr := &state.instructions.instructions[m.pc]
	match instr.op {
		.swap {
			m.swap()
		}
		.emit_raw {
			out.write_str(instr.name)
		}
		.emit {
			m.emit(mut state, mut out)!
		}
		.store_local {
			state.ctx.store(instr.name, m.stack.pop())
		}
		.lookup {
			m.lookup(mut state, instr)!
		}
		.get_attr {
			m.get_attr(instr)!
		}
		.set_attr {
			m.set_attr(instr)!
		}
		.get_item {
			m.get_item()!
		}
		.slice {
			m.slice()!
		}
		.load_const {
			m.stack.push(instr.value)
		}
		.build_map, .build_kwargs {
			m.build_map(instr)
		}
		.merge_kwargs {
			m.merge_kwargs(state, instr)!
		}
		.build_list {
			m.build_list(instr)
		}
		.unpack_list {
			unpack_list(mut m.stack, instr.n)!
		}
		.unpack_lists {
			m.unpack_lists(instr)!
		}
		.add, .sub, .mul, .div, .int_div, .rem, .pow {
			m.binary(instr.op)!
		}
		.eq, .ne, .gt, .gte, .lt, .lte {
			m.compare(instr.op)!
		}
		.not {
			m.not()!
		}
		.string_concat {
			m.string_concat()!
		}
		.in_ {
			m.contains()!
		}
		.compare_and_preserve {
			m.compare_and_preserve(instr)!
		}
		.neg {
			m.neg()!
		}
		.push_with {
			state.ctx.push_frame(Frame{})!
		}
		.pop_frame {
			state.ctx.pop_frame()
		}
		.pop_loop_frame {
			return m.pop_loop_frame(mut state, mut out)
		}
		.is_undefined {
			m.is_undefined()
		}
		.push_loop {
			m.push_loop(mut state)!
		}
		.iterate {
			return m.iterate(mut state, instr)
		}
		.push_did_not_iterate {
			m.push_did_not_iterate(state)
		}
		.jump {
			m.pc = instr.n
			return .jump
		}
		.jump_if_false {
			return m.jump_if_false(instr)
		}
		.jump_if_false_or_pop {
			return m.jump_if_false_or_pop(instr)
		}
		.jump_if_true_or_pop {
			return m.jump_if_true_or_pop(instr)
		}
		.push_auto_escape {
			m.push_auto_escape(mut state)!
		}
		.pop_auto_escape {
			state.auto_escape = m.auto_escape_stack.pop()
		}
		.begin_capture {
			out.begin_capture(instr.mode)
		}
		.end_capture {
			m.stack.push(out.end_capture(state.auto_escape))
		}
		.apply_filter {
			m.apply_filter(mut state, instr)!
		}
		.perform_test {
			m.perform_test(mut state, instr)!
		}
		.call_function {
			return m.call_function(mut state, mut out, instr)
		}
		.call_method {
			m.call_method(mut state, instr)!
		}
		.call_object {
			m.call_object(mut state, instr)!
		}
		.dup_top {
			m.stack.push(m.stack.peek())
		}
		.discard_top {
			m.stack.pop()
		}
		.fast_super {
			perform_super(mut state, mut out, false)!
		}
		.fast_recurse {
			return m.fast_recurse(state)
		}
		.load_blocks {
			m.load_blocks(mut state, mut out)!
		}
		.include {
			m.include(mut state, mut out, instr)!
		}
		.export_locals {
			m.export_locals(state)
		}
		.call_block {
			if m.parent_instructions == none && !out.is_discarding() {
				call_block(instr.name, mut state, mut out)!
			}
		}
		.build_macro {
			build_macro(mut m.stack, mut state, instr.n, instr.name, instr.n2)
		}
		.return_ {
			return .done
		}
		.enclose {
			m.enclose(mut state, instr)
		}
		.get_closure {
			m.get_closure(state)
		}
	}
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
	args := m.stack.get_call_args(instr)
	mut rv := undefined
	if instr.name == 'super' {
		if args.len > 0 {
			return new_error(.invalid_operation, 'super() takes no arguments')
		}
		rv = perform_super(mut state, mut out, true)!
	} else if func := state.lookup(instr.name) {
		if o := func.as_object() {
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
		}
		rv = func.call(mut state, args)!
	} else {
		return new_error(.unknown_function, '${instr.name} is unknown')
	}
	m.stack.drop_top(args.len)
	m.stack.push(rv)
	return .next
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
			'html' { return .html }
			'json' { return .json }
			'none' { return .none_ }
			else {}
		}
	} else {
		if !is_true {
			return .none_
		}
		return if initial == .none_ { AutoEscape.html } else { initial }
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
