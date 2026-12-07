module jinja

// The parser, as MiniJinja's compiler::parser.

const max_recursion = 150
const reserved_names = ['true', 'True', 'false', 'False', 'none', 'None', 'loop', 'self']

fn unexpected(what string, expected string) TemplateError {
	return new_error(.syntax_error, 'unexpected ${what}, expected ${expected}')
}

fn unexpected_eof(expected string) TemplateError {
	return unexpected('end of input', expected)
}

fn syntax_err(msg string) TemplateError {
	return new_error(.syntax_error, msg)
}

fn make_const(value Value, span Span) Expr {
	return ConstExpr{
		value: value
		span:  span
	}
}

// Peeked is a token, or the end of the source when ok is false.
struct Peeked {
	tok TokenAt
	ok  bool
}

const eof = Peeked{}

// TokenStream reads tokens with one of lookahead, keeping a lexer error
// until it's read.
struct TokenStream {
mut:
	tokenizer Tokenizer
	current   Peeked
	error     ?TemplateError
	last_span Span
}

fn new_token_stream(source string, filename string, in_expr bool, cfg ParseConfig) TokenStream {
	mut tokenizer := new_tokenizer(source, filename, in_expr, cfg.syntax, cfg.ws)
	tokenizer.unicode = cfg.unicode
	mut s := TokenStream{
		tokenizer: tokenizer
	}
	s.advance()
	return s
}

fn (mut s TokenStream) advance() {
	tok, ok := s.tokenizer.next_token() or {
		s.current = eof
		s.error = as_template_error(err)
		return
	}
	s.error = none
	s.current = Peeked{tok, ok}
}

// next returns the current token and moves on, or eof at the end.
fn (mut s TokenStream) next() !Peeked {
	if e := s.error {
		s.error = none
		s.current = eof
		s.advance()
		return e
	}
	rv := s.current
	s.advance()
	if rv.ok {
		s.last_span = rv.tok.span
	}
	return rv
}

// peek returns the current token without moving on; a lexer error is
// returned once and then forgotten.
fn (mut s TokenStream) peek() !Peeked {
	if e := s.error {
		s.error = none
		s.current = eof
		return e
	}
	return s.current
}

fn (s &TokenStream) expand_span(span Span) Span {
	return Span{
		...span
		end_line:   s.last_span.end_line
		end_col:    s.last_span.end_col
		end_offset: s.last_span.end_offset
	}
}

fn (s &TokenStream) current_span() Span {
	if s.current.ok && s.error == none {
		return s.current.tok.span
	}
	return s.last_span
}

struct Parser {
mut:
	stream   TokenStream
	in_macro bool
	in_loop  bool
	blocks   map[string]bool
	depth    int
}

fn new_parser(source string, filename string, in_expr bool, cfg ParseConfig) Parser {
	return Parser{
		stream: new_token_stream(source, filename, in_expr, cfg)
	}
}

fn is_ident(p Peeked, name string) bool {
	return p.ok && p.tok.token.kind == .ident && p.tok.token.text == name
}

fn tok_is_kind(p Peeked, kind TokenKind) bool {
	return p.ok && p.tok.token.kind == kind
}

// matches reports whether the current token is of a kind.
fn (mut p Parser) matches(kind TokenKind) !bool {
	return tok_is_kind(p.stream.peek()!, kind)
}

fn (mut p Parser) matches_ident(name string) !bool {
	return is_ident(p.stream.peek()!, name)
}

// skip moves past the current token when it is of a kind.
fn (mut p Parser) skip(kind TokenKind) !bool {
	if p.matches(kind)! {
		p.stream.next()!
		return true
	}
	return false
}

fn (mut p Parser) skip_ident(name string) !bool {
	if p.matches_ident(name)! {
		p.stream.next()!
		return true
	}
	return false
}

// expect reads a token of a kind.
fn (mut p Parser) expect(kind TokenKind, expectation string) !TokenAt {
	n := p.stream.next()!
	if !n.ok {
		return unexpected_eof(expectation)
	}
	tok := n.tok
	if tok.token.kind != kind {
		return unexpected(tok.token.describe(), expectation)
	}
	return tok
}

fn (mut p Parser) expect_ident(name string, expectation string) !TokenAt {
	n := p.stream.next()!
	if !n.ok {
		return unexpected_eof(expectation)
	}
	tok := n.tok
	if tok.token.kind != .ident || tok.token.text != name {
		return unexpected(tok.token.describe(), expectation)
	}
	return tok
}

fn (mut p Parser) expect_any(expectation string) !TokenAt {
	n := p.stream.next()!
	if !n.ok {
		return unexpected_eof(expectation)
	}
	return n.tok
}

fn (mut p Parser) guard() ! {
	p.depth++
	if p.depth > max_recursion {
		return syntax_err('template exceeds maximum recursion limits')
	}
}

pub fn (mut p Parser) parse() !Stmt {
	span := p.stream.last_span
	children := p.subparse(fn (t Token) bool {
		return false
	}) or { return p.attach_location(err) }
	return TemplateStmt{
		children: children
		span:     p.stream.expand_span(span)
	}
}

pub fn (mut p Parser) parse_standalone_expr() !Expr {
	expr := p.parse_expr() or { return p.attach_location(err) }
	n := p.stream.next() or { return p.attach_location(err) }
	if n.ok {
		return p.attach_location(syntax_err('unexpected input after expression'))
	}
	return expr
}

