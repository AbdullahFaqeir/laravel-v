module jinja

// The syntax tree, as MiniJinja's compiler::ast.

pub type Expr = BinOpExpr
	| CallExpr
	| CompareExpr
	| ConstExpr
	| FilterExpr
	| GetAttrExpr
	| GetItemExpr
	| IfExpr
	| ListExpr
	| MapExpr
	| SliceExpr
	| TestExpr
	| UnaryOpExpr
	| VarExpr

pub type Stmt = AutoEscapeStmt
	| BlockStmt
	| BreakStmt
	| CallBlockStmt
	| ContinueStmt
	| DoStmt
	| EmitExprStmt
	| EmitRawStmt
	| ExtendsStmt
	| FilterBlockStmt
	| ForLoopStmt
	| FromImportStmt
	| IfCondStmt
	| ImportStmt
	| IncludeStmt
	| MacroStmt
	| SetBlockStmt
	| SetStmt
	| TemplateStmt
	| WithBlockStmt

pub struct TemplateStmt {
pub:
	children []Stmt
	span     Span
}

pub struct ForLoopStmt {
pub:
	target      Expr
	iter        Expr
	filter_expr ?Expr
	recursive   bool
	body        []Stmt
	else_body   []Stmt
	span        Span
}

pub struct IfCondStmt {
pub:
	expr       Expr
	true_body  []Stmt
	false_body []Stmt
	span       Span
}

pub struct Assignment {
pub:
	target Expr
	expr   Expr
}

pub struct WithBlockStmt {
pub:
	assignments []Assignment
	body        []Stmt
	span        Span
}

pub struct SetStmt {
pub:
	target Expr
	expr   Expr
	span   Span
}

pub struct SetBlockStmt {
pub:
	target Expr
	filter ?Expr
	body   []Stmt
	span   Span
}

pub struct BlockStmt {
pub:
	name     string
	required bool
	body     []Stmt
	span     Span
}

pub struct ExtendsStmt {
pub:
	name Expr
	span Span
}

pub struct IncludeStmt {
pub:
	name           Expr
	ignore_missing bool
	span           Span
}

pub struct AutoEscapeStmt {
pub:
	enabled Expr
	body    []Stmt
	span    Span
}

pub struct FilterBlockStmt {
pub:
	filter Expr
	body   []Stmt
	span   Span
}

pub struct MacroStmt {
pub:
	name     string
	args     []Expr
	defaults []Expr
	body     []Stmt
	span     Span
}

pub struct CallBlockStmt {
pub:
	call       CallExpr
	macro_decl MacroStmt
	span       Span
}

pub struct ContinueStmt {
pub:
	span Span
}

pub struct BreakStmt {
pub:
	span Span
}

pub struct DoStmt {
pub:
	call CallExpr
	span Span
}

pub struct ImportName {
pub:
	name  Expr
	alias ?Expr
}

pub struct FromImportStmt {
pub:
	expr  Expr
	names []ImportName
	span  Span
}

pub struct ImportStmt {
pub:
	expr Expr
	name Expr
	span Span
}

pub struct EmitExprStmt {
pub:
	expr Expr
	span Span
}

pub struct EmitRawStmt {
pub:
	raw  string
	span Span
}

pub struct VarExpr {
pub:
	id   string
	span Span
}

pub struct ConstExpr {
pub:
	value Value
	span  Span
}

pub struct SliceExpr {
pub:
	expr  &Expr
	start ?&Expr
	stop  ?&Expr
	step  ?&Expr
	span  Span
}

pub enum UnaryOpKind {
	not
	neg
}

pub struct UnaryOpExpr {
pub:
	op   UnaryOpKind
	expr &Expr
	span Span
}

pub enum CompareOpKind {
	eq
	ne
	lt
	lte
	gt
	gte
	in_
	not_in
}

pub enum BinOpKind {
	eq
	ne
	lt
	lte
	gt
	gte
	sc_and
	sc_or
	add
	sub
	mul
	div
	floor_div
	rem
	pow
	concat
	in_
}

pub struct BinOpExpr {
pub:
	op    BinOpKind
	left  &Expr
	right &Expr
	span  Span
}

pub struct CompareOp {
pub:
	op   CompareOpKind
	expr Expr
}

pub struct CompareExpr {
pub:
	expr &Expr
	ops  []CompareOp
	span Span
}

pub struct IfExpr {
pub:
	test_expr  &Expr
	true_expr  &Expr
	false_expr ?&Expr
	span       Span
}

pub struct FilterExpr {
pub:
	name string
	expr ?&Expr
	args []CallArg
	span Span
}

pub struct TestExpr {
pub:
	name string
	expr &Expr
	args []CallArg
	span Span
}

pub struct GetAttrExpr {
pub:
	expr &Expr
	name string
	span Span
}

pub struct GetItemExpr {
pub:
	expr           &Expr
	subscript_expr &Expr
	span           Span
}

pub struct CallExpr {
pub:
	expr &Expr
	args []CallArg
	span Span
}

pub enum CallArgKind {
	pos
	kwarg
	pos_splat
	kwarg_splat
}

