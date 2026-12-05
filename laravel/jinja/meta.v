module jinja

// Finding the variables a template or macro uses before it assigns them,
// as MiniJinja's compiler::meta.

struct AssignmentTracker {
mut:
	out          map[string]bool
	out_order    []string
	nested_out   ?map[string]bool
	nested_order []string
	assigned     []map[string]bool
}

fn (t &AssignmentTracker) is_assigned(name string) bool {
	for a in t.assigned {
		if name in a {
			return true
		}
	}
	return false
}

fn (mut t AssignmentTracker) assign(name string) {
	t.assigned[t.assigned.len - 1][name] = true
}

fn (mut t AssignmentTracker) assign_nested(name string) {
	if mut nested := t.nested_out {
		if name !in nested {
			nested[name] = true
			t.nested_out = nested
			t.nested_order << name
		}
	}
}

fn (mut t AssignmentTracker) push() {
	t.assigned << map[string]bool{}
}

fn (mut t AssignmentTracker) pop() {
	t.assigned.pop()
}

fn (mut t AssignmentTracker) mark_out(name string) {
	if name !in t.out {
		t.out[name] = true
		t.out_order << name
	}
}

// find_macro_closure lists the variables a macro reads from around it.
fn find_macro_closure(m MacroStmt) []string {
	mut state := AssignmentTracker{
		assigned: [map[string]bool{}]
	}
	tracker_visit_macro(m, mut state, false)
	return state.out_order
}

// find_undeclared lists the variables a template reads that it doesn't
// assign, or with track_nested their attribute paths, such as user.name.
pub fn find_undeclared(t Stmt, track_nested bool) []string {
	mut state := AssignmentTracker{
		assigned:   [map[string]bool{}]
		nested_out: if track_nested { ?map[string]bool(map[string]bool{}) } else { none }
	}
	track_walk(t, mut state)
	if _ := state.nested_out {
		return state.nested_order
	}
	return state.out_order
}

fn tracker_visit_expr_opt(expr ?Expr, mut state AssignmentTracker) {
	if e := expr {
		tracker_visit_expr(e, mut state)
	}
}

fn tracker_visit_boxed_opt(expr ?&Expr, mut state AssignmentTracker) {
	if e := expr {
		tracker_visit_expr(*e, mut state)
	}
}

fn tracker_visit_macro(m MacroStmt, mut state AssignmentTracker, declare_caller bool) {
	if declare_caller {
		state.assign('caller')
	}
	for arg in m.args {
		track_assign(arg, mut state)
	}
	for d in m.defaults {
		tracker_visit_expr(d, mut state)
	}
	for node in m.body {
		track_walk(node, mut state)
	}
}

fn tracker_visit_callarg(arg CallArg, mut state AssignmentTracker) {
	tracker_visit_expr(arg.expr, mut state)
}

fn tracker_visit_expr(expr Expr, mut state AssignmentTracker) {
	match expr {
		VarExpr {
			if !state.is_assigned(expr.id) {
				state.mark_out(expr.id)
				if state.nested_out == none {
					state.assign(expr.id)
				} else {
					state.assign_nested(expr.id)
				}
			}
		}
		ConstExpr {}
		UnaryOpExpr {
			tracker_visit_expr(expr.expr, mut state)
		}
		BinOpExpr {
			tracker_visit_expr(expr.left, mut state)
			tracker_visit_expr(expr.right, mut state)
		}
		CompareExpr {
			tracker_visit_expr(expr.expr, mut state)
			for op in expr.ops {
				tracker_visit_expr(op.expr, mut state)
			}
		}
		IfExpr {
			tracker_visit_expr(expr.test_expr, mut state)
			tracker_visit_expr(expr.true_expr, mut state)
			tracker_visit_boxed_opt(expr.false_expr, mut state)
		}
		FilterExpr {
			tracker_visit_boxed_opt(expr.expr, mut state)
			for a in expr.args {
				tracker_visit_callarg(a, mut state)
			}
		}
		TestExpr {
			tracker_visit_expr(expr.expr, mut state)
			for a in expr.args {
				tracker_visit_callarg(a, mut state)
			}
		}
		GetAttrExpr {
			if state.nested_out != none {
				mut attrs := [expr.name]
				mut ptr := expr.expr
				for {
					if ptr is VarExpr {
						if !state.is_assigned(ptr.id) {
							mut rv := ptr.id
							for attr in attrs.reverse() {
								rv += '.${attr}'
							}
							state.assign_nested(rv)
							return
						}
						break
					} else if ptr is GetAttrExpr {
						attrs << ptr.name
						ptr = ptr.expr
						continue
					}
					break
				}
			}
			tracker_visit_expr(expr.expr, mut state)
		}
		GetItemExpr {
			tracker_visit_expr(expr.expr, mut state)
			tracker_visit_expr(expr.subscript_expr, mut state)
		}
		SliceExpr {
			tracker_visit_boxed_opt(expr.start, mut state)
			tracker_visit_boxed_opt(expr.stop, mut state)
			tracker_visit_boxed_opt(expr.step, mut state)
		}
		CallExpr {
			tracker_visit_expr(expr.expr, mut state)
			for a in expr.args {
				tracker_visit_callarg(a, mut state)
			}
		}
		ListExpr {
			for item in expr.items {
				tracker_visit_expr(item, mut state)
			}
		}
		MapExpr {
			for i, k in expr.keys {
				tracker_visit_expr(k, mut state)
				tracker_visit_expr(expr.values[i], mut state)
			}
		}
	}
}