fn (mut p Parser) attach_location(err IError) TemplateError {
	mut e := as_template_error(err)
	if e.line() == none {
		e.set_filename_and_span(p.stream.tokenizer.filename, p.stream.last_span)
	}
	return e
}

fn (mut p Parser) parse_ifexpr() !Expr {
	mut span := p.stream.last_span
	mut expr := p.parse_or()!
	for {
		if p.skip_ident('if')! {
			expr2 := p.parse_or()!
			expr3 := if p.skip_ident('else')! { ?Expr(p.parse_ifexpr()!) } else { ?Expr(none) }
			expr = IfExpr{
				test_expr:  bx(expr2)
				true_expr:  bx(expr)
				false_expr: if x := expr3 { ?&Expr(bx(x)) } else { ?&Expr(none) }
				span:       p.stream.expand_span(span)
			}
			span = p.stream.last_span
		} else {
			break
		}
	}
	return expr
}

fn (mut p Parser) parse_or() !Expr {
	span := p.stream.current_span()
	mut left := p.parse_and()!
	for p.matches_ident('or')! {
		p.stream.next()!
		right := p.parse_and()!
		left = BinOpExpr{
			op:    .sc_or
			left:  bx(left)
			right: bx(right)
			span:  p.stream.expand_span(span)
		}
	}
	return left
}

fn (mut p Parser) parse_and() !Expr {
	span := p.stream.current_span()
	mut left := p.parse_not()!
	for p.matches_ident('and')! {
		p.stream.next()!
		right := p.parse_not()!
		left = BinOpExpr{
			op:    .sc_and
			left:  bx(left)
			right: bx(right)
			span:  p.stream.expand_span(span)
		}
	}
	return left
}

fn (mut p Parser) parse_not() !Expr {
	span := p.stream.current_span()
	if !p.matches_ident('not')! {
		return p.parse_compare()
	}
	p.stream.next()!
	expr := p.parse_not()!
	return UnaryOpExpr{
		op:   .not
		expr: bx(expr)
		span: p.stream.expand_span(span)
	}
}

fn (mut p Parser) parse_compare() !Expr {
	span := p.stream.last_span
	expr := p.parse_math1()!
	mut ops := []CompareOp{}
	for {
		tok := p.stream.peek()!
		if !tok.ok {
			break
		}
		t := tok.tok
		mut op := CompareOpKind.eq
		match t.token.kind {
			.eq {
				op = .eq
			}
			.ne {
				op = .ne
			}
			.lt {
				op = .lt
			}
			.lte {
				op = .lte
			}
			.gt {
				op = .gt
			}
			.gte {
				op = .gte
			}
			.ident {
				if t.token.text == 'in' {
					op = .in_
				} else if t.token.text == 'not' {
					p.stream.next()!
					p.expect_ident('in', 'in')!
					op = .not_in
				} else {
					break
				}
			}
			else {
				break
			}
		}
		if op != .not_in {
			p.stream.next()!
		}
		ops << CompareOp{
			op:   op
			expr: p.parse_math1()!
		}
	}
	if ops.len == 0 {
		return expr
	}
	if ops.len == 1 {
		op := ops[0]
		binop, negated := match op.op {
			.eq { BinOpKind.eq, false }
			.ne { BinOpKind.ne, false }
			.lt { BinOpKind.lt, false }
			.lte { BinOpKind.lte, false }
			.gt { BinOpKind.gt, false }
			.gte { BinOpKind.gte, false }
			.in_ { BinOpKind.in_, false }
			.not_in { BinOpKind.in_, true }
		}
		bin := BinOpExpr{
			op:    binop
			left:  bx(expr)
			right: bx(op.expr)
			span:  p.stream.expand_span(span)
		}
		if negated {
			return UnaryOpExpr{
				op:   .not
				expr: bx(bin)
				span: p.stream.expand_span(span)
			}
		}
		return bin
	}
	return CompareExpr{
		expr: bx(expr)
		ops:  ops
		span: p.stream.expand_span(span)
	}
}

// binop_of returns the operator a token stands for at a level.
fn binop_of(tok Peeked, level int) ?BinOpKind {
	if !tok.ok {
		return none
	}
	t := tok.tok
	return match level {
		1 {
			match t.token.kind {
				.plus { BinOpKind.add }
				.minus { BinOpKind.sub }
				else { none }
			}
		}
		2 {
			if t.token.kind == .tilde { BinOpKind.concat } else { none }
		}
		3 {
			match t.token.kind {
				.mul { BinOpKind.mul }
				.div { BinOpKind.div }
				.floor_div { BinOpKind.floor_div }
				.mod { BinOpKind.rem }
				else { none }
			}
		}
		else {
			if t.token.kind == .pow { BinOpKind.pow } else { none }
		}
	}
}

fn (mut p Parser) parse_level(level int) !Expr {
	if level > 4 {
		return p.parse_unary()
	}
	span := p.stream.current_span()
	mut left := p.parse_level(level + 1)!
	for {
		op := binop_of(p.stream.peek()!, level) or { break }
		p.stream.next()!
		right := p.parse_level(level + 1)!
		left = BinOpExpr{
			op:    op
			left:  bx(left)
			right: bx(right)
			span:  p.stream.expand_span(span)
		}
	}
	return left
}

fn (mut p Parser) parse_math1() !Expr {
	return p.parse_level(1)
}

