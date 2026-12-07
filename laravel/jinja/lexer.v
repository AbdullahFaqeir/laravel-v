module jinja

import math.big
import strconv

// TokenKind is the kind of a template token, as MiniJinja's Token.
pub enum TokenKind {
	template_data
	variable_start
	variable_end
	block_start
	block_end
	ident
	str
	int
	int128
	float
	plus
	minus
	mul
	div
	floor_div
	pow
	mod
	dot
	comma
	colon
	tilde
	assign
	pipe
	eq
	ne
	gt
	gte
	lt
	lte
	bracket_open
	bracket_close
	paren_open
	paren_close
	brace_open
	brace_close
}

// Token is a token of a template. A string token keeps whether it had
// escapes (Rust's String, not Str); an int128 keeps its decimal digits.
pub struct Token {
pub:
	kind    TokenKind
	text    string
	escaped bool
	int     u64
	float   f64
}

// Span is where a token is: lines from 1, columns from 0, byte offsets.
pub struct Span {
pub mut:
	start_line   int
	start_col    int
	start_offset int
	end_line     int
	end_col      int
	end_offset   int
}

// describe is the token as an error message names it.
pub fn (t Token) describe() string {
	return match t.kind {
		.template_data { 'template-data' }
		.variable_start { 'start of variable block' }
		.variable_end { 'end of variable block' }
		.block_start { 'start of block' }
		.block_end { 'end of block' }
		.ident { 'identifier' }
		.str { 'string' }
		.int, .int128 { 'integer' }
		.float { 'float' }
		.plus { '`+`' }
		.minus { '`-`' }
		.mul { '`*`' }
		.div { '`/`' }
		.floor_div { '`//`' }
		.pow { '`**`' }
		.mod { '`%`' }
		.dot { '`.`' }
		.comma { '`,`' }
		.colon { '`:`' }
		.tilde { '`~`' }
		.assign { '`=`' }
		.pipe { '`|`' }
		.eq { '`==`' }
		.ne { '`!=`' }
		.gt { '`>`' }
		.gte { '`>=`' }
		.lt { '`<`' }
		.lte { '`<=`' }
		.bracket_open { '`[`' }
		.bracket_close { '`]`' }
		.paren_open { '`(`' }
		.paren_close { '`)`' }
		.brace_open { '`{`' }
		.brace_close { '`}`' }
	}
}

// debug is the token as Rust's Debug writes it, as the lexer's snapshots
// do.
pub fn (t Token) debug() string {
	return match t.kind {
		.template_data { 'TemplateData(${debug_str(t.text)})' }
		.variable_start { 'VariableStart' }
		.variable_end { 'VariableEnd' }
		.block_start { 'BlockStart' }
		.block_end { 'BlockEnd' }
		.ident { 'Ident(${debug_str(t.text)})' }
		.str { if t.escaped { 'String(${debug_str(t.text)})' } else { 'Str(${debug_str(t.text)})' } }
		.int { 'Int(${t.int})' }
		.int128 { 'Int128(${t.text})' }
		.float { 'Float(${f64_debug(t.float)})' }
		.plus { 'Plus' }
		.minus { 'Minus' }
		.mul { 'Mul' }
		.div { 'Div' }
		.floor_div { 'FloorDiv' }
		.pow { 'Pow' }
		.mod { 'Mod' }
		.dot { 'Dot' }
		.comma { 'Comma' }
		.colon { 'Colon' }
		.tilde { 'Tilde' }
		.assign { 'Assign' }
		.pipe { 'Pipe' }
		.eq { 'Eq' }
		.ne { 'Ne' }
		.gt { 'Gt' }
		.gte { 'Gte' }
		.lt { 'Lt' }
		.lte { 'Lte' }
		.bracket_open { 'BracketOpen' }
		.bracket_close { 'BracketClose' }
		.paren_open { 'ParenOpen' }
		.paren_close { 'ParenClose' }
		.brace_open { 'BraceOpen' }
		.brace_close { 'BraceClose' }
	}
}

