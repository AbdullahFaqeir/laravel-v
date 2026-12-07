module jinja

// The AST printed as MiniJinja prints its own with `{:#?}` (its
// internal_debug feature): Rust's pretty Debug, each node followed by its
// span, as its parser snapshots show it.

fn dbg_indent(s string) string {
	return s.split('\n').map(if it == '' { it } else { '    ' + it }).join('\n')
}

// dbg_struct is a struct as Rust's debug_struct prints it.
fn dbg_struct(name string, fields [][]string) string {
	if fields.len == 0 {
		return name
	}
	mut out := name + ' {\n'
	for f in fields {
		out += dbg_indent('${f[0]}: ${f[1]}') + ',\n'
	}
	return out + '}'
}

// dbg_tuple is a tuple variant, a tuple or a list.
fn dbg_tuple(name string, open string, close string, items []string) string {
	if items.len == 0 {
		return name + open + close
	}
	mut out := name + open + '\n'
	for item in items {
		out += dbg_indent(item) + ',\n'
	}
	return out + close
}

fn dbg_list(items []string) string {
	return dbg_tuple('', '[', ']', items)
}

fn dbg_span(s Span) string {
	return ' @ ${s.start_line}:${s.start_col}-${s.end_line}:${s.end_col}'
}

fn dbg_option(s ?string) string {
	v := s or { return 'None' }
	return dbg_tuple('Some', '(', ')', [v])
}

fn dbg_stmts(stmts []Stmt) string {
	return dbg_list(stmts.map(dbg_stmt(it)))
}

fn dbg_exprs(exprs []Expr) string {
	return dbg_list(exprs.map(dbg_expr(it)))
}

fn dbg_opt_expr(e ?Expr) string {
	v := e or { return 'None' }
	return dbg_option(dbg_expr(v))
}

fn dbg_opt_ref(e ?&Expr) string {
	v := e or { return 'None' }
	return dbg_option(dbg_expr(*v))
}

fn dbg_args(args []CallArg) string {
	return dbg_list(args.map(dbg_arg(it)))
}

fn dbg_arg(a CallArg) string {
	return match a.kind {
		.pos { dbg_tuple('Pos', '(', ')', [dbg_expr(a.expr)]) }
		.kwarg { dbg_tuple('Kwarg', '(', ')', [debug_str(a.name), dbg_expr(a.expr)]) }
		.pos_splat { dbg_tuple('PosSplat', '(', ')', [dbg_expr(a.expr)]) }
		.kwarg_splat { dbg_tuple('KwargSplat', '(', ')', [dbg_expr(a.expr)]) }
	}
}

fn dbg_call(c CallExpr) string {
	return dbg_struct('Call', [['expr', dbg_expr(*c.expr)], ['args', dbg_args(c.args)]]) +
		dbg_span(c.span)
}

fn dbg_macro(m MacroStmt) string {
	return dbg_struct('Macro', [['name', debug_str(m.name)],
		['args', dbg_exprs(m.args)], ['defaults', dbg_exprs(m.defaults)],
		['body', dbg_stmts(m.body)]]) + dbg_span(m.span)
}

fn dbg_bool(b bool) string {
	return if b { 'true' } else { 'false' }
}