fn (mut p Parser) parse_unary_only() !Expr {
	span := p.stream.current_span()
	if !p.matches(.minus)! {
		return p.parse_primary()
	}
	p.stream.next()!
	expr := p.parse_unary_only()!
	return UnaryOpExpr{
		op:   .neg
		expr: bx(expr)
		span: p.stream.expand_span(span)
	}
}

fn (mut p Parser) parse_unary() !Expr {
	span := p.stream.current_span()
	mut expr := p.parse_unary_only()!
	expr = p.parse_postfix(expr, span)!
	return p.parse_filter_expr(expr)
}

fn (mut p Parser) parse_postfix(start_expr Expr, start_span Span) !Expr {
	mut expr := start_expr
	mut span := start_span
	for {
		next_span := p.stream.current_span()
		peeked := p.stream.peek()!
		if !peeked.ok {
			break
		}
		tok := peeked.tok
		match tok.token.kind {
			.dot {
				p.stream.next()!
				attr_p := p.stream.next()!
	if !attr_p.ok {
		return unexpected_eof('identifier or integer')
	}
	attr := attr_p.tok
				match attr.token.kind {
					.ident {
						expr = GetAttrExpr{
							expr: bx(expr)
							name: attr.token.text
							span: p.stream.expand_span(span)
						}
					}
					.int {
						expr = GetItemExpr{
							expr:           bx(expr)
							subscript_expr: bx(make_const(from_u64(attr.token.int), attr.span))
							span:           p.stream.expand_span(span)
						}
					}
					.int128 {
						expr = GetItemExpr{
							expr:           bx(expr)
							subscript_expr: bx(make_const(u128_value(attr.token.text), attr.span))
							span:           p.stream.expand_span(span)
						}
					}
					else {
						return unexpected(attr.token.describe(), 'identifier or integer')
					}
				}
			}
			.bracket_open {
				p.stream.next()!
				mut start := ?Expr(none)
				mut stop := ?Expr(none)
				mut step := ?Expr(none)
				mut is_slice := false
				if !p.matches(.colon)! {
					start = p.parse_expr()!
				}
				if p.skip(.colon)! {
					is_slice = true
					if !p.matches(.bracket_close)! && !p.matches(.colon)! {
						stop = p.parse_expr()!
					}
					if p.skip(.colon)! && !p.matches(.bracket_close)! {
						step = p.parse_expr()!
					}
				}
				p.expect(.bracket_close, '`]`')!
				if !is_slice {
					sub := start or { return syntax_err('empty subscript') }
					expr = GetItemExpr{
						expr:           bx(expr)
						subscript_expr: bx(sub)
						span:           p.stream.expand_span(span)
					}
				} else {
					expr = SliceExpr{
						expr:  bx(expr)
						start: if x := start { ?&Expr(bx(x)) } else { ?&Expr(none) }
						stop:  if x := stop { ?&Expr(bx(x)) } else { ?&Expr(none) }
						step:  if x := step { ?&Expr(bx(x)) } else { ?&Expr(none) }
						span:  p.stream.expand_span(span)
					}
				}
			}
			.paren_open {
				args := p.parse_args()!
				expr = CallExpr{
					expr: bx(expr)
					args: args
					span: p.stream.expand_span(span)
				}
			}
			else {
				break
			}
		}
		span = next_span
	}
	return expr
}

// u128_value is an integer literal past u64, as Rust's Value::from(u128).
fn u128_value(digits string) Value {
	return from_u128(parse_big(digits))
}

fn (mut p Parser) parse_filter_test_name() !(string, Span) {
	first_p := p.stream.next()!
	if !first_p.ok {
		return unexpected_eof('identifier')
	}
	first := first_p.tok
	if first.token.kind != .ident {
		return unexpected(first.token.describe(), 'identifier')
	}
	start_offset := first.span.start_offset
	mut end_offset := first.span.end_offset
	mut dotted := false
	for p.skip(.dot)! {
		seg_p := p.stream.next()!
	if !seg_p.ok {
		return unexpected_eof('identifier')
	}
	seg := seg_p.tok
		if seg.token.kind != .ident {
			return unexpected(seg.token.describe(), 'identifier')
		}
		end_offset = seg.span.end_offset
		dotted = true
	}
	if dotted {
		return p.stream.tokenizer.source[start_offset..end_offset], p.stream.expand_span(first.span)
	}
	return first.token.text, first.span
}

fn (mut p Parser) parse_filter_expr(start Expr) !Expr {
	mut expr := start
	for {
		peeked := p.stream.peek()!
		if !peeked.ok {
			break
		}
		tok := peeked.tok
		if tok.token.kind == .pipe {
			p.stream.next()!
			name, span := p.parse_filter_test_name()!
			args := if p.matches(.paren_open)! { p.parse_args()! } else { []CallArg{} }
			expr = FilterExpr{
				name: name
				expr: bx(expr)
				args: args
				span: p.stream.expand_span(span)
			}
		} else if tok.token.kind == .ident && tok.token.text == 'is' {
			p.stream.next()!
			negated := p.skip_ident('not')!
			name, span := p.parse_filter_test_name()!
			mut args := []CallArg{}
			if p.matches(.paren_open)! {
				args = p.parse_args()!
			} else {
				cur := p.stream.peek()!
				starts_arg := cur.ok && cur.tok.token.kind in [.ident, .str, .int, .int128, .float,
					.plus, .minus, .bracket_open, .brace_open]
				stops := is_ident(cur, 'and') || is_ident(cur, 'or') || is_ident(cur, 'else')
					|| is_ident(cur, 'is')
				if starts_arg && !stops {
					arg_span := p.stream.current_span()
					mut arg := p.parse_unary_only()!
					arg = p.parse_postfix(arg, arg_span)!
					args = [CallArg{
						kind: .pos
						expr: arg
					}]
				}
			}
			expr = TestExpr{
				name: name
				expr: bx(expr)
				args: args
				span: p.stream.expand_span(span)
			}
			if negated {
				expr = UnaryOpExpr{
					op:   .not
					expr: bx(expr)
					span: p.stream.expand_span(span)
				}
			}
		} else {
			break
		}
	}
	return expr
}

