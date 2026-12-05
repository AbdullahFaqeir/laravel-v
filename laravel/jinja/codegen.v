module jinja

// The code generator, as MiniJinja's compiler::codegen.

enum PendingKind {
	branch
	loop
	sc_bool
}

struct PendingBlock {
mut:
	kind         PendingKind
	jump_instr   int
	iter_instr   int
	jump_instrs  []int
}

struct CodeGenerator {
mut:
	instructions       &Instructions
	blocks             map[string]&Instructions
	block_order        []string
	pending_block      []PendingBlock
	current_line       int
	span_stack         []Span
	filter_local_ids   map[string]int
	test_local_ids     map[string]int
	raw_template_bytes int
}

fn new_code_generator(file string, source string) CodeGenerator {
	return CodeGenerator{
		instructions: new_instructions(file, source)
	}
}

fn get_local_id(mut ids map[string]int, name string) int {
	if id := ids[name] {
		return id
	}
	if ids.len >= max_locals {
		return 255
	}
	next_id := ids.len
	ids[name] = next_id
	return next_id
}

fn (mut g CodeGenerator) set_line(line int) {
	g.current_line = line
}

fn (mut g CodeGenerator) set_line_from_span(span Span) {
	g.set_line(span.start_line)
}

fn (mut g CodeGenerator) push_span(span Span) {
	g.span_stack << span
	g.set_line_from_span(span)
}

fn (mut g CodeGenerator) pop_span() {
	g.span_stack.pop()
}

fn (mut g CodeGenerator) add(instr Instr) int {
	if g.span_stack.len > 0 {
		span := g.span_stack.last()
		if span.start_line == g.current_line {
			return g.instructions.add_with_span(instr, span)
		}
	}
	return g.instructions.add_with_line(instr, g.current_line)
}

fn (mut g CodeGenerator) add_with_span(instr Instr, span Span) int {
	return g.instructions.add_with_span(instr, span)
}

fn (g &CodeGenerator) next_instruction() int {
	return g.instructions.instructions.len
}

fn op(o Op) Instr {
	return Instr{
		op: o
	}
}

fn op_name(o Op, name string) Instr {
	return Instr{
		op:   o
		name: name
	}
}

fn op_n(o Op, n int) Instr {
	return Instr{
		op: o
		n:  n
	}
}

fn op_value(v Value) Instr {
	return Instr{
		op:    .load_const
		value: v
	}
}

fn (g &CodeGenerator) new_subgenerator() CodeGenerator {
	mut sub := new_code_generator(g.instructions.name, g.instructions.source)
	sub.current_line = g.current_line
	if g.span_stack.len > 0 {
		sub.span_stack = [g.span_stack.last()]
	}
	return sub
}

fn (mut g CodeGenerator) finish_subgenerator(sub CodeGenerator) &Instructions {
	g.current_line = sub.current_line
	for name in sub.block_order {
		if name !in g.blocks {
			g.block_order << name
		}
		g.blocks[name] = sub.blocks[name] or { continue }
	}
	return sub.instructions
}

fn (mut g CodeGenerator) start_for_loop(with_loop_var bool, recursive bool) {
	mut flags := 0
	if with_loop_var {
		flags |= loop_flag_with_loop_var
	}
	if recursive {
		flags |= loop_flag_recursive
	}
	g.add(op_n(.push_loop, flags))
	instr := g.add(op_n(.iterate, no_target))
	g.pending_block << PendingBlock{
		kind:       .loop
		iter_instr: instr
	}
}

fn (mut g CodeGenerator) end_for_loop(push_did_not_iterate bool) {
	block := g.pending_block.pop()
	if block.kind != .loop {
		panic('unreachable')
	}
	g.add(op_n(.jump, block.iter_instr))
	loop_end := g.next_instruction()
	if push_did_not_iterate {
		g.add(op(.push_did_not_iterate))
	}
	g.add(op(.pop_loop_frame))
	mut targets := block.jump_instrs.clone()
	targets << block.iter_instr
	for instr in targets {
		g.instructions.instructions[instr].n = loop_end
	}
}

fn (mut g CodeGenerator) start_if() {
	jump_instr := g.add(op_n(.jump_if_false, no_target))
	g.pending_block << PendingBlock{
		kind:       .branch
		jump_instr: jump_instr
	}
}

