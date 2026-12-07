module jinja

// Instructions printed as MiniJinja prints its own (its internal_debug
// feature), as its compiler snapshots show them.

fn dbg_count(i Instr) string {
	return if i.has_count { 'Some(${i.n})' } else { 'None' }
}

// debug is the instruction as Rust's derived Debug of MiniJinja's
// Instruction prints it.
pub fn (i Instr) debug() string {
	name := debug_str(i.name)
	return match i.op {
		.emit_raw { 'EmitRaw(${name})' }
		.store_local { 'StoreLocal(${name})' }
		.lookup { 'Lookup(${name})' }
		.get_attr { 'GetAttr(${name})' }
		.set_attr { 'SetAttr(${name})' }
		.get_item { 'GetItem' }
		.slice { 'Slice' }
		.load_const { 'LoadConst(${i.value.debug()})' }
		.build_map { 'BuildMap(${i.n})' }
		.build_kwargs { 'BuildKwargs(${i.n})' }
		.merge_kwargs { 'MergeKwargs(${i.n})' }
		.build_list { 'BuildList(${dbg_count(i)})' }
		.unpack_list { 'UnpackList(${i.n})' }
		.unpack_lists { 'UnpackLists(${i.n})' }
		.add { 'Add' }
		.sub { 'Sub' }
		.mul { 'Mul' }
		.div { 'Div' }
		.int_div { 'IntDiv' }
		.rem { 'Rem' }
		.pow { 'Pow' }
		.neg { 'Neg' }
		.eq { 'Eq' }
		.ne { 'Ne' }
		.gt { 'Gt' }
		.gte { 'Gte' }
		.lt { 'Lt' }
		.lte { 'Lte' }
		.not { 'Not' }
		.string_concat { 'StringConcat' }
		.in_ { 'In' }
		.compare_and_preserve { 'CompareAndPreserve(${dbg_compare(i.cmp)})' }
		.apply_filter { 'ApplyFilter(${name}, ${dbg_count(i)}, ${i.n2})' }
		.perform_test { 'PerformTest(${name}, ${dbg_count(i)}, ${i.n2})' }
		.emit { 'Emit' }
		.push_loop { 'PushLoop(${i.n})' }
		.push_with { 'PushWith' }
		.iterate { 'Iterate(${i.n})' }
		.push_did_not_iterate { 'PushDidNotIterate' }
		.pop_frame { 'PopFrame' }
		.pop_loop_frame { 'PopLoopFrame' }
		.jump { 'Jump(${i.n})' }
		.jump_if_false { 'JumpIfFalse(${i.n})' }
		.jump_if_false_or_pop { 'JumpIfFalseOrPop(${i.n})' }
		.jump_if_true_or_pop { 'JumpIfTrueOrPop(${i.n})' }
		.push_auto_escape { 'PushAutoEscape' }
		.pop_auto_escape { 'PopAutoEscape' }
		.begin_capture { 'BeginCapture(${if i.mode == .capture { 'Capture' } else { 'Discard' }})' }
		.end_capture { 'EndCapture' }
		.call_function { 'CallFunction(${name}, ${dbg_count(i)})' }
		.call_method { 'CallMethod(${name}, ${dbg_count(i)})' }
		.call_object { 'CallObject(${dbg_count(i)})' }
		.dup_top { 'DupTop' }
		.discard_top { 'DiscardTop' }
		.fast_super { 'FastSuper' }
		.fast_recurse { 'FastRecurse' }
		.swap { 'Swap' }
		.call_block { 'CallBlock(${name})' }
		.load_blocks { 'LoadBlocks' }
		.include { 'Include(${i.flag})' }
		.export_locals { 'ExportLocals' }
		.build_macro { 'BuildMacro(${name}, ${i.n}, ${i.n2})' }
		.return_ { 'Return' }
		.is_undefined { 'IsUndefined' }
		.enclose { 'Enclose(${name})' }
		.get_closure { 'GetClosure' }
	}
}

// debug lists the instructions as MiniJinja's Debug of Instructions does:
// each with its index, and its line where the line changes.
pub fn (ins &Instructions) debug() string {
	mut items := []string{}
	mut last_line := ?int(none)
	for idx, instr in ins.instructions {
		line := ins.get_line(idx)
		mut item := '${idx:05} | ${instr.debug()}'
		if l := line {
			changed := if last := last_line { last != l } else { true }
			if changed {
				item += '  [line ${l}]'
			}
		}
		last_line = line
		items << item
	}
	return dbg_list(items)
}

// debug_compiled is what CodeGenerator::finish returns as MiniJinja's
// compiler snapshots print it: the instructions and the blocks by name.
fn debug_compiled(ins &Instructions, blocks map[string]&Instructions) string {
	mut names := blocks.keys()
	names.sort()
	block_items := names.map('${debug_str(it)}: ${blocks[it] or { &Instructions{} }.debug()}')
	blocks_text := if block_items.len == 0 {
		'{}'
	} else {
		dbg_tuple('', '{', '}', block_items)
	}
	return dbg_tuple('', '(', ')', [ins.debug(), blocks_text])
}