fn (mut p Parser) parse_args() ![]CallArg {
	mut args := []CallArg{}
	mut has_kwargs := false
	p.expect(.paren_open, '`(`')!
	for {
		if p.skip(.paren_close)! {
			break
		}
		if args.len > 0 || has_kwargs {
			p.expect(.comma, '`,`')!
			if p.skip(.paren_close)! {
				break
			}
		}
		mut kind := CallArgKind.pos
		if p.skip(.pow)! {
			kind = .kwarg_splat
		} else if p.skip(.mul)! {
			kind = .pos_splat
		}
		expr := p.parse_expr()!
		match kind {
			.pos {
				if expr is VarExpr && p.matches(.assign)! {
					p.stream.next()!
					has_kwargs = true
					args << CallArg{
						kind: .kwarg
						name: expr.id
						expr: p.parse_expr()!
					}
				} else if has_kwargs {
					return syntax_err('non-keyword arg after keyword arg')
				} else {
					args << CallArg{
						kind: .pos
						expr: expr
					}
				}
			}
			.pos_splat {
				args << CallArg{
					kind: .pos_splat
					expr: expr
				}
			}
			else {
				args << CallArg{
					kind: .kwarg_splat
					expr: expr
				}
				has_kwargs = true
			}
		}
		if args.len > 2000 {
			return syntax_err('Too many arguments in function call')
		}
	}
	return args
}

fn (mut p Parser) parse_primary() !Expr {
	p.guard()!
	rv := p.parse_primary_impl()!
	p.depth--
	return rv
}

fn (mut p Parser) parse_primary_impl() !Expr {
	tok := p.expect_any('expression')!
	span := tok.span
	t := tok.token
	match t.kind {
		.ident {
			match t.text {
				'true', 'True' { return make_const(from_bool(true), p.stream.expand_span(span)) }
				'false', 'False' { return make_const(from_bool(false), p.stream.expand_span(span)) }
				'none', 'None' { return make_const(none_value, p.stream.expand_span(span)) }
				else { return VarExpr{
						id:   t.text
						span: span
					} }
			}
		}
		.str {
			if !p.matches(.str)! {
				return make_const(from_str(t.text), p.stream.expand_span(span))
			}
			mut buf := t.text
			for {
				cur := p.stream.peek()!
				if !cur.ok || cur.tok.token.kind != .str {
					break
				}
				buf += cur.tok.token.text
				p.stream.next()!
			}
			return make_const(from_str(buf), p.stream.expand_span(span))
		}
		.int {
			return make_const(from_u64(t.int), p.stream.expand_span(span))
		}
		.int128 {
			return make_const(u128_value(t.text), p.stream.expand_span(span))
		}
		.float {
			return make_const(from_f64(t.float), p.stream.expand_span(span))
		}
		.paren_open {
			return p.parse_tuple_or_expression(span)
		}
		.bracket_open {
			return p.parse_list_expr(span)
		}
		.brace_open {
			return p.parse_map_expr(span)
		}
		else {
			return syntax_err('unexpected ${t.describe()}')
		}
	}
}

fn (mut p Parser) parse_list_expr(span Span) !Expr {
	mut items := []Expr{}
	for {
		if p.skip(.bracket_close)! {
			break
		}
		if items.len > 0 {
			p.expect(.comma, '`,`')!
			if p.skip(.bracket_close)! {
				break
			}
		}
		items << p.parse_expr()!
	}
	return ListExpr{
		items: items
		span:  p.stream.expand_span(span)
	}
}

fn (mut p Parser) parse_map_expr(span Span) !Expr {
	mut keys := []Expr{}
	mut values := []Expr{}
	for {
		if p.skip(.brace_close)! {
			break
		}
		if keys.len > 0 {
			p.expect(.comma, '`,`')!
			if p.skip(.brace_close)! {
				break
			}
		}
		keys << p.parse_expr()!
		p.expect(.colon, '`:`')!
		values << p.parse_expr()!
	}
	return MapExpr{
		keys:   keys
		values: values
		span:   p.stream.expand_span(span)
	}
}

fn (mut p Parser) parse_tuple_or_expression(span Span) !Expr {
	if p.skip(.paren_close)! {
		return ListExpr{
			items: []
			span:  p.stream.expand_span(span)
		}
	}
	mut expr := p.parse_expr()!
	if p.matches(.comma)! {
		mut items := [expr]
		for {
			if p.skip(.paren_close)! {
				break
			}
			p.expect(.comma, '`,`')!
			if p.skip(.paren_close)! {
				break
			}
			items << p.parse_expr()!
		}
		expr = ListExpr{
			items: items
			span:  p.stream.expand_span(span)
		}
	} else {
		p.expect(.paren_close, '`)`')!
	}
	return expr
}