fn (mut g CodeGenerator) start_else() {
	jump_instr := g.add(op_n(.jump, no_target))
	g.end_condition(jump_instr + 1)
	g.pending_block << PendingBlock{
		kind:       .branch
		jump_instr: jump_instr
	}
}

fn (mut g CodeGenerator) end_if() {
	g.end_condition(g.next_instruction())
}

fn (mut g CodeGenerator) start_sc_bool() {
	g.pending_block << PendingBlock{
		kind: .sc_bool
	}
}

fn (mut g CodeGenerator) sc_bool(and bool) {
	instr := g.instructions.add(op_n(if and { Op.jump_if_false_or_pop } else { Op.jump_if_true_or_pop },
		no_target))
	g.pending_block[g.pending_block.len - 1].jump_instrs << instr
}

fn (mut g CodeGenerator) end_sc_bool() {
	end := g.next_instruction()
	block := g.pending_block.pop()
	for instr in block.jump_instrs {
		g.instructions.instructions[instr].n = end
	}
}

fn (mut g CodeGenerator) end_condition(new_jump_instr int) {
	block := g.pending_block.pop()
	if block.kind != .branch {
		panic('unreachable')
	}
	g.instructions.instructions[block.jump_instr].n = new_jump_instr
}

fn (mut g CodeGenerator) compile_stmt(stmt Stmt) {
	match stmt {
		TemplateStmt {
			g.set_line_from_span(stmt.span)
			for node in stmt.children {
				g.compile_stmt(node)
			}
		}
		EmitExprStmt {
			g.compile_emit_expr(stmt)
		}
		EmitRawStmt {
			g.set_line_from_span(stmt.span)
			g.add(op_name(.emit_raw, stmt.raw))
			g.raw_template_bytes += stmt.raw.len
		}
		ForLoopStmt {
			g.compile_for_loop(stmt)
		}
		IfCondStmt {
			g.compile_if_stmt(stmt)
		}
		WithBlockStmt {
			g.set_line_from_span(stmt.span)
			g.add(op(.push_with))
			for a in stmt.assignments {
				g.compile_expr(a.expr)
				g.compile_assignment(a.target)
			}
			for node in stmt.body {
				g.compile_stmt(node)
			}
			g.add(op(.pop_frame))
		}
		SetStmt {
			g.set_line_from_span(stmt.span)
			g.compile_expr(stmt.expr)
			g.compile_assignment(stmt.target)
		}
		SetBlockStmt {
			g.set_line_from_span(stmt.span)
			g.add(Instr{
				op:   .begin_capture
				mode: .capture
			})
			for node in stmt.body {
				g.compile_stmt(node)
			}
			g.add(op(.end_capture))
			if filter := stmt.filter {
				g.compile_expr(filter)
			}
			g.compile_assignment(stmt.target)
		}
		AutoEscapeStmt {
			g.set_line_from_span(stmt.span)
			g.compile_expr(stmt.enabled)
			g.add(op(.push_auto_escape))
			for node in stmt.body {
				g.compile_stmt(node)
			}
			g.add(op(.pop_auto_escape))
		}
		FilterBlockStmt {
			g.set_line_from_span(stmt.span)
			g.add(Instr{
				op:   .begin_capture
				mode: .capture
			})
			for node in stmt.body {
				g.compile_stmt(node)
			}
			g.add(op(.end_capture))
			g.compile_expr(stmt.filter)
			g.add(op(.emit))
		}
		BlockStmt {
			g.compile_block(stmt)
		}
		ImportStmt {
			g.add(Instr{
				op:   .begin_capture
				mode: .capture
			})
			g.add(op(.push_with))
			g.compile_expr(stmt.expr)
			g.add_with_span(Instr{
				op:   .include
				flag: false
			}, stmt.span)
			g.add(op(.end_capture))
			g.add(op(.export_locals))
			g.add(op(.pop_frame))
			g.compile_assignment(stmt.name)
		}
		FromImportStmt {
			g.add(Instr{
				op:   .begin_capture
				mode: .discard
			})
			g.add(op(.push_with))
			g.compile_expr(stmt.expr)
			g.add_with_span(Instr{
				op:   .include
				flag: false
			}, stmt.span)
			for n in stmt.names {
				g.compile_expr(n.name)
			}
			g.add(op(.pop_frame))
			for i := stmt.names.len - 1; i >= 0; i-- {
				n := stmt.names[i]
				g.compile_assignment(n.alias or { n.name })
			}
			g.add(op(.end_capture))
		}
		ExtendsStmt {
			g.set_line_from_span(stmt.span)
			g.compile_expr(stmt.name)
			g.add_with_span(op(.load_blocks), stmt.span)
		}
		IncludeStmt {
			g.set_line_from_span(stmt.span)
			g.compile_expr(stmt.name)
			g.add_with_span(Instr{
				op:   .include
				flag: stmt.ignore_missing
			}, stmt.span)
		}
		MacroStmt {
			g.compile_macro(stmt)
		}
		CallBlockStmt {
			g.compile_call(stmt.call, stmt.macro_decl)
			g.add(op(.emit))
		}
		ContinueStmt {
			g.set_line_from_span(stmt.span)
			for i := g.pending_block.len - 1; i >= 0; i-- {
				if g.pending_block[i].kind == .loop {
					g.add(op_n(.jump, g.pending_block[i].iter_instr))
					break
				}
			}
		}
		BreakStmt {
			g.set_line_from_span(stmt.span)
			instr := g.add(op_n(.jump, 0))
			for i := g.pending_block.len - 1; i >= 0; i-- {
				if g.pending_block[i].kind == .loop {
					g.pending_block[i].jump_instrs << instr
					break
				}
			}
		}
		DoStmt {
			g.compile_call(stmt.call, none)
		}
	}
}