// dbg_stmt is a statement as MiniJinja's Debug prints it.
pub fn dbg_stmt(s Stmt) string {
	return match s {
		TemplateStmt {
			dbg_struct('Template', [['children', dbg_stmts(s.children)]]) + dbg_span(s.span)
		}
		EmitExprStmt {
			dbg_struct('EmitExpr', [['expr', dbg_expr(s.expr)]]) + dbg_span(s.span)
		}
		EmitRawStmt {
			dbg_struct('EmitRaw', [['raw', debug_str(s.raw)]]) + dbg_span(s.span)
		}
		ForLoopStmt {
			dbg_struct('ForLoop', [['target', dbg_expr(s.target)],
				['iter', dbg_expr(s.iter)], ['filter_expr', dbg_opt_expr(s.filter_expr)],
				['recursive', dbg_bool(s.recursive)], ['body', dbg_stmts(s.body)],
				['else_body', dbg_stmts(s.else_body)]]) + dbg_span(s.span)
		}
		IfCondStmt {
			dbg_struct('IfCond', [['expr', dbg_expr(s.expr)],
				['true_body', dbg_stmts(s.true_body)], ['false_body', dbg_stmts(s.false_body)]]) +
				dbg_span(s.span)
		}
		WithBlockStmt {
			assignments := s.assignments.map(dbg_tuple('', '(', ')', [
				dbg_expr(it.target),
				dbg_expr(it.expr),
			]))
			dbg_struct('WithBlock', [['assignments', dbg_list(assignments)],
				['body', dbg_stmts(s.body)]]) + dbg_span(s.span)
		}
		SetStmt {
			dbg_struct('Set', [['target', dbg_expr(s.target)], ['expr', dbg_expr(s.expr)]]) +
				dbg_span(s.span)
		}
		SetBlockStmt {
			dbg_struct('SetBlock', [['target', dbg_expr(s.target)],
				['filter', dbg_opt_expr(s.filter)], ['body', dbg_stmts(s.body)]]) +
				dbg_span(s.span)
		}
		AutoEscapeStmt {
			dbg_struct('AutoEscape', [['enabled', dbg_expr(s.enabled)],
				['body', dbg_stmts(s.body)]]) + dbg_span(s.span)
		}
		FilterBlockStmt {
			dbg_struct('FilterBlock', [['filter', dbg_expr(s.filter)],
				['body', dbg_stmts(s.body)]]) + dbg_span(s.span)
		}
		BlockStmt {
			dbg_struct('Block', [['name', debug_str(s.name)],
				['required', dbg_bool(s.required)], ['body', dbg_stmts(s.body)]]) +
				dbg_span(s.span)
		}
		ExtendsStmt {
			dbg_struct('Extends', [['name', dbg_expr(s.name)]]) + dbg_span(s.span)
		}
		IncludeStmt {
			dbg_struct('Include', [['name', dbg_expr(s.name)],
				['ignore_missing', dbg_bool(s.ignore_missing)]]) + dbg_span(s.span)
		}
		ImportStmt {
			dbg_struct('Import', [['expr', dbg_expr(s.expr)], ['name', dbg_expr(s.name)]]) +
				dbg_span(s.span)
		}
		FromImportStmt {
			names := s.names.map(dbg_tuple('', '(', ')', [dbg_expr(it.name),
				dbg_opt_expr(it.alias)]))
			dbg_struct('FromImport', [['expr', dbg_expr(s.expr)],
				['names', dbg_list(names)]]) + dbg_span(s.span)
		}
		MacroStmt {
			dbg_macro(s)
		}
		CallBlockStmt {
			dbg_struct('CallBlock', [['call', dbg_call(s.call)],
				['macro_decl', dbg_macro(s.macro_decl)]]) + dbg_span(s.span)
		}
		ContinueStmt {
			'Continue' + dbg_span(s.span)
		}
		BreakStmt {
			'Break' + dbg_span(s.span)
		}
		DoStmt {
			dbg_struct('Do', [['call', dbg_call(s.call)]]) + dbg_span(s.span)
		}
	}
}

fn dbg_unary(k UnaryOpKind) string {
	return match k {
		.not { 'Not' }
		.neg { 'Neg' }
	}
}

fn dbg_compare(k CompareOpKind) string {
	return match k {
		.eq { 'Eq' }
		.ne { 'Ne' }
		.lt { 'Lt' }
		.lte { 'Lte' }
		.gt { 'Gt' }
		.gte { 'Gte' }
		.in_ { 'In' }
		.not_in { 'NotIn' }
	}
}