// WhitespaceConfig controls whitespace, as MiniJinja's.
pub struct WhitespaceConfig {
pub mut:
	keep_trailing_newline bool
	lstrip_blocks         bool
	trim_blocks           bool
}

enum LexerState {
	template
	variable
	block
	line_statement
}

enum StartMarker {
	variable
	block
	comment
	line_statement
	line_comment
}

enum Whitespace {
	default
	preserve
	remove
}

fn whitespace_of(s string, i int) Whitespace {
	if i < 0 || i >= s.len {
		return .default
	}
	return match s[i] {
		`-` { .remove }
		`+` { .preserve }
		else { .default }
	}
}

fn (w Whitespace) len() int {
	return if w == .default { 0 } else { 1 }
}

// Found is a start marker found in the source.
struct Found {
	start  int
	marker StartMarker
	len    int
	ws     Whitespace
}

fn find_start_marker(s string, offset int, syntax SyntaxConfig) ?Found {
	if syntax.patterns.len > 0 {
		return find_start_marker_custom(s, offset, syntax)
	}
	mut i := offset
	for {
		idx := index_byte_from(s, `{`, i)
		if idx < 0 {
			return none
		}
		if idx + 1 >= s.len {
			return none
		}
		marker := match s[idx + 1] {
			`{` {
				StartMarker.variable
			}
			`%` {
				StartMarker.block
			}
			`#` {
				StartMarker.comment
			}
			else {
				i = idx + 1
				continue
			}
		}
		ws := whitespace_of(s, idx + 2)
		return Found{idx - offset, marker, 2 + ws.len(), ws}
	}
	return none
}

fn index_byte_from(s string, b u8, from int) int {
	for i in from .. s.len {
		if s[i] == b {
			return i
		}
	}
	return -1
}

fn lex_identifier(s string, unicode bool) int {
	if unicode {
		return lex_identifier_unicode(s)
	}
	mut n := 0
	for i, c in s.bytes() {
		ok := if c == `_` {
			true
		} else if i == 0 {
			c.is_letter()
		} else {
			c.is_letter() || c.is_digit()
		}
		if !ok {
			break
		}
		n++
	}
	return n
}

fn is_nl(r rune) bool {
	return r == `\r` || r == `\n`
}

// lstrip_block removes the spaces before a block at the start of a line.
fn lstrip_block(s string) string {
	mut end := s.len
	for end > 0 {
		start := rune_start_before(s, end)
		r, _ := decode_rune(s, start)
		if !(is_whitespace(r) && !is_nl(r)) {
			break
		}
		end = start
	}
	trimmed := s[..end]
	if trimmed.len == 0 || trimmed[trimmed.len - 1] == `\n` {
		return trimmed
	}
	return s
}

fn should_lstrip_block(flag bool, marker StartMarker, prefix string) bool {
	if flag && marker != .variable {
		for r in prefix.runes().reverse() {
			if is_nl(r) {
				return true
			} else if !is_whitespace(r) {
				return false
			}
		}
		return true
	}
	return marker == .line_statement || marker == .line_comment
}

// skip_nl skips a newline as MiniJinja's: \n then \r, and reports
// whether there was one or the input ended.
fn skip_nl(rest string) (bool, int) {
	mut skip := 0
	mut was_nl := false
	if skip < rest.len && rest[skip] == `\n` {
		skip++
		was_nl = true
	}
	if skip < rest.len && rest[skip] == `\r` {
		skip++
		was_nl = true
	}
	return was_nl || skip == rest.len, skip
}