fn (mut g CodeGenerator) compile_block(block BlockStmt) {
	g.set_line_from_span(block.span)
	mut sub := g.new_subgenerator()
	for node in block.body {
		sub.compile_stmt(node)
	}
	sub.instructions.required_block = block.required
	instructions := g.finish_subgenerator(sub)
	if block.name !in g.blocks {
		g.block_order << block.name
	}
	g.blocks[block.name] = instructions
	g.add(op_name(.call_block, block.name))
}

fn (mut g CodeGenerator) compile_macro_expression(macro_decl MacroStmt) {
	g.set_line_from_span(macro_decl.span)
	instr := g.add(op_n(.jump, no_target))
	mut di := macro_decl.defaults.len - 1
	for i := macro_decl.args.len - 1; i >= 0; i-- {
		arg := macro_decl.args[i]
		if di >= 0 {
			default := macro_decl.defaults[di]
			di--
			g.add(op(.dup_top))
			g.add(op(.is_undefined))
			g.start_if()
			g.add(op(.discard_top))
			g.compile_expr(default)
			g.end_if()
		}
		g.compile_assignment(arg)
	}
	for node in macro_decl.body {
		g.compile_stmt(node)
	}
	g.add(op(.return_))
	mut undeclared := find_macro_closure(macro_decl)
	caller_reference := 'caller' in undeclared
	undeclared = undeclared.filter(it != 'caller')
	macro_instr := g.next_instruction()
	for name in undeclared {
		g.add(op_name(.enclose, name))
	}
	g.add(op(.get_closure))
	mut names := []Value{}
	for a in macro_decl.args {
		if a is VarExpr {
			names << from_str(a.id)
		}
	}
	g.add(op_value(from_seq(names)))
	mut flags := 0
	if caller_reference {
		flags |= macro_caller
	}
	g.add(Instr{
		op:   .build_macro
		name: macro_decl.name
		n:    instr + 1
		n2:   flags
	})
	g.instructions.instructions[instr].n = macro_instr
}

fn (mut g CodeGenerator) compile_macro(macro_decl MacroStmt) {
	g.compile_macro_expression(macro_decl)
	g.add(op_name(.store_local, macro_decl.name))
}

fn (mut g CodeGenerator) compile_if_stmt(if_cond IfCondStmt) {
	g.set_line_from_span(if_cond.span)
	g.push_span(if_cond.expr.span())
	g.compile_expr(if_cond.expr)
	g.start_if()
	g.pop_span()
	for node in if_cond.true_body {
		g.compile_stmt(node)
	}
	if if_cond.false_body.len > 0 {
		g.start_else()
		for node in if_cond.false_body {
			g.compile_stmt(node)
		}
	}
	g.end_if()
}

