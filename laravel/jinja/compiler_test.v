// MiniJinja's compiler tests (tests/test_compiler.rs) and snapshots.
module jinja

import os

fn compiler_snapshot(name string) string {
	text := os.read_file(os.join_path(@DIR, 'testdata', 'snapshots', 'test_compiler__${name}.snap')) or {
		panic(err)
	}
	return text.split_nth('\n---\n', 2)[1].trim_right('\n')
}

fn finished(mut c CodeGenerator) string {
	ins, blocks := c.finish()
	return debug_compiled(ins, blocks)
}

fn test_for_loop() {
	mut c := new_code_generator('<unknown>', '')
	c.add(op_name(.lookup, 'items'))
	c.start_for_loop(true, false)
	c.add(op(.emit))
	c.end_for_loop(false)
	c.add(op_name(.emit_raw, '!'))
	assert finished(mut c) == compiler_snapshot('for_loop')
}

fn test_if_branches() {
	mut c := new_code_generator('<unknown>', '')
	c.add(op_name(.lookup, 'false'))
	c.start_if()
	c.add(op_name(.emit_raw, 'nope1'))
	c.start_else()
	c.add(op_name(.lookup, 'nil'))
	c.start_if()
	c.add(op_name(.emit_raw, 'nope1'))
	c.start_else()
	c.add(op_name(.emit_raw, 'yes'))
	c.end_if()
	c.end_if()
	assert finished(mut c) == compiler_snapshot('if_branches')
}

fn test_bool_ops() {
	mut c := new_code_generator('<unknown>', '')
	c.start_sc_bool()
	c.add(op_name(.lookup, 'first'))
	c.sc_bool(true)
	c.add(op_name(.lookup, 'second'))
	c.sc_bool(false)
	c.add(op_name(.lookup, 'third'))
	c.end_sc_bool()
	assert finished(mut c) == compiler_snapshot('bool_ops')
}

fn test_const() {
	mut c := new_code_generator('<unknown>', '')
	c.add(op_value(from_str('a')))
	c.add(op_value(from_i64(42)))
	c.add(op(.string_concat))
	assert finished(mut c) == compiler_snapshot('const')
}

fn test_referenced_names_empty_bug() {
	mut c := new_code_generator('<unknown>', '')
	ins, _ := c.finish()
	assert ins.get_referenced_names(0).len == 0
}

fn konst(v Value) Expr {
	return ConstExpr{
		value: v
	}
}

fn test_const_folding() {
	assert konst(from_i64(42)).as_const()? == from_i64(42)
	list := Expr(ListExpr{
		items: [konst(from_i64(1)), konst(from_i64(2))]
	})
	assert list.as_const()? == from_seq([from_i64(1), from_i64(2)])
	m := Expr(MapExpr{
		keys:   [konst(from_str('a'))]
		values: [konst(from_i64(1))]
	})
	mut expected := new_value_map()
	expected.insert(from_str('a'), from_i64(1))
	assert values_equal(m.as_const()?, from_map(expected))
	add := Expr(BinOpExpr{
		op:    .add
		left:  bx(konst(from_i64(1)))
		right: bx(konst(from_i64(2)))
	})
	assert add.as_const()? == from_i64(3)
	not := Expr(UnaryOpExpr{
		op:   .not
		expr: bx(konst(from_bool(false)))
	})
	assert not.as_const()? == from_bool(true)
	with_var := Expr(ListExpr{
		items: [konst(from_i64(1)), Expr(VarExpr{
			id: 'foo'
		})]
	})
	assert with_var.as_const() == none
	binop_var := Expr(BinOpExpr{
		op:    .add
		left:  bx(konst(from_i64(1)))
		right: bx(VarExpr{
			id: 'foo'
		})
	})
	assert binop_var.as_const() == none
}