// skip_basic_tag recognizes `name %}` (for raw and endraw), returning how
// far it reaches and its closing whitespace control.
fn skip_basic_tag(block_str string, name string, block_end string, skip_ws_control bool) ?(int, Whitespace) {
	mut ptr := block_str
	if skip_ws_control && ptr.len > 0 && (ptr[0] == `-` || ptr[0] == `+`) {
		ptr = ptr[1..]
	}
	for ptr.len > 0 && is_ascii_whitespace(ptr[0]) {
		ptr = ptr[1..]
	}
	if !ptr.starts_with(name) {
		return none
	}
	ptr = ptr[name.len..]
	for ptr.len > 0 && is_ascii_whitespace(ptr[0]) {
		ptr = ptr[1..]
	}
	mut ws := Whitespace.default
	if ptr.starts_with('-') {
		ptr = ptr[1..]
		ws = .remove
	} else if ptr.starts_with('+') {
		ptr = ptr[1..]
		ws = .preserve
	}
	if !ptr.starts_with(block_end) {
		return none
	}
	ptr = ptr[block_end.len..]
	return block_str.len - ptr.len, ws
}

// Tokenizer tokenizes a template, as MiniJinja's.
pub struct Tokenizer {
	source   string
	filename string
	ws       WhitespaceConfig
	syntax   SyntaxConfig
mut:
	unicode                 bool
	stack                   []LexerState
	current_line            int = 1
	current_col             int
	current_offset          int
	trim_leading_whitespace bool
	pending                 ?Found
	paren_balance           int
}

// new_tokenizer returns a tokenizer of input, which starts in an
// expression when in_expr is true.
pub fn new_tokenizer(input string, filename string, in_expr bool, syntax SyntaxConfig, ws WhitespaceConfig) Tokenizer {
	mut source := input
	if !ws.keep_trailing_newline {
		if source.ends_with('\n') {
			source = source[..source.len - 1]
		}
		if source.ends_with('\r') {
			source = source[..source.len - 1]
		}
	}
	return Tokenizer{
		source:   source
		filename: filename
		ws:       ws
		syntax:   syntax
		stack:    [if in_expr { LexerState.variable } else { LexerState.template }]
	}
}

// TokenAt is a token with its span; none at the end.
pub struct TokenAt {
pub:
	token Token
	span  Span
}

// Step is what one step of the tokenizer found: a token, or nothing yet.
struct Step {
	found bool
	at    TokenAt
}

const nothing = Step{}

fn found(at TokenAt) Step {
	return Step{true, at}
}

// next_token returns the next token, and false at the end of the source.
pub fn (mut t Tokenizer) next_token() !(TokenAt, bool) {
	for {
		if t.current_offset >= t.source.len {
			// Line statements end at a newline, or here at the end.
			if t.stack.len > 0 && t.stack.last() == .line_statement {
				t.stack.pop()
				return TokenAt{Token{
					kind: .block_end
				}, t.span(t.loc())}, true
			}
			return TokenAt{}, false
		}
		if t.stack.len == 0 {
			panic('empty lexer stack')
		}
		step := match t.stack.last() {
			.template { t.tokenize_root()! }
			.block { t.tokenize_block_or_var(.block)! }
			.variable { t.tokenize_block_or_var(.variable)! }
			.line_statement { t.tokenize_block_or_var(.line_statement)! }
		}
		if step.found {
			return step.at, true
		}
	}
	return TokenAt{}, false
}

fn (t &Tokenizer) rest() string {
	return t.source[t.current_offset..]
}

fn (mut t Tokenizer) advance(n int) string {
	skipped := t.source[t.current_offset..t.current_offset + n]
	for r in skipped.runes() {
		if r == `\n` {
			t.current_line++
			t.current_col = 0
		} else {
			t.current_col++
		}
	}
	t.current_offset += n
	return skipped
}

struct Loc {
	line   int
	col    int
	offset int
}

fn (t &Tokenizer) loc() Loc {
	return Loc{t.current_line, t.current_col, t.current_offset}
}

fn (t &Tokenizer) span(l Loc) Span {
	return Span{
		start_line:   l.line
		start_col:    l.col
		start_offset: l.offset
		end_line:     t.current_line
		end_col:      t.current_col
		end_offset:   t.current_offset
	}
}