fn (mut g CodeGenerator) compile_emit_expr(emit EmitExprStmt) {
	expr := emit.expr
	if expr is CallExpr {
		g.set_line_from_span(expr.span)
		ct := expr.identify_call()
		if ct.kind == .function {
			if ct.name == 'super' && expr.args.len == 0 {
				g.add_with_span(op(.fast_super), expr.span)
				return
			} else if ct.name == 'loop' && expr.args.len == 1 {
				g.compile_call_args(expr.args[..1], 0, none)
				g.add_with_span(op(.fast_recurse), expr.span)
				return
			}
		} else if ct.kind == .block {
			g.add(op_name(.call_block, ct.name))
			return
		}
	}
	g.push_span(expr.span())
	g.compile_expr(expr)
	g.add(op(.emit))
	g.pop_span()
}

fn (mut g CodeGenerator) compile_for_loop(for_loop ForLoopStmt) {
	g.set_line_from_span(for_loop.span)
	if filter_expr := for_loop.filter_expr {
		g.add(op_value(from_u64(0)))
		g.push_span(filter_expr.span())
		g.compile_expr(for_loop.iter)
		g.start_for_loop(false, false)
		g.add(op(.dup_top))
		g.compile_assignment(for_loop.target)
		g.compile_expr(filter_expr)
		g.start_if()
		g.add(op(.swap))
		g.add(op_value(from_u64(1)))
		g.add(op(.add))
		g.start_else()
		g.add(op(.discard_top))
		g.end_if()
		g.pop_span()
		g.end_for_loop(false)
		g.add(Instr{
			op:        .build_list
			has_count: false
		})
		g.start_for_loop(true, for_loop.recursive)
	} else {
		g.push_span(for_loop.iter.span())
		g.compile_expr(for_loop.iter)
		g.start_for_loop(true, for_loop.recursive)
		g.pop_span()
	}
	g.compile_assignment(for_loop.target)
	for node in for_loop.body {
		g.compile_stmt(node)
	}
	g.end_for_loop(for_loop.else_body.len > 0)
	if for_loop.else_body.len > 0 {
		g.start_if()
		for node in for_loop.else_body {
			g.compile_stmt(node)
		}
		g.end_if()
	}
}

fn (mut g CodeGenerator) compile_assignment(expr Expr) {
	match expr {
		VarExpr {
			g.add(op_name(.store_local, expr.id))
		}
		ListExpr {
			g.push_span(expr.span)
			g.add(op_n(.unpack_list, expr.items.len))
			for item in expr.items {
				g.compile_assignment(item)
			}
			g.pop_span()
		}
		GetAttrExpr {
			g.push_span(expr.span)
			g.compile_expr(expr.expr)
			g.add(op_name(.set_attr, expr.name))
		}
		else {
			panic('unreachable')
		}
	}
}