fn (mut p Parser) parse_expr() !Expr {
	p.guard()!
	rv := p.parse_ifexpr()!
	p.depth--
	return rv
}

fn (mut p Parser) parse_expr_noif() !Expr {
	return p.parse_or()
}

// parse_stmt parses a statement. Statements nest through it, so it and
// the functions it calls pass the statement by reference: a Stmt value is
// large, and the nesting path's frames must stay small (MiniJinja allows
// 150 levels).
fn (mut p Parser) parse_stmt() !&Stmt {
	p.guard()!
	rv := p.parse_stmt_unprotected()!
	p.depth--
	return rv
}

@[noinline]
fn box_stmt(s Stmt) &Stmt {
	return &s
}

fn (mut p Parser) parse_stmt_unprotected() !&Stmt {
	tok := p.expect_any('block keyword')!
	span := tok.span
	if tok.token.kind != .ident {
		return syntax_err('unknown ${tok.token.describe()}, expected statement')
	}
	// Each statement is parsed in a function of its own, so the frame on
	// the path of nested statements stays small.
	match tok.token.text {
		'for' {
			return p.stmt_for(span)
		}
		'if' {
			return p.stmt_if(span)
		}
		'with' {
			return p.stmt_with(span)
		}
		'set' {
			return p.stmt_set(span)
		}
		'autoescape' {
			return p.stmt_autoescape(span)
		}
		'filter' {
			return p.stmt_filter(span)
		}
		'block' {
			return p.stmt_block(span)
		}
		'extends' {
			return p.stmt_extends(span)
		}
		'include' {
			return p.stmt_include(span)
		}
		'import' {
			return p.stmt_import(span)
		}
		'from' {
			return p.stmt_from(span)
		}
		'macro' {
			return p.stmt_macro(span)
		}
		'call' {
			return p.stmt_call(span)
		}
		'continue' {
			return p.stmt_continue(span)
		}
		'break' {
			return p.stmt_break(span)
		}
		'do' {
			return p.stmt_do(span)
		}
		else {
			return syntax_err('unknown statement ${tok.token.text}')
		}
	}
}

@[noinline]
fn (mut p Parser) stmt_for(span Span) !&Stmt {
	s := p.parse_for_stmt()!
	return box_stmt(ForLoopStmt{
		...s
		span: p.stream.expand_span(span)
	})
}

@[noinline]
fn (mut p Parser) stmt_if(span Span) !&Stmt {
	s := p.parse_if_cond()!
	return box_stmt(IfCondStmt{
		...s
		span: p.stream.expand_span(span)
	})
}

@[noinline]
fn (mut p Parser) stmt_with(span Span) !&Stmt {
	s := p.parse_with_block()!
	return box_stmt(WithBlockStmt{
		...s
		span: p.stream.expand_span(span)
	})
}

@[noinline]
fn (mut p Parser) stmt_set(span Span) !&Stmt {
	s := p.parse_set()!
	if s is SetStmt {
		return box_stmt(SetStmt{
			...s
			span: p.stream.expand_span(span)
		})
	} else if s is SetBlockStmt {
		return box_stmt(SetBlockStmt{
			...s
			span: p.stream.expand_span(span)
		})
	}
	return box_stmt(s)
}

@[noinline]
fn (mut p Parser) stmt_autoescape(span Span) !&Stmt {
	s := p.parse_auto_escape()!
	return box_stmt(AutoEscapeStmt{
		...s
		span: p.stream.expand_span(span)
	})
}

@[noinline]
fn (mut p Parser) stmt_filter(span Span) !&Stmt {
	s := p.parse_filter_block()!
	return box_stmt(FilterBlockStmt{
		...s
		span: p.stream.expand_span(span)
	})
}

@[noinline]
fn (mut p Parser) stmt_block(span Span) !&Stmt {
	s := p.parse_block()!
	return box_stmt(BlockStmt{
		...s
		span: p.stream.expand_span(span)
	})
}

@[noinline]
fn (mut p Parser) stmt_extends(span Span) !&Stmt {
	name := p.parse_expr()!
	return box_stmt(ExtendsStmt{
		name: name
		span: p.stream.expand_span(span)
	})
}

@[noinline]
fn (mut p Parser) stmt_include(span Span) !&Stmt {
	s := p.parse_include()!
	return box_stmt(IncludeStmt{
		...s
		span: p.stream.expand_span(span)
	})
}

@[noinline]
fn (mut p Parser) stmt_import(span Span) !&Stmt {
	s := p.parse_import()!
	return box_stmt(ImportStmt{
		...s
		span: p.stream.expand_span(span)
	})
}

@[noinline]
fn (mut p Parser) stmt_from(span Span) !&Stmt {
	s := p.parse_from_import()!
	return box_stmt(FromImportStmt{
		...s
		span: p.stream.expand_span(span)
	})
}

@[noinline]
fn (mut p Parser) stmt_macro(span Span) !&Stmt {
	s := p.parse_macro()!
	return box_stmt(MacroStmt{
		...s
		span: p.stream.expand_span(span)
	})
}

@[noinline]
fn (mut p Parser) stmt_call(span Span) !&Stmt {
	s := p.parse_call_block()!
	return box_stmt(CallBlockStmt{
		...s
		span: p.stream.expand_span(span)
	})
}

@[noinline]
fn (mut p Parser) stmt_continue(span Span) !&Stmt {
	if !p.in_loop {
		return syntax_err("'continue' must be placed inside a loop")
	}
	return box_stmt(ContinueStmt{
		span: p.stream.expand_span(span)
	})
}