fn (t &Tokenizer) syntax_error(msg string) TemplateError {
	mut span := t.span(t.loc())
	if span.start_col == span.end_col {
		span.end_col++
		span.end_offset++
	}
	mut err := new_error(.syntax_error, msg)
	err.set_filename_and_span(t.filename, span)
	return err
}

enum NumState {
	radix_integer
	integer
	fraction
	exponent
	exponent_sign
}

fn (mut t Tokenizer) eat_number() !TokenAt {
	old := t.loc()
	rest := t.rest()
	radix := if rest.len >= 2 {
		match rest[..2] {
			'0b', '0B' { 2 }
			'0o', '0O' { 8 }
			'0x', '0X' { 16 }
			else { 10 }
		}
	} else {
		10
	}
	mut state := NumState.integer
	if radix != 10 {
		t.advance(2)
		state = .radix_integer
	}
	bytes := t.rest()
	mut num_len := 0
	for num_len < bytes.len && bytes[num_len].is_digit() {
		num_len++
	}
	mut has_underscore := false
	for num_len < bytes.len {
		c := bytes[num_len]
		if c == `.` && state == .integer {
			is_exp := num_len + 1 < bytes.len && (bytes[num_len + 1] == `e`
				|| bytes[num_len + 1] == `E`) && num_len + 2 < bytes.len
				&& (bytes[num_len + 2] == `+` || bytes[num_len + 2] == `-`
				|| bytes[num_len + 2].is_digit())
			if !is_exp && lex_identifier(bytes[num_len + 1..], t.unicode) > 0 {
				break
			}
			state = .fraction
		} else if (c == `E` || c == `e`) && (state == .integer || state == .fraction) {
			state = .exponent
		} else if (c == `+` || c == `-`) && state == .exponent {
			state = .exponent_sign
		} else if c.is_digit() && state == .exponent {
			state = .exponent_sign
		} else if c.is_digit() {
		} else if ((c >= `a` && c <= `f`) || (c >= `A` && c <= `F`)) && state == .radix_integer
			&& radix == 16 {
		} else if c == `_` {
			has_underscore = true
		} else {
			break
		}
		num_len++
	}
	is_float := state != .integer && state != .radix_integer
	mut num := t.advance(num_len)
	if has_underscore {
		if num.ends_with('_') {
			return t.syntax_error("'_' may not occur at end of number")
		}
		num = num.replace('_', '')
	}
	if is_float {
		f := parse_rust_float(num) or { return t.syntax_error('invalid float') }
		return TokenAt{Token{
			kind:  .float
			float: f
		}, t.span(old)}
	}
	if v := parse_uint(num, radix, 64) {
		return TokenAt{Token{
			kind: .int
			int:  v
		}, t.span(old)}
	}
	digits := parse_u128_decimal(num, radix) or {
		return t.syntax_error('invalid integer (too large)')
	}
	return TokenAt{Token{
		kind: .int128
		text: digits
	}, t.span(old)}
}

// parse_rust_float reads a float as Rust's str::parse::<f64>: decimal
// digits with an optional fraction and exponent, no sign checks beyond
// that.
fn parse_rust_float(s string) ?f64 {
	if s.len == 0 {
		return none
	}
	mut i := 0
	mut digits := 0
	for i < s.len && s[i].is_digit() {
		i++
		digits++
	}
	if i < s.len && s[i] == `.` {
		i++
		for i < s.len && s[i].is_digit() {
			i++
			digits++
		}
	}
	if digits == 0 {
		return none
	}
	if i < s.len && (s[i] == `e` || s[i] == `E`) {
		i++
		if i < s.len && (s[i] == `+` || s[i] == `-`) {
			i++
		}
		mut exp_digits := 0
		for i < s.len && s[i].is_digit() {
			i++
			exp_digits++
		}
		if exp_digits == 0 {
			return none
		}
	}
	if i != s.len {
		return none
	}
	return strconv.atof64(s) or { return none }
}