fn (mut g CodeGenerator) compile_expr(expr Expr) {
	if v := expr.as_const() {
		g.set_line_from_span(expr.span())
		g.add(op_value(v))
		return
	}
	match expr {
		VarExpr {
			g.set_line_from_span(expr.span)
			g.add(op_name(.lookup, expr.id))
		}
		ConstExpr {
			panic('unreachable')
		}
		SliceExpr {
			g.push_span(expr.span)
			g.compile_expr(expr.expr)
			for part in [expr.start, expr.stop, expr.step] {
				if p := part {
					g.compile_expr(p)
				} else {
					g.add(op_value(none_value))
				}
			}
			g.add(op(.slice))
			g.pop_span()
		}
		UnaryOpExpr {
			g.set_line_from_span(expr.span)
			match expr.op {
				.not {
					g.compile_expr(expr.expr)
					g.add(op(.not))
				}
				.neg {
					inner := expr.expr
					if inner is ConstExpr {
						if negated := op_neg(inner.value) {
							g.add(op_value(negated))
							return
						}
					}
					g.compile_expr(expr.expr)
					g.add_with_span(op(.neg), expr.span)
				}
			}
		}
		BinOpExpr {
			g.compile_bin_op(expr)
		}
		CompareExpr {
			g.compile_compare(expr)
		}
		IfExpr {
			g.set_line_from_span(expr.span)
			g.compile_expr(expr.test_expr)
			g.start_if()
			g.compile_expr(expr.true_expr)
			g.start_else()
			if f := expr.false_expr {
				g.compile_expr(f)
			} else {
				g.add(op_value(silent_undefined))
			}
			g.end_if()
		}
		FilterExpr {
			g.push_span(expr.span)
			if e := expr.expr {
				g.compile_expr(e)
			}
			count, known := g.compile_call_args(expr.args, 1, none)
			local_id := get_local_id(mut g.filter_local_ids, expr.name)
			g.add(Instr{
				op:        .apply_filter
				name:      expr.name
				n:         count
				has_count: known
				n2:        local_id
			})
			g.pop_span()
		}
		TestExpr {
			g.push_span(expr.span)
			g.compile_expr(expr.expr)
			count, known := g.compile_call_args(expr.args, 1, none)
			local_id := get_local_id(mut g.test_local_ids, expr.name)
			g.add(Instr{
				op:        .perform_test
				name:      expr.name
				n:         count
				has_count: known
				n2:        local_id
			})
			g.pop_span()
		}
		GetAttrExpr {
			g.push_span(expr.span)
			g.compile_expr(expr.expr)
			g.add(op_name(.get_attr, expr.name))
			g.pop_span()
		}
		GetItemExpr {
			g.push_span(expr.span)
			g.compile_expr(expr.expr)
			g.compile_expr(expr.subscript_expr)
			g.add(op(.get_item))
			g.pop_span()
		}
		CallExpr {
			g.compile_call(expr, none)
		}
		ListExpr {
			g.set_line_from_span(expr.span)
			for item in expr.items {
				g.compile_expr(item)
			}
			g.add(op_n(.build_list, expr.items.len))
		}
		MapExpr {
			g.set_line_from_span(expr.span)
			for i, k in expr.keys {
				g.compile_expr(k)
				g.compile_expr(expr.values[i])
			}
			g.add(op_n(.build_map, expr.keys.len))
		}
	}
}

fn (mut g CodeGenerator) compile_call(c CallExpr, caller ?MacroStmt) {
	g.push_span(c.span)
	ct := c.identify_call()
	match ct.kind {
		.function {
			count, known := g.compile_call_args(c.args, 0, caller)
			g.add(Instr{
				op:        .call_function
				name:      ct.name
				n:         count
				has_count: known
			})
		}
		.block {
			g.add(Instr{
				op:   .begin_capture
				mode: .capture
			})
			g.add(op_name(.call_block, ct.name))
			g.add(op(.end_capture))
		}
		.method {
			g.compile_expr(ct.expr)
			count, known := g.compile_call_args(c.args, 1, caller)
			g.add(Instr{
				op:        .call_method
				name:      ct.name
				n:         count
				has_count: known
			})
		}
		.object {
			g.compile_expr(ct.expr)
			count, known := g.compile_call_args(c.args, 1, caller)
			g.add(Instr{
				op:        .call_object
				n:         count
				has_count: known
			})
		}
	}
	g.pop_span()
}