@[noinline]
fn (mut p Parser) stmt_break(span Span) !&Stmt {
	if !p.in_loop {
		return syntax_err("'break' must be placed inside a loop")
	}
	return box_stmt(BreakStmt{
		span: p.stream.expand_span(span)
	})
}

@[noinline]
fn (mut p Parser) stmt_do(span Span) !&Stmt {
	call := p.parse_do()!
	return box_stmt(DoStmt{
		call: call
		span: p.stream.expand_span(span)
	})
}

fn (mut p Parser) parse_assign_name(dotted bool) !Expr {
	tok_p := p.stream.next()!
	if !tok_p.ok {
		return unexpected_eof('identifier')
	}
	tok := tok_p.tok
	if tok.token.kind != .ident {
		return unexpected(tok.token.describe(), 'identifier')
	}
	id := tok.token.text
	if id in reserved_names {
		return syntax_err('cannot assign to reserved variable name ${id}')
	}
	mut rv := Expr(VarExpr{
		id:   id
		span: tok.span
	})
	if dotted {
		for p.skip(.dot)! {
			attr_p := p.stream.next()!
	if !attr_p.ok {
		return unexpected_eof('identifier')
	}
	attr := attr_p.tok
			if attr.token.kind != .ident {
				return unexpected(attr.token.describe(), 'identifier')
			}
			rv = GetAttrExpr{
				expr: bx(rv)
				name: attr.token.text
				span: attr.span
			}
		}
	}
	return rv
}

fn (mut p Parser) parse_assignment(dotted bool) !Expr {
	span := p.stream.current_span()
	mut items := []Expr{}
	mut is_tuple := false
	for {
		if items.len > 0 {
			p.expect(.comma, '`,`')!
		}
		cur := p.stream.peek()!
		if tok_is_kind(cur, .paren_close) || tok_is_kind(cur, .variable_end) || tok_is_kind(cur, .block_end)
			|| is_ident(cur, 'in') {
			break
		}
		if p.skip(.paren_open)! {
			rv := p.parse_assignment(dotted)!
			p.expect(.paren_close, '`)`')!
			items << rv
		} else {
			items << p.parse_assign_name(dotted)!
		}
		if p.matches(.comma)! {
			is_tuple = true
		} else {
			break
		}
	}
	if !is_tuple && items.len == 1 {
		return items[0]
	}
	return ListExpr{
		items: items
		span:  p.stream.expand_span(span)
	}
}

fn (mut p Parser) parse_for_stmt() !ForLoopStmt {
	old_in_loop := p.in_loop
	p.in_loop = true
	target := p.parse_assignment(false)!
	p.expect_ident('in', 'in')!
	iter := p.parse_expr_noif()!
	filter_expr := if p.skip_ident('if')! { ?Expr(p.parse_expr()!) } else { ?Expr(none) }
	recursive := p.skip_ident('recursive')!
	p.expect(.block_end, 'end of block')!
	body := p.subparse(fn (t Token) bool {
		return t.kind == .ident && (t.text == 'endfor' || t.text == 'else')
	})!
	mut else_body := []Stmt{}
	if p.skip_ident('else')! {
		p.expect(.block_end, 'end of block')!
		else_body = p.subparse(fn (t Token) bool {
			return t.kind == .ident && t.text == 'endfor'
		})!
	}
	p.stream.next()!
	p.in_loop = old_in_loop
	return ForLoopStmt{
		target:      target
		iter:        iter
		filter_expr: filter_expr
		recursive:   recursive
		body:        body
		else_body:   else_body
	}
}

fn (mut p Parser) parse_if_cond() !IfCondStmt {
	expr := p.parse_expr_noif()!
	p.expect(.block_end, 'end of block')!
	true_body := p.subparse(fn (t Token) bool {
		return t.kind == .ident && (t.text == 'endif' || t.text == 'else' || t.text == 'elif')
	})!
	mut false_body := []Stmt{}
	next := p.stream.next()!
	if is_ident(next, 'else') {
		p.expect(.block_end, 'end of block')!
		false_body = p.subparse(fn (t Token) bool {
			return t.kind == .ident && t.text == 'endif'
		})!
		p.stream.next()!
	} else if is_ident(next, 'elif') {
		false_body = p.parse_elif(next.tok.span)!
	}
	return IfCondStmt{
		expr:       expr
		true_body:  true_body
		false_body: false_body
	}
}

// parse_elif parses an elif as an if inside the else.
@[noinline]
fn (mut p Parser) parse_elif(span Span) ![]Stmt {
	inner := p.parse_if_cond()!
	return [Stmt(IfCondStmt{
		...inner
		span: p.stream.expand_span(span)
	})]
}

fn (mut p Parser) parse_with_block() !WithBlockStmt {
	mut assignments := []Assignment{}
	for !p.matches(.block_end)! {
		if assignments.len > 0 {
			p.expect(.comma, 'comma')!
		}
		target := if p.skip(.paren_open)! {
			assign := p.parse_assignment(false)!
			p.expect(.paren_close, '`)`')!
			assign
		} else {
			p.parse_assign_name(false)!
		}
		p.expect(.assign, 'assignment operator')!
		expr := p.parse_expr()!
		assignments << Assignment{target, expr}
	}
	p.expect(.block_end, 'end of block')!
	body := p.subparse(fn (t Token) bool {
		return t.kind == .ident && t.text == 'endwith'
	})!
	p.stream.next()!
	return WithBlockStmt{
		assignments: assignments
		body:        body
	}
}