// parse_uint reads digits in a radix as an unsigned number of bits, as
// Rust's from_str_radix: no sign, no empty string.
fn parse_uint(s string, radix int, bits int) ?u64 {
	if s.len == 0 {
		return none
	}
	mut v := u64(0)
	max := if bits == 64 { u64(0xffffffffffffffff) } else { (u64(1) << bits) - 1 }
	for c in s.bytes() {
		d := digit_value(c) or { return none }
		if d >= radix {
			return none
		}
		if v > (max - u64(d)) / u64(radix) {
			return none
		}
		v = v * u64(radix) + u64(d)
	}
	return v
}

fn digit_value(c u8) ?int {
	if c >= `0` && c <= `9` {
		return int(c - `0`)
	}
	if c >= `a` && c <= `z` {
		return int(c - `a`) + 10
	}
	if c >= `A` && c <= `Z` {
		return int(c - `A`) + 10
	}
	return none
}

const u128_max = big.integer_from_string('340282366920938463463374607431768211455') or { panic(err) }

// parse_u128_decimal reads digits in a radix as a u128 and returns its
// decimal digits, or none when it doesn't fit.
fn parse_u128_decimal(s string, radix int) ?string {
	if s.len == 0 {
		return none
	}
	mut v := big.zero_int
	r := big.integer_from_int(radix)
	for c in s.bytes() {
		d := digit_value(c) or { return none }
		if d >= radix {
			return none
		}
		v = v * r + big.integer_from_int(d)
		if v > u128_max {
			return none
		}
	}
	return v.str()
}

fn (mut t Tokenizer) eat_identifier() !TokenAt {
	n := lex_identifier(t.rest(), t.unicode)
	if n > 0 {
		old := t.loc()
		ident := t.advance(n)
		return TokenAt{Token{
			kind: .ident
			text: ident
		}, t.span(old)}
	}
	return t.syntax_error('unexpected character')
}

fn (mut t Tokenizer) eat_string(delim u8) !TokenAt {
	old := t.loc()
	rest := t.rest()
	mut escaped := false
	mut has_escapes := false
	mut str_len := 0
	for i := 1; i < rest.len; i++ {
		c := rest[i]
		if escaped {
			escaped = false
		} else if c == `\\` {
			escaped = true
			has_escapes = true
		} else if c == delim {
			break
		}
		str_len++
	}
	if escaped || str_len + 1 >= rest.len || rest[str_len + 1] != delim {
		t.advance(str_len + 1)
		return t.syntax_error('unexpected end of string')
	}
	s := t.advance(str_len + 2)
	inner := s[1..s.len - 1]
	if has_escapes {
		unescaped := unescape(inner) or {
			mut e := as_template_error(err)
			return e
		}
		return TokenAt{Token{
			kind:    .str
			text:    unescaped
			escaped: true
		}, t.span(old)}
	}
	return TokenAt{Token{
		kind: .str
		text: inner
	}, t.span(old)}
}

fn (mut t Tokenizer) skip_whitespace() {
	rest := t.rest()
	mut n := 0
	for n < rest.len {
		r, size := decode_rune(rest, n)
		if !is_whitespace(r) {
			break
		}
		n += size
	}
	if n > 0 {
		t.advance(n)
	}
}

fn (mut t Tokenizer) skip_newline_if_trim_blocks() {
	if t.ws.trim_blocks {
		if t.current_offset < t.source.len && t.source[t.current_offset] == `\r` {
			t.advance(1)
		}
		if t.current_offset < t.source.len && t.source[t.current_offset] == `\n` {
			t.advance(1)
		}
	}
}

fn (mut t Tokenizer) handle_tail_ws(ws Whitespace) {
	match ws {
		.preserve {}
		.default { t.skip_newline_if_trim_blocks() }
		.remove { t.trim_leading_whitespace = true }
	}
}