fn dbg_binop(k BinOpKind) string {
	return match k {
		.eq { 'Eq' }
		.ne { 'Ne' }
		.lt { 'Lt' }
		.lte { 'Lte' }
		.gt { 'Gt' }
		.gte { 'Gte' }
		.sc_and { 'ScAnd' }
		.sc_or { 'ScOr' }
		.add { 'Add' }
		.sub { 'Sub' }
		.mul { 'Mul' }
		.div { 'Div' }
		.floor_div { 'FloorDiv' }
		.rem { 'Rem' }
		.pow { 'Pow' }
		.concat { 'Concat' }
		.in_ { 'In' }
	}
}

// dbg_expr is an expression as MiniJinja's Debug prints it.
pub fn dbg_expr(e Expr) string {
	return match e {
		VarExpr {
			dbg_struct('Var', [['id', debug_str(e.id)]]) + dbg_span(e.span)
		}
		ConstExpr {
			dbg_struct('Const', [['value', e.value.debug()]]) + dbg_span(e.span)
		}
		SliceExpr {
			dbg_struct('Slice', [['expr', dbg_expr(*e.expr)], ['start', dbg_opt_ref(e.start)],
				['stop', dbg_opt_ref(e.stop)], ['step', dbg_opt_ref(e.step)]]) + dbg_span(e.span)
		}
		UnaryOpExpr {
			dbg_struct('UnaryOp', [['op', dbg_unary(e.op)], ['expr', dbg_expr(*e.expr)]]) +
				dbg_span(e.span)
		}
		BinOpExpr {
			dbg_struct('BinOp', [['op', dbg_binop(e.op)], ['left', dbg_expr(*e.left)],
				['right', dbg_expr(*e.right)]]) + dbg_span(e.span)
		}
		CompareExpr {
			ops := e.ops.map(dbg_struct('CompareOp', [['op', dbg_compare(it.op)],
				['expr', dbg_expr(it.expr)]]))
			dbg_struct('Compare', [['expr', dbg_expr(*e.expr)], ['ops', dbg_list(ops)]]) +
				dbg_span(e.span)
		}
		IfExpr {
			dbg_struct('IfExpr', [['test_expr', dbg_expr(*e.test_expr)],
				['true_expr', dbg_expr(*e.true_expr)], ['false_expr', dbg_opt_ref(e.false_expr)]]) +
				dbg_span(e.span)
		}
		FilterExpr {
			dbg_struct('Filter', [['name', debug_str(e.name)], ['expr', dbg_opt_ref(e.expr)],
				['args', dbg_args(e.args)]]) + dbg_span(e.span)
		}
		TestExpr {
			dbg_struct('Test', [['name', debug_str(e.name)], ['expr', dbg_expr(*e.expr)],
				['args', dbg_args(e.args)]]) + dbg_span(e.span)
		}
		GetAttrExpr {
			dbg_struct('GetAttr', [['expr', dbg_expr(*e.expr)], ['name', debug_str(e.name)]]) +
				dbg_span(e.span)
		}
		GetItemExpr {
			dbg_struct('GetItem', [['expr', dbg_expr(*e.expr)],
				['subscript_expr', dbg_expr(*e.subscript_expr)]]) + dbg_span(e.span)
		}
		CallExpr {
			dbg_call(e)
		}
		ListExpr {
			dbg_struct('List', [['items', dbg_exprs(e.items)]]) + dbg_span(e.span)
		}
		MapExpr {
			dbg_struct('Map', [['keys', dbg_exprs(e.keys)], ['values', dbg_exprs(e.values)]]) +
				dbg_span(e.span)
		}
	}
}

// debug_parse is what parse returns as MiniJinja's parser snapshots print
// it: Ok with the tree, or Err with the error.
pub fn debug_parse(source string, filename string) string {
	ast := parse(source, filename, SyntaxConfig{}, WhitespaceConfig{}) or {
		return dbg_tuple('Err', '(', ')', [as_template_error(err).debug()])
	}
	return dbg_tuple('Ok', '(', ')', [dbg_stmt(ast)])
}