fn (mut p Parser) parse_set() !Stmt {
	target := p.parse_assignment(true)!
	if p.matches(.block_end)! || p.matches(.pipe)! {
		filter := if p.skip(.pipe)! { ?Expr(p.parse_filter_chain()!) } else { ?Expr(none) }
		p.expect(.block_end, 'end of block')!
		body := p.subparse(fn (t Token) bool {
			return t.kind == .ident && t.text == 'endset'
		})!
		p.stream.next()!
		return SetBlockStmt{
			target: target
			filter: filter
			body:   body
		}
	}
	p.expect(.assign, 'assignment operator')!
	mut expr := p.parse_expr()!
	if p.skip(.comma)! {
		span := p.stream.current_span()
		mut items := [expr]
		for {
			if p.matches(.block_end)! {
				break
			}
			items << p.parse_expr()!
			if !p.skip(.comma)! {
				break
			}
		}
		expr = ListExpr{
			items: items
			span:  p.stream.expand_span(span)
		}
	}
	return SetStmt{
		target: target
		expr:   expr
	}
}

fn (mut p Parser) parse_block() !BlockStmt {
	if p.in_macro {
		return syntax_err('block tags in macros are not allowed')
	}
	old_in_loop := p.in_loop
	p.in_loop = false
	tok_p := p.stream.next()!
	if !tok_p.ok {
		return unexpected_eof('identifier')
	}
	tok := tok_p.tok
	if tok.token.kind != .ident {
		return unexpected(tok.token.describe(), 'identifier')
	}
	name := tok.token.text
	if p.matches_ident('scoped')! {
		p.stream.next()!
	}
	mut required := false
	if p.matches_ident('required')! {
		p.stream.next()!
		required = true
	}
	if name in p.blocks {
		return syntax_err("block '${name}' defined twice")
	}
	p.blocks[name] = true
	p.expect(.block_end, 'end of block')!
	body := p.subparse(fn (t Token) bool {
		return t.kind == .ident && t.text == 'endblock'
	})!
	p.stream.next()!
	if required {
		for stmt in body {
			if stmt is EmitRawStmt {
				if trim(stmt.raw).len == 0 {
					continue
				}
			}
			return syntax_err('Required blocks can only contain comments or whitespace')
		}
	}
	cur := p.stream.peek()!
	if cur.ok && cur.tok.token.kind == .ident {
		if cur.tok.token.text != name {
			return syntax_err('mismatching name on block. Got `${cur.tok.token.text}`, expected `${name}`')
		}
		p.stream.next()!
	}
	p.in_loop = old_in_loop
	return BlockStmt{
		name:     name
		required: required
		body:     body
	}
}

fn (mut p Parser) parse_auto_escape() !AutoEscapeStmt {
	enabled := p.parse_expr()!
	p.expect(.block_end, 'end of block')!
	body := p.subparse(fn (t Token) bool {
		return t.kind == .ident && t.text == 'endautoescape'
	})!
	p.stream.next()!
	return AutoEscapeStmt{
		enabled: enabled
		body:    body
	}
}

fn (mut p Parser) parse_filter_chain() !Expr {
	mut filter := ?Expr(none)
	for !p.matches(.block_end)! {
		if filter != none {
			p.expect(.pipe, '`|`')!
		}
		name, span := p.parse_filter_test_name()!
		args := if p.matches(.paren_open)! { p.parse_args()! } else { []CallArg{} }
		filter = FilterExpr{
			name: name
			expr: if x := filter { ?&Expr(bx(x)) } else { ?&Expr(none) }
			args: args
			span: p.stream.expand_span(span)
		}
	}
	return filter or { syntax_err('expected a filter') }
}

fn (mut p Parser) parse_filter_block() !FilterBlockStmt {
	filter := p.parse_filter_chain()!
	p.expect(.block_end, 'end of block')!
	body := p.subparse(fn (t Token) bool {
		return t.kind == .ident && t.text == 'endfilter'
	})!
	p.stream.next()!
	return FilterBlockStmt{
		filter: filter
		body:   body
	}
}

fn (mut p Parser) parse_include() !IncludeStmt {
	name := p.parse_expr()!
	skipped_context := p.skip_context_marker()!
	mut ignore_missing := false
	if p.skip_ident('ignore')! {
		p.expect_ident('missing', 'missing keyword')!
		if !skipped_context {
			p.skip_context_marker()!
		}
		ignore_missing = true
	}
	return IncludeStmt{
		name:           name
		ignore_missing: ignore_missing
	}
}

fn (mut p Parser) parse_import() !ImportStmt {
	expr := p.parse_expr()!
	p.expect_ident('as', 'as')!
	name := p.parse_expr()!
	p.skip_context_marker()!
	return ImportStmt{
		expr: expr
		name: name
	}
}

fn (mut p Parser) parse_from_import() !FromImportStmt {
	expr := p.parse_expr()!
	mut names := []ImportName{}
	p.expect_ident('import', 'import')!
	for {
		if p.skip_context_marker()! || p.matches(.block_end)! {
			break
		}
		if names.len > 0 {
			p.expect(.comma, '`,`')!
		}
		if p.skip_context_marker()! || p.matches(.block_end)! {
			break
		}
		name := p.parse_assign_name(false)!
		alias := if p.skip_ident('as')! { ?Expr(p.parse_assign_name(false)!) } else { ?Expr(none) }
		names << ImportName{name, alias}
	}
	return FromImportStmt{
		expr:  expr
		names: names
	}
}