fn (mut t Tokenizer) tokenize_root() !Step {
	if pending := t.pending {
		t.pending = none
		return t.handle_start_marker(pending.marker, pending.len)
	}
	if t.trim_leading_whitespace {
		t.trim_leading_whitespace = false
		t.skip_whitespace()
	}
	old := t.loc()
	mut lead := ''
	mut span := Span{}
	if found := find_start_marker(t.source, t.current_offset, t.syntax) {
		t.pending = found
		start := found.start
		if found.ws == .default && should_lstrip_block(t.ws.lstrip_blocks, found.marker,
			t.source[..t.current_offset + start]) {
			peeked := t.rest()[..start]
			trimmed := lstrip_block(peeked)
			lead = t.advance(trimmed.len)
			span = t.span(old)
			t.advance(peeked.len - trimmed.len)
		} else if found.ws == .remove {
			peeked := t.rest()[..start]
			trimmed := trim_end(peeked)
			lead = t.advance(trimmed.len)
			span = t.span(old)
			t.advance(peeked.len - trimmed.len)
		} else {
			lead = t.advance(start)
			span = t.span(old)
		}
	} else {
		lead = t.advance(t.rest().len)
		span = t.span(old)
	}
	if lead.len == 0 {
		return nothing
	}
	return found(TokenAt{Token{
		kind: .template_data
		text: lead
	}, span})
}

fn (mut t Tokenizer) handle_start_marker(marker StartMarker, skip int) !Step {
	match marker {
		.comment {
			rest := t.rest()
			comment_end := t.syntax.comment_end
			end := rest[skip..].index(comment_end) or {
				t.advance(rest.len)
				return t.syntax_error('unexpected end of comment')
			}
			ws_at := if end > 0 { end - 1 } else { 0 }
			ws := whitespace_of(rest, ws_at + skip)
			t.advance(end + skip + comment_end.len)
			t.handle_tail_ws(ws)
			return nothing
		}
		.variable {
			old := t.loc()
			t.advance(skip)
			t.stack << .variable
			return found(TokenAt{Token{
				kind: .variable_start
			}, t.span(old)})
		}
		.block {
			if raw, ws_start := skip_basic_tag(t.rest()[skip..], 'raw', t.syntax.block_end,
				false)
			{
				t.advance(raw + skip)
				return t.handle_raw_tag(ws_start)
			}
			old := t.loc()
			t.advance(skip)
			t.stack << .block
			return found(TokenAt{Token{
				kind: .block_start
			}, t.span(old)})
		}
		.line_statement {
			old := t.loc()
			t.advance(skip)
			t.stack << .line_statement
			return found(TokenAt{Token{
				kind: .block_start
			}, t.span(old)})
		}
		.line_comment {
			rest := t.rest()
			mut comment_skip := 0
			for skip + comment_skip < rest.len && rest[skip + comment_skip] != `\r`
				&& rest[skip + comment_skip] != `\n` {
				comment_skip++
			}
			_, nl_skip := skip_nl(rest[skip + comment_skip..])
			t.advance(skip + comment_skip + nl_skip)
			return nothing
		}
	}
}

fn (mut t Tokenizer) handle_raw_tag(ws_start Whitespace) !Step {
	block_start := t.syntax.block_start
	block_end := t.syntax.block_end
	old := t.loc()
	mut ptr := 0
	for {
		rest := t.rest()
		block := rest[ptr..].index(block_start) or { break }
		ptr += block + block_start.len
		if endraw, ws_next := skip_basic_tag(rest[ptr..], 'endraw', block_end, true) {
			ws := whitespace_of(rest, ptr)
			end := ptr - block_start.len
			mut result := rest[..end]
			t.advance(end)
			span := t.span(old)
			t.advance(block_start.len + endraw)
			if ws_start == .default && t.ws.trim_blocks {
				if result.starts_with('\r') {
					result = result[1..]
				}
				if result.starts_with('\n') {
					result = result[1..]
				}
			} else if ws_start == .remove {
				result = trim_start(result)
			}
			if ws == .default && t.ws.lstrip_blocks {
				result = lstrip_block(result)
			} else if ws == .remove {
				result = trim_end(result)
			}
			t.handle_tail_ws(ws_next)
			return found(TokenAt{Token{
				kind: .template_data
				text: result
			}, span})
		}
	}
	t.advance(t.rest().len)
	return t.syntax_error('unexpected end of raw block')
}