// compile_call_args compiles a call's arguments and returns how many it
// pushed, and false when they are unpacked from lists at run time.
fn (mut g CodeGenerator) compile_call_args(args []CallArg, extra_args int, caller ?MacroStmt) (int, bool) {
	mut pending_args := extra_args
	mut num_args_batches := 0
	mut has_kwargs := caller != none
	mut static_kwargs := caller == none
	for arg in args {
		match arg.kind {
			.pos {
				g.compile_expr(arg.expr)
				pending_args++
			}
			.pos_splat {
				if pending_args > 0 {
					g.add(op_n(.build_list, pending_args))
					pending_args = 0
					num_args_batches++
				}
				g.compile_expr(arg.expr)
				num_args_batches++
			}
			.kwarg {
				if arg.expr !is ConstExpr {
					static_kwargs = false
				}
				has_kwargs = true
			}
			.kwarg_splat {
				static_kwargs = false
				has_kwargs = true
			}
		}
	}
	if has_kwargs {
		mut pending_kwargs := 0
		mut num_kwargs_batches := 0
		mut collected := new_value_map()
		for arg in args {
			match arg.kind {
				.kwarg {
					if static_kwargs {
						value := arg.expr
						if value is ConstExpr {
							collected.insert(from_str(arg.name), value.value)
						}
					} else {
						g.add(op_value(from_str(arg.name)))
						g.compile_expr(arg.expr)
						pending_kwargs++
					}
				}
				.kwarg_splat {
					if pending_kwargs > 0 {
						g.add(op_n(.build_kwargs, pending_kwargs))
						num_kwargs_batches++
						pending_kwargs = 0
					}
					g.compile_expr(arg.expr)
					num_kwargs_batches++
				}
				else {}
			}
		}
		if collected.len() > 0 {
			g.add(op_value(kwargs_value(collected)))
		} else {
			if c := caller {
				g.add(op_value(from_str('caller')))
				g.compile_macro_expression(c)
				pending_kwargs++
			}
			if num_kwargs_batches > 0 {
				if pending_kwargs > 0 {
					g.add(op_n(.build_kwargs, pending_kwargs))
					num_kwargs_batches++
				}
				g.add(op_n(.merge_kwargs, num_kwargs_batches))
			} else {
				g.add(op_n(.build_kwargs, pending_kwargs))
			}
		}
		pending_args++
	}
	if num_args_batches > 0 {
		if pending_args > 0 {
			g.add(op_n(.build_list, pending_args))
			num_args_batches++
		}
		g.add(op_n(.unpack_lists, num_args_batches))
		return 0, false
	}
	return pending_args, true
}

fn (mut g CodeGenerator) compile_compare(c CompareExpr) {
	g.push_span(c.span)
	g.compile_expr(c.expr)
	mut cleanup_jumps := []int{}
	for idx, o in c.ops {
		g.compile_expr(o.expr)
		if idx + 1 == c.ops.len {
			g.emit_compare(o.op)
		} else {
			g.add(Instr{
				op:  .compare_and_preserve
				cmp: o.op
			})
			cleanup_jumps << g.add(op_n(.jump_if_false_or_pop, no_target))
		}
	}
	if cleanup_jumps.len > 0 {
		jump_end := g.add(op_n(.jump, no_target))
		cleanup_start := g.next_instruction()
		g.add(op(.swap))
		g.add(op(.discard_top))
		end := g.next_instruction()
		for instr in cleanup_jumps {
			g.instructions.instructions[instr].n = cleanup_start
		}
		g.instructions.instructions[jump_end].n = end
	}
	g.pop_span()
}

fn (mut g CodeGenerator) emit_compare(o CompareOpKind) {
	g.add(op(match o {
		.eq { Op.eq }
		.ne { Op.ne }
		.lt { Op.lt }
		.lte { Op.lte }
		.gt { Op.gt }
		.gte { Op.gte }
		.in_, .not_in { Op.in_ }
	}))
	if o == .not_in {
		g.add(op(.not))
	}
}

fn (mut g CodeGenerator) compile_bin_op(c BinOpExpr) {
	g.push_span(c.span)
	instr := match c.op {
		.eq {
			Op.eq
		}
		.ne {
			Op.ne
		}
		.lt {
			Op.lt
		}
		.lte {
			Op.lte
		}
		.gt {
			Op.gt
		}
		.gte {
			Op.gte
		}
		.sc_and, .sc_or {
			g.start_sc_bool()
			g.compile_expr(c.left)
			g.sc_bool(c.op == .sc_and)
			g.compile_expr(c.right)
			g.end_sc_bool()
			g.pop_span()
			return
		}
		.add {
			Op.add
		}
		.sub {
			Op.sub
		}
		.mul {
			Op.mul
		}
		.div {
			Op.div
		}
		.floor_div {
			Op.int_div
		}
		.rem {
			Op.rem
		}
		.pow {
			Op.pow
		}
		.concat {
			Op.string_concat
		}
		.in_ {
			Op.in_
		}
	}
	g.compile_expr(c.left)
	g.compile_expr(c.right)
	g.add(op(instr))
	g.pop_span()
}

fn (g &CodeGenerator) buffer_size_hint() int {
	mut n := 1
	for n < g.raw_template_bytes * 2 {
		n *= 2
	}
	return n
}

fn (mut g CodeGenerator) finish() (&Instructions, map[string]&Instructions) {
	if g.pending_block.len != 0 {
		panic('codegen: pending blocks left')
	}
	return g.instructions, g.blocks
}