fn (mut p Parser) skip_context_marker() !bool {
	if p.matches_ident('with')! || p.matches_ident('without')! {
		p.stream.next()!
		p.expect_ident('context', 'context')!
		return true
	}
	return false
}

fn (mut p Parser) parse_macro_args_and_defaults(mut args []Expr, mut defaults []Expr) ! {
	for {
		if p.skip(.paren_close)! {
			break
		}
		if args.len > 0 {
			p.expect(.comma, '`,`')!
			if p.skip(.paren_close)! {
				break
			}
		}
		args << p.parse_assign_name(false)!
		if p.skip(.assign)! {
			defaults << p.parse_expr()!
		} else if defaults.len > 0 {
			p.expect(.assign, '`=`')!
		}
	}
}

fn (mut p Parser) parse_macro_or_call_block_body(args []Expr, defaults []Expr, name ?string) !MacroStmt {
	p.expect(.block_end, 'end of block')!
	old_in_loop := p.in_loop
	old_in_macro := p.in_macro
	p.in_loop = false
	p.in_macro = true
	is_macro := name != none
	body := p.subparse(fn [is_macro] (t Token) bool {
		if t.kind != .ident {
			return false
		}
		return (t.text == 'endmacro' && is_macro) || (t.text == 'endcall' && !is_macro)
	})!
	p.in_macro = old_in_macro
	p.in_loop = old_in_loop
	p.stream.next()!
	return MacroStmt{
		name:     name or { 'caller' }
		args:     args
		defaults: defaults
		body:     body
	}
}

fn (mut p Parser) parse_macro() !MacroStmt {
	tok_p := p.stream.next()!
	if !tok_p.ok {
		return unexpected_eof('identifier')
	}
	tok := tok_p.tok
	if tok.token.kind != .ident {
		return unexpected(tok.token.describe(), 'identifier')
	}
	p.expect(.paren_open, '`(`')!
	mut args := []Expr{}
	mut defaults := []Expr{}
	p.parse_macro_args_and_defaults(mut args, mut defaults)!
	return p.parse_macro_or_call_block_body(args, defaults, tok.token.text)
}

fn (mut p Parser) parse_call_block() !CallBlockStmt {
	span := p.stream.last_span
	mut args := []Expr{}
	mut defaults := []Expr{}
	if p.skip(.paren_open)! {
		p.parse_macro_args_and_defaults(mut args, mut defaults)!
	}
	expr := p.parse_expr()!
	call := if expr is CallExpr {
		expr
	} else {
		return syntax_err('expected call expression in call block, got ${expr.description()}')
	}
	decl := p.parse_macro_or_call_block_body(args, defaults, none)!
	return CallBlockStmt{
		call:       call
		macro_decl: MacroStmt{
			...decl
			span: p.stream.expand_span(span)
		}
	}
}

fn (mut p Parser) parse_do() !CallExpr {
	expr := p.parse_expr()!
	if expr is CallExpr {
		return expr
	}
	return syntax_err('expected call expression in call block, got ${expr.description()}')
}

fn (mut p Parser) subparse(end_check fn (t Token) bool) ![]Stmt {
	mut rv := []Stmt{}
	for {
		n := p.stream.next()!
		if !n.ok {
			break
		}
		tok := n.tok
		match tok.token.kind {
			.template_data {
				rv << EmitRawStmt{
					raw:  tok.token.text
					span: tok.span
				}
			}
			.variable_start {
				expr := p.parse_expr()!
				rv << EmitExprStmt{
					expr: expr
					span: p.stream.expand_span(tok.span)
				}
				p.expect(.variable_end, 'end of variable block')!
			}
			.block_start {
				peeked := p.stream.peek()!
				if !peeked.ok {
					return syntax_err('unexpected end of input, expected keyword')
				}
				cur := peeked.tok
				if end_check(cur.token) {
					return rv
				}
				p.subparse_stmt(mut rv)!
			}
			else {
				panic('lexer produced garbage')
			}
		}
	}
	return rv
}

// subparse_stmt adds a statement and its block's end.
@[noinline]
fn (mut p Parser) subparse_stmt(mut rv []Stmt) ! {
	s := p.parse_stmt()!
	rv << *s
	p.expect(.block_end, 'end of block')!
}

// parse parses a template.
pub fn parse(source string, filename string, syntax SyntaxConfig, ws WhitespaceConfig) !Stmt {
	return parse_with(source, filename, ParseConfig{
		syntax: syntax
		ws:     ws
	})
}

// ParseConfig is how templates are read: their syntax, whitespace, and
// whether identifiers may be Unicode.
struct ParseConfig {
	syntax  SyntaxConfig
	ws      WhitespaceConfig
	unicode bool
}

fn parse_with(source string, filename string, cfg ParseConfig) !Stmt {
	mut p := new_parser(source, filename, false, cfg)
	return p.parse()
}

// parse_expr parses an expression on its own.
pub fn parse_expr(source string) !Expr {
	return parse_expr_with(source, false)
}

fn parse_expr_with(source string, unicode bool) !Expr {
	mut p := new_parser(source, '<expression>', true, ParseConfig{
		unicode: unicode
	})
	return p.parse_standalone_expr()
}