fn (mut t Tokenizer) tokenize_block_or_var(sentinel LexerState) !Step {
	old := t.loc()
	rest := t.rest()
	// A line statement ends at the end of its line, outside brackets.
	if sentinel == .line_statement && t.paren_balance == 0 && t.syntax.line_statement_prefix != '' {
		mut skip := 0
		for skip < rest.len {
			r, size := decode_rune(rest, skip)
			if !(is_whitespace(r) && !is_nl(r)) {
				break
			}
			skip += size
		}
		was_nl, nl_skip := skip_nl(rest[skip..])
		if was_nl {
			t.advance(skip + nl_skip)
			t.stack.pop()
			return found(TokenAt{Token{
				kind: .block_end
			}, t.span(old)})
		}
	}
	variable := sentinel == .variable
	mut offset := 0
	for offset < rest.len && is_ascii_whitespace(rest[offset]) {
		offset++
	}
	if offset > 0 {
		t.advance(offset)
		return nothing
	}
	if t.paren_balance == 0 && sentinel != .line_statement {
		end := if variable { t.syntax.variable_end } else { t.syntax.block_end }
		if rest.len > 0 && (rest[0] == `-` || rest[0] == `+`) && rest[1..].starts_with(end) {
			t.stack.pop()
			was_minus := rest[0] == `-`
			t.advance(end.len + 1)
			span := t.span(old)
			if was_minus {
				t.trim_leading_whitespace = true
			}
			return found(TokenAt{Token{
				kind: if variable { TokenKind.variable_end } else { TokenKind.block_end }
			}, span})
		}
		if rest.starts_with(end) {
			t.stack.pop()
			t.advance(end.len)
			span := t.span(old)
			if !variable {
				t.skip_newline_if_trim_blocks()
			}
			return found(TokenAt{Token{
				kind: if variable { TokenKind.variable_end } else { TokenKind.block_end }
			}, span})
		}
	}
	if rest.len >= 2 {
		two := match rest[..2] {
			'//' { ?TokenKind(.floor_div) }
			'**' { ?TokenKind(.pow) }
			'==' { ?TokenKind(.eq) }
			'!=' { ?TokenKind(.ne) }
			'>=' { ?TokenKind(.gte) }
			'<=' { ?TokenKind(.lte) }
			else { ?TokenKind(none) }
		}
		if kind := two {
			t.advance(2)
			return found(TokenAt{Token{
				kind: kind
			}, t.span(old)})
		}
	}
	c := rest[0]
	mut kind := ?TokenKind(none)
	match c {
		`+` {
			kind = .plus
		}
		`-` {
			kind = .minus
		}
		`*` {
			kind = .mul
		}
		`/` {
			kind = .div
		}
		`%` {
			kind = .mod
		}
		`.` {
			kind = .dot
		}
		`,` {
			kind = .comma
		}
		`:` {
			kind = .colon
		}
		`~` {
			kind = .tilde
		}
		`|` {
			kind = .pipe
		}
		`=` {
			kind = .assign
		}
		`>` {
			kind = .gt
		}
		`<` {
			kind = .lt
		}
		`(` {
			t.paren_balance++
			kind = .paren_open
		}
		`)` {
			t.paren_balance--
			kind = .paren_close
		}
		`[` {
			t.paren_balance++
			kind = .bracket_open
		}
		`]` {
			t.paren_balance--
			kind = .bracket_close
		}
		`{` {
			t.paren_balance++
			kind = .brace_open
		}
		`}` {
			t.paren_balance--
			kind = .brace_close
		}
		`'` {
			return found(t.eat_string(`'`)!)
		}
		`"` {
			return found(t.eat_string(`"`)!)
		}
		else {
			if c.is_digit() {
				return found(t.eat_number()!)
			}
		}
	}
	if k := kind {
		t.advance(1)
		return found(TokenAt{Token{
			kind: k
		}, t.span(old)})
	}
	return found(t.eat_identifier()!)
}