fn track_assign(expr Expr, mut state AssignmentTracker) {
	if expr is VarExpr {
		state.assign(expr.id)
	} else if expr is ListExpr {
		for item in expr.items {
			track_assign(item, mut state)
		}
	}
}

fn track_walk(node Stmt, mut state AssignmentTracker) {
	match node {
		TemplateStmt {
			state.assign('self')
			for x in node.children {
				track_walk(x, mut state)
			}
		}
		EmitExprStmt {
			tracker_visit_expr(node.expr, mut state)
		}
		EmitRawStmt {}
		ForLoopStmt {
			state.push()
			state.assign('loop')
			tracker_visit_expr(node.iter, mut state)
			track_assign(node.target, mut state)
			tracker_visit_expr_opt(node.filter_expr, mut state)
			for x in node.body {
				track_walk(x, mut state)
			}
			state.pop()
			state.push()
			for x in node.else_body {
				track_walk(x, mut state)
			}
			state.pop()
		}
		IfCondStmt {
			tracker_visit_expr(node.expr, mut state)
			state.push()
			for x in node.true_body {
				track_walk(x, mut state)
			}
			state.pop()
			state.push()
			for x in node.false_body {
				track_walk(x, mut state)
			}
			state.pop()
		}
		WithBlockStmt {
			state.push()
			for a in node.assignments {
				track_assign(a.target, mut state)
				tracker_visit_expr(a.expr, mut state)
			}
			for x in node.body {
				track_walk(x, mut state)
			}
			state.pop()
		}
		SetStmt {
			track_assign(node.target, mut state)
			tracker_visit_expr(node.expr, mut state)
		}
		AutoEscapeStmt {
			state.push()
			for x in node.body {
				track_walk(x, mut state)
			}
			state.pop()
		}
		FilterBlockStmt {
			state.push()
			for x in node.body {
				track_walk(x, mut state)
			}
			state.pop()
		}
		SetBlockStmt {
			track_assign(node.target, mut state)
			state.push()
			for x in node.body {
				track_walk(x, mut state)
			}
			state.pop()
		}
		BlockStmt {
			state.push()
			state.assign('super')
			for x in node.body {
				track_walk(x, mut state)
			}
			state.pop()
		}
		ExtendsStmt, IncludeStmt {}
		ImportStmt {
			track_assign(node.name, mut state)
		}
		FromImportStmt {
			for n in node.names {
				track_assign(n.alias or { n.name }, mut state)
			}
		}
		MacroStmt {
			state.assign(node.name)
			state.push()
			tracker_visit_macro(node, mut state, true)
			state.pop()
		}
		CallBlockStmt {
			tracker_visit_expr(node.call.expr, mut state)
			for a in node.call.args {
				tracker_visit_callarg(a, mut state)
			}
			state.push()
			tracker_visit_macro(node.macro_decl, mut state, true)
			state.pop()
		}
		ContinueStmt, BreakStmt {}
		DoStmt {
			tracker_visit_expr(node.call.expr, mut state)
			for a in node.call.args {
				tracker_visit_callarg(a, mut state)
			}
		}
	}
}
