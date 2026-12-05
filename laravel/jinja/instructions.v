module jinja

// The bytecode, as MiniJinja's compiler::instructions.

const loop_flag_with_loop_var = 1
const loop_flag_recursive = 2
const macro_caller = 2
const max_locals = 50
const no_target = -1

pub enum Op {
	emit_raw
	store_local
	lookup
	get_attr
	set_attr
	get_item
	slice
	load_const
	build_map
	build_kwargs
	merge_kwargs
	build_list
	unpack_list
	unpack_lists
	add
	sub
	mul
	div
	int_div
	rem
	pow
	neg
	eq
	ne
	gt
	gte
	lt
	lte
	not
	string_concat
	in_
	compare_and_preserve
	apply_filter
	perform_test
	emit
	push_loop
	push_with
	iterate
	push_did_not_iterate
	pop_frame
	pop_loop_frame
	jump
	jump_if_false
	jump_if_false_or_pop
	jump_if_true_or_pop
	push_auto_escape
	pop_auto_escape
	begin_capture
	end_capture
	call_function
	call_method
	call_object
	dup_top
	discard_top
	fast_super
	fast_recurse
	swap
	call_block
	load_blocks
	include
	export_locals
	build_macro
	return_
	is_undefined
	enclose
	get_closure
}

pub enum CaptureMode {
	capture
	discard
}

// Instr is one instruction: its name argument (a variable, attribute,
// filter, test, function, method or block), a number (a count, a jump
// target, flags), a second number (a local id, a macro's flags), a value,
// and whether the count is known.
pub struct Instr {
pub mut:
	op        Op
	name      string
	n         int
	n2        int
	value     Value
	mode      CaptureMode
	has_count bool = true
	cmp       CompareOpKind
	flag      bool
}

struct LineInfo {
	first_instruction int
	line              int
}

struct SpanInfo {
	first_instruction int
	span              Span
}

// Instructions is a compiled template or block.
@[heap]
pub struct Instructions {
pub mut:
	instructions   []Instr
	line_infos     []LineInfo
	span_infos     []SpanInfo
	name           string
	source         string
	required_block bool
}

fn new_instructions(name string, source string) &Instructions {
	return &Instructions{
		name:   name
		source: source
	}
}

const empty_instructions = &Instructions{
	name: '<unknown>'
}

fn (mut i Instructions) add(instr Instr) int {
	rv := i.instructions.len
	i.instructions << instr
	return rv
}

fn (mut i Instructions) add_line_record(instr int, line int) {
	if i.line_infos.len > 0 && i.line_infos.last().line == line {
		return
	}
	i.line_infos << LineInfo{instr, line}
}

fn (mut i Instructions) add_with_line(instr Instr, line int) int {
	rv := i.add(instr)
	i.add_line_record(rv, line)
	if i.span_infos.len > 0 && i.span_infos.last().span != Span{} {
		i.span_infos << SpanInfo{rv, Span{}}
	}
	return rv
}

fn (mut i Instructions) add_with_span(instr Instr, span Span) int {
	rv := i.add(instr)
	if !(i.span_infos.len > 0 && i.span_infos.last().span == span) {
		i.span_infos << SpanInfo{rv, span}
	}
	i.add_line_record(rv, span.start_line)
	return rv
}

fn (i &Instructions) get_line(idx int) ?int {
	mut found := -1
	for j, info in i.line_infos {
		if info.first_instruction <= idx {
			found = j
		} else {
			break
		}
	}
	if found < 0 {
		return none
	}
	return i.line_infos[found].line
}

fn (i &Instructions) get_span(idx int) ?Span {
	mut found := -1
	for j, info in i.span_infos {
		if info.first_instruction <= idx {
			found = j
		} else {
			break
		}
	}
	if found < 0 {
		return none
	}
	span := i.span_infos[found].span
	if span == Span{} {
		return none
	}
	return span
}

// get_referenced_names lists the variables the instructions up to idx
// referred to, the nearest first, for error reports.
fn (i &Instructions) get_referenced_names(idx int) []string {
	mut rv := []string{}
	if i.instructions.len == 0 {
		return rv
	}
	last := if idx < i.instructions.len - 1 { idx } else { i.instructions.len - 1 }
	for j := last; j >= 0; j-- {
		instr := i.instructions[j]
		mut name := ''
		match instr.op {
			.lookup, .store_local, .call_function {
				name = instr.name
			}
			.push_loop {
				if instr.n & loop_flag_with_loop_var != 0 {
					name = 'loop'
				} else {
					break
				}
			}
			.push_with {
				break
			}
			else {
				continue
			}
		}
		if name !in rv {
			rv << name
		}
	}
	return rv
}