// tokenize returns all of a source's tokens, for tests.
pub fn tokenize(input string, in_expr bool, syntax SyntaxConfig, ws WhitespaceConfig) ![]TokenAt {
	mut t := new_tokenizer(input, '<string>', in_expr, syntax, ws)
	mut out := []TokenAt{}
	for {
		tok, ok := t.next_token()!
		if !ok {
			break
		}
		out << tok
	}
	return out
}

// unescape reads a string literal's escapes, as MiniJinja's.
fn unescape(s string) !string {
	mut out := []u8{}
	mut pending_surrogate := u16(0)
	runes := s.runes()
	mut i := 0
	for i < runes.len {
		c := runes[i]
		i++
		if c != `\\` {
			if pending_surrogate != 0 {
				return error_of(.bad_escape)
			}
			out << c.bytes()
			continue
		}
		if i >= runes.len {
			return error_of(.bad_escape)
		}
		d := runes[i]
		i++
		mut ch := ?rune(none)
		match d {
			`"`, `\\`, `/`, `'` {
				ch = d
			}
			`b` {
				ch = rune(0x08)
			}
			`f` {
				ch = rune(0x0c)
			}
			`n` {
				ch = `\n`
			}
			`r` {
				ch = `\r`
			}
			`t` {
				ch = `\t`
			}
			`u` {
				mut hex := []rune{}
				for _ in 0 .. 4 {
					if i < runes.len {
						hex << runes[i]
						i++
					} else {
						hex << rune(0)
					}
				}
				val := u16(parse_uint(plus_stripped(hex.string()), 16, 16) or {
					return error_of(.bad_escape)
				})
				is_surrogate := val >= 0xd800 && val <= 0xdfff
				if pending_surrogate == 0 && !is_surrogate {
					out << rune(val).bytes()
				} else if !is_surrogate {
					return error_of(.bad_escape)
				} else if pending_surrogate == 0 {
					pending_surrogate = val
				} else {
					prev := pending_surrogate
					if prev >= 0xd800 && prev <= 0xdbff && val >= 0xdc00 && val <= 0xdfff {
						code := 0x10000 + ((u32(prev) - 0xd800) << 10) + (u32(val) - 0xdc00)
						out << rune(code).bytes()
						pending_surrogate = 0
					} else {
						return error_of(.bad_escape)
					}
				}
				continue
			}
			`x` {
				if i + 2 > runes.len {
					return error_of(.bad_escape)
				}
				hex := runes[i..i + 2].string()
				i += 2
				val := parse_uint(plus_stripped(hex), 16, 8) or { return error_of(.bad_escape) }
				ch = rune(val)
			}
			else {
				if d >= `0` && d <= `7` {
					mut oct := [d]
					for _ in 0 .. 2 {
						if i < runes.len && runes[i] >= `0` && runes[i] <= `7` {
							oct << runes[i]
							i++
						} else {
							break
						}
					}
					val := parse_uint(oct.string(), 8, 8) or { return error_of(.bad_escape) }
					ch = rune(val)
				} else {
					if pending_surrogate != 0 {
						return error_of(.bad_escape)
					}
					out << `\\`
					out << d.bytes()
					continue
				}
			}
		}
		if r := ch {
			if pending_surrogate != 0 {
				return error_of(.bad_escape)
			}
			out << r.bytes()
		}
	}
	if pending_surrogate != 0 {
		return error_of(.bad_escape)
	}
	return out.bytestr()
}

// plus_stripped drops one leading +, which Rust's from_str_radix accepts
// before the digits.
fn plus_stripped(s string) string {
	if s.len > 1 && s[0] == `+` {
		return s[1..]
	}
	return s
}