pub struct CallArg {
pub:
	kind CallArgKind
	name string
	expr Expr
}

pub struct ListExpr {
pub:
	items []Expr
	span  Span
}

pub struct MapExpr {
pub:
	keys   []Expr
	values []Expr
	span   Span
}

pub fn (e Expr) span() Span {
	return match e {
		BinOpExpr, CallExpr, CompareExpr, ConstExpr, FilterExpr, GetAttrExpr, GetItemExpr,
		IfExpr, ListExpr, MapExpr, SliceExpr, TestExpr, UnaryOpExpr, VarExpr {
			e.span
		}
	}
}

pub fn (e Expr) description() string {
	return match e {
		VarExpr { 'variable' }
		ConstExpr { 'constant' }
		SliceExpr, UnaryOpExpr, BinOpExpr, CompareExpr, IfExpr, GetAttrExpr, GetItemExpr { 'expression' }
		CallExpr { 'call' }
		ListExpr { 'list literal' }
		MapExpr { 'map literal' }
		TestExpr { 'test expression' }
		FilterExpr { 'filter expression' }
	}
}

// as_const is the expression's value when it's known without running the
// template.
pub fn (e Expr) as_const() ?Value {
	match e {
		ConstExpr {
			return e.value
		}
		ListExpr {
			mut items := []Value{}
			for item in e.items {
				if item is ConstExpr {
					items << item.value
				} else {
					return none
				}
			}
			return from_seq(items)
		}
		MapExpr {
			mut m := new_value_map()
			for i, k in e.keys {
				v := e.values[i]
				if k is ConstExpr && v is ConstExpr {
					m.insert(k.value, v.value)
				} else {
					return none
				}
			}
			return from_map(m)
		}
		UnaryOpExpr {
			v := (*e.expr).as_const()?
			return match e.op {
				.not { from_bool(!v.is_true()) }
				.neg { op_neg(v) or { return none } }
			}
		}
		BinOpExpr {
			left := (*e.left).as_const()?
			right := (*e.right).as_const()?
			return eval_binop(e.op, left, right)
		}
		CompareExpr {
			mut left := (*e.expr).as_const()?
			for op in e.ops {
				right := op.expr.as_const()?
				if !(eval_compare(op.op, left, right)?).is_true() {
					return from_bool(false)
				}
				left = right
			}
			return from_bool(true)
		}
		else {
			return none
		}
	}
}

fn eval_binop(op BinOpKind, left Value, right Value) ?Value {
	return match op {
		.add { op_add(left, right) or { return none } }
		.sub { op_sub(left, right) or { return none } }
		.mul { op_mul(left, right) or { return none } }
		.div { op_div(left, right) or { return none } }
		.floor_div { op_int_div(left, right) or { return none } }
		.rem { op_rem(left, right) or { return none } }
		.pow { op_pow(left, right) or { return none } }
		.concat { string_concat(left, right) }
		.eq { from_bool(values_equal(left, right)) }
		.ne { from_bool(!values_equal(left, right)) }
		.lt { from_bool(compare_values(left, right) < 0) }
		.lte { from_bool(compare_values(left, right) <= 0) }
		.gt { from_bool(compare_values(left, right) > 0) }
		.gte { from_bool(compare_values(left, right) >= 0) }
		.in_ { op_contains(right, left) or { return none } }
		.sc_and { if left.is_true() && right.is_true() { right } else { from_bool(false) } }
		.sc_or { if left.is_true() { left } else { right } }
	}
}

fn eval_compare(op CompareOpKind, left Value, right Value) ?Value {
	return match op {
		.eq { from_bool(values_equal(left, right)) }
		.ne { from_bool(!values_equal(left, right)) }
		.lt { from_bool(compare_values(left, right) < 0) }
		.lte { from_bool(compare_values(left, right) <= 0) }
		.gt { from_bool(compare_values(left, right) > 0) }
		.gte { from_bool(compare_values(left, right) >= 0) }
		.in_ { op_contains(right, left) or { return none } }
		.not_in { from_bool(!(op_contains(right, left) or { return none }).is_true()) }
	}
}

// CallType is what a call calls: a function, a method, a block (self.x())
// or an object.
pub enum CallTypeKind {
	function
	method
	block
	object
}

pub struct CallType {
pub:
	kind CallTypeKind
	name string
	expr Expr
}

pub fn (c CallExpr) identify_call() CallType {
	callee := *c.expr
	match callee {
		VarExpr {
			return CallType{
				kind: .function
				name: callee.id
				expr: callee
			}
		}
		GetAttrExpr {
			inner := *callee.expr
			if inner is VarExpr {
				if inner.id == 'self' {
					return CallType{
						kind: .block
						name: callee.name
						expr: callee
					}
				}
			}
			return CallType{
				kind: .method
				name: callee.name
				expr: inner
			}
		}
		else {
			return CallType{
				kind: .object
				expr: callee
			}
		}
	}
}

// bx boxes an expression for a parent node.
fn bx(e Expr) &Expr {
	return &e
}
