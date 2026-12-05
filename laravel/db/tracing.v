module db

// The names a trace gives a statement: its operation, such as SELECT, and
// the table it works on, read from its SQL as the Go port's db/tracing.go
// reads them, and its SQL with every literal replaced by ?, as the Go
// port's internal/telemetry does, so a span never holds a value.

// span_name names a statement's span: `SELECT orders`, the operation
// alone, or the database's system name.
pub fn span_name(operation string, collection string, system string) string {
	if operation != '' && collection != '' {
		return operation + ' ' + collection
	}
	return if operation != '' { operation } else { system }
}

// system is the dialect's name in a trace: postgresql, mysql, mariadb or
// sqlite.
pub fn (d Dialect) system() string {
	return if d == .postgres { 'postgresql' } else { d.str() }
}

// double_quoted_strings reports whether the dialect reads "..." as a
// string, as MySQL and MariaDB do.
pub fn (d Dialect) double_quoted_strings() bool {
	return d in [.mysql, .mariadb]
}

// statement_target returns a statement's operation, such as SELECT, and
// the table it works on, such as orders. The table is empty when the
// statement has no one table, as for select 1, commit or a subquery in
// from.
pub fn statement_target(query string) (string, string) {
	mut s := SqlScanner{
		src: query
	}
	mut tok := s.next()
	for tok.kind == .lparen {
		tok = s.next()
	}
	if tok.kind != .word || !is_ascii_alpha(tok.text) {
		return '', ''
	}
	op := tok.text.to_upper()
	if op == 'WITH' {
		main_op, main_table, ok := parse_cte(mut s)
		if ok {
			return main_op, main_table
		}
		return 'WITH', ''
	}
	return op, parse_table_for_op(op, mut s)
}

// parse_cte reads a with clause's common table expressions and returns
// the statement after them, or false when it can't read them.
fn parse_cte(mut s SqlScanner) (string, string, bool) {
	mut tok := s.next()
	if tok.is_keyword('RECURSIVE') {
		tok = s.next()
	}
	for {
		if tok.kind != .word && tok.kind != .ident {
			return '', '', false
		}
		tok = s.next()
		if tok.kind == .lparen {
			if !s.skip_balanced_parens() {
				return '', '', false
			}
			tok = s.next()
		}
		if !tok.is_keyword('AS') {
			return '', '', false
		}
		tok = s.next()
		if tok.is_keyword('NOT') {
			tok = s.next()
		}
		if tok.is_keyword('MATERIALIZED') {
			tok = s.next()
		}
		if tok.kind != .lparen || !s.skip_balanced_parens() {
			return '', '', false
		}
		tok = s.next()
		if tok.kind != .comma {
			break
		}
		tok = s.next()
	}
	if tok.kind != .word || !is_ascii_alpha(tok.text) {
		return '', '', false
	}
	op := tok.text.to_upper()
	return op, parse_table_for_op(op, mut s), true
}

fn parse_table_for_op(op string, mut s SqlScanner) string {
	match op {
		'SELECT', 'DELETE' {
			return s.find_table_after_from()
		}
		'INSERT', 'REPLACE' {
			for {
				tok := s.next()
				if tok.kind == .eof || tok.kind == .semicolon {
					return ''
				} else if tok.is_keyword('INTO') {
					return s.read_table(s.next())
				} else if tok.is_keyword('OR') {
					// a conflict clause such as IGNORE or REPLACE
					s.next()
				} else if tok.is_keyword('IGNORE') || tok.is_keyword('LOW_PRIORITY')
					|| tok.is_keyword('DELAYED') || tok.is_keyword('HIGH_PRIORITY') {
					continue
				} else {
					return s.read_table(tok)
				}
			}
		}
		'UPDATE' {
			for {
				tok := s.next()
				if tok.kind == .eof || tok.kind == .semicolon {
					return ''
				} else if tok.is_keyword('OR') {
					s.next()
				} else if tok.is_keyword('LOW_PRIORITY') || tok.is_keyword('IGNORE')
					|| tok.is_keyword('ONLY') {
					continue
				} else {
					return s.read_table(tok)
				}
			}
		}
		'MERGE' {
			mut tok := s.next()
			if tok.is_keyword('INTO') {
				tok = s.next()
			}
			if tok.is_keyword('ONLY') {
				tok = s.next()
			}
			return s.read_table(tok)
		}
		'TRUNCATE' {
			mut tok := s.next()
			if tok.is_keyword('TABLE') {
				tok = s.next()
			}
			if tok.is_keyword('ONLY') {
				tok = s.next()
			}
			return s.read_table(tok)
		}
		'CREATE', 'ALTER', 'DROP' {
			mut tok := s.next()
			for op == 'CREATE' && (tok.is_keyword('TEMP') || tok.is_keyword('TEMPORARY')
				|| tok.is_keyword('UNLOGGED') || tok.is_keyword('GLOBAL')
				|| tok.is_keyword('LOCAL')) {
				tok = s.next()
			}
			if !tok.is_keyword('TABLE') {
				return ''
			}
			tok = s.next()
			if tok.is_keyword('IF') {
				tok = s.next()
				if tok.is_keyword('NOT') {
					tok = s.next()
				}
				if !tok.is_keyword('EXISTS') {
					return ''
				}
				tok = s.next()
			}
			if tok.is_keyword('ONLY') {
				tok = s.next()
			}
			return s.read_table(tok)
		}
		else {
			return ''
		}
	}
	return ''
}

enum SqlTokenKind {
	eof
	word
	ident
	lparen
	rparen
	dot
	comma
	semicolon
	other
}

struct SqlToken {
	kind SqlTokenKind
	text string
}

fn (t SqlToken) is_keyword(kw string) bool {
	return t.kind == .word && t.text.to_upper() == kw
}

struct SqlScanner {
	src string
mut:
	pos int
}

fn (mut s SqlScanner) find_table_after_from() string {
	mut depth := 0
	for {
		tok := s.next()
		match tok.kind {
			.eof {
				return ''
			}
			.semicolon {
				if depth == 0 {
					return ''
				}
			}
			.lparen {
				depth++
			}
			.rparen {
				if depth > 0 {
					depth--
				}
			}
			.word {
				if depth == 0 && tok.text.to_upper() == 'FROM' {
					mut next := s.next()
					if next.is_keyword('ONLY') {
						next = s.next()
					}
					table := s.read_table(next)
					if table != '' && s.next().kind == .lparen {
						return ''
					}
					return table
				}
			}
			else {}
		}
	}
	return ''
}

fn (mut s SqlScanner) read_table(first SqlToken) string {
	if (first.kind != .word && first.kind != .ident) || first.text == '' {
		return ''
	}
	for keyword in ['LATERAL', 'SELECT', 'VALUES', 'WHERE', 'SET'] {
		if first.is_keyword(keyword) {
			return ''
		}
	}
	mut name := first.text
	for {
		saved := s.pos
		if s.next().kind != .dot {
			s.pos = saved
			return name
		}
		part := s.next()
		if (part.kind != .word && part.kind != .ident) || part.text == '' {
			s.pos = saved
			return name
		}
		name += '.' + part.text
	}
	return name
}

fn (mut s SqlScanner) skip_balanced_parens() bool {
	mut depth := 1
	for depth > 0 {
		tok := s.next()
		match tok.kind {
			.eof { return false }
			.lparen { depth++ }
			.rparen { depth-- }
			else {}
		}
	}
	return true
}

fn (mut s SqlScanner) next() SqlToken {
	for s.pos < s.src.len {
		c := s.src[s.pos]
		if c in [` `, `\t`, `\r`, `\n`] {
			s.pos++
			continue
		}
		if c == `-` && s.pos + 1 < s.src.len && s.src[s.pos + 1] == `-` {
			s.pos += 2
			for s.pos < s.src.len && s.src[s.pos] != `\n` {
				s.pos++
			}
			continue
		}
		if c == `/` && s.pos + 1 < s.src.len && s.src[s.pos + 1] == `*` {
			s.pos += 2
			for s.pos + 1 < s.src.len && !(s.src[s.pos] == `*` && s.src[s.pos + 1] == `/`) {
				s.pos++
			}
			if s.pos + 1 < s.src.len {
				s.pos += 2
			} else {
				s.pos = s.src.len
			}
			continue
		}
		match c {
			`(` {
				s.pos++
				return SqlToken{
					kind: .lparen
				}
			}
			`)` {
				s.pos++
				return SqlToken{
					kind: .rparen
				}
			}
			`.` {
				s.pos++
				return SqlToken{
					kind: .dot
				}
			}
			`,` {
				s.pos++
				return SqlToken{
					kind: .comma
				}
			}
			`;` {
				s.pos++
				return SqlToken{
					kind: .semicolon
				}
			}
			`'` {
				s.skip_quoted(`'`)
				return SqlToken{
					kind: .other
				}
			}
			`"`, `\`` {
				text, ok := s.read_quoted(c)
				if !ok {
					return SqlToken{
						kind: .other
					}
				}
				return SqlToken{
					kind: .ident
					text: text
				}
			}
			`[` {
				text, ok := s.read_quoted(`]`)
				if !ok {
					return SqlToken{
						kind: .other
					}
				}
				return SqlToken{
					kind: .ident
					text: text
				}
			}
			else {}
		}
		if is_word_start(c) {
			start := s.pos
			s.pos++
			for s.pos < s.src.len && is_word_continue(s.src[s.pos]) {
				s.pos++
			}
			return SqlToken{
				kind: .word
				text: s.src[start..s.pos]
			}
		}
		s.pos++
		return SqlToken{
			kind: .other
		}
	}
	return SqlToken{
		kind: .eof
	}
}

fn (mut s SqlScanner) skip_quoted(close u8) bool {
	s.pos++
	for s.pos < s.src.len {
		if s.src[s.pos] == close {
			s.pos++
			if s.pos < s.src.len && s.src[s.pos] == close {
				s.pos++
				continue
			}
			return true
		}
		s.pos++
	}
	return false
}

fn (mut s SqlScanner) read_quoted(close u8) (string, bool) {
	start := s.pos + 1
	if !s.skip_quoted(close) {
		return '', false
	}
	doubled := [close, close].bytestr()
	return s.src[start..s.pos - 1].replace(doubled, [close].bytestr()), true
}

fn is_ascii_alpha(s string) bool {
	if s == '' {
		return false
	}
	for c in s {
		if !((c >= `a` && c <= `z`) || (c >= `A` && c <= `Z`)) {
			return false
		}
	}
	return true
}

fn is_word_start(c u8) bool {
	return (c >= `a` && c <= `z`) || (c >= `A` && c <= `Z`) || c == `_`
}

fn is_word_continue(c u8) bool {
	return is_word_start(c) || (c >= `0` && c <= `9`) || c == `$`
}

// sanitize_sql returns a statement with each literal replaced by ?:
// quoted strings, PostgreSQL's E'…' and dollar-quoted strings included,
// numbers, and hex and binary literals. Placeholders, identifiers,
// keywords and comments stay as written. double_quoted reads "…" as a
// string, as MySQL does, rather than an identifier. It reports false when
// it can't read the statement, such as for an unterminated string, so a
// span leaves the statement out.
pub fn sanitize_sql(query string, double_quoted bool) (string, bool) {
	mut out := []u8{cap: query.len}
	mut i := 0
	for i < query.len {
		c := query[i]
		if c == `-` && query[i..].starts_with('--') {
			mut end := query[i..].index_u8(`\n`)
			if end < 0 {
				end = query.len - i
			}
			out << query[i..i + end].bytes()
			i += end
		} else if c == `/` && query[i..].starts_with('/*') {
			end := query[i + 2..].index('*/') or { return '', false }
			out << query[i..i + 2 + end + 2].bytes()
			i += 2 + end + 2
		} else if c == `'` || (c == `"` && double_quoted) {
			end, ok := sql_quoted(query, i, c)
			if !ok {
				return '', false
			}
			out << `?`
			i = end
		} else if c == `"` || c == `\`` {
			end := query[i + 1..].index_u8(c)
			if end < 0 {
				return '', false
			}
			out << query[i..i + 1 + end + 1].bytes()
			i += 1 + end + 1
		} else if c == `$` && i + 1 < query.len && !is_ascii_digit(query[i + 1])
			&& !identifier_before(query, i) {
			end, ok := dollar_quoted(query, i)
			if !ok {
				out << c
				i++
				continue
			}
			out << `?`
			i = end
		} else if is_prefixed_string(query, i) {
			end, ok := sql_quoted(query, i + 1, `'`)
			if !ok {
				return '', false
			}
			out << `?`
			i = end
		} else if (is_ascii_digit(c) || (c == `.` && i + 1 < query.len
			&& is_ascii_digit(query[i + 1]))) && !identifier_before(query, i) {
			out << `?`
			i = number_end(query, i)
		} else if is_identifier_byte(c) {
			start := i
			for i < query.len && is_identifier_byte(query[i]) {
				i++
			}
			out << query[start..i].bytes()
		} else {
			out << c
			i++
		}
	}
	return out.bytestr(), true
}

fn sql_quoted(query string, start int, quote u8) (int, bool) {
	mut i := start + 1
	for i < query.len {
		if query[i] == `\\` {
			i += 2
			continue
		}
		if query[i] == quote {
			if i + 1 < query.len && query[i + 1] == quote {
				i += 2
				continue
			}
			return i + 1, true
		}
		i++
	}
	return 0, false
}

fn dollar_quoted(query string, start int) (int, bool) {
	close := query[start + 1..].index_u8(`$`)
	if close < 0 {
		return 0, false
	}
	tag := query[start..start + 1 + close + 1]
	for c in tag[1..tag.len - 1] {
		if !is_identifier_byte(c) {
			return 0, false
		}
	}
	end := query[start + tag.len..].index(tag) or { return 0, false }
	return start + tag.len + end + tag.len, true
}

fn is_prefixed_string(query string, i int) bool {
	if i + 1 >= query.len || query[i + 1] != `'` || identifier_before(query, i) {
		return false
	}
	return query[i] in [`e`, `E`, `x`, `X`, `b`, `B`, `n`, `N`]
}

fn number_end(query string, start int) int {
	mut i := start
	rest := query[i..]
	if rest.starts_with('0x') || rest.starts_with('0X') || rest.starts_with('0b')
		|| rest.starts_with('0B') {
		i += 2
		for i < query.len && is_identifier_byte(query[i]) {
			i++
		}
		return i
	}
	for i < query.len && (is_ascii_digit(query[i]) || query[i] == `.`) {
		i++
	}
	if i < query.len && (query[i] == `e` || query[i] == `E`) {
		i++
		if i < query.len && (query[i] == `+` || query[i] == `-`) {
			i++
		}
		for i < query.len && is_ascii_digit(query[i]) {
			i++
		}
	}
	return i
}

fn identifier_before(query string, i int) bool {
	return i > 0 && (is_identifier_byte(query[i - 1]) || query[i - 1] in [`$`, `:`, `@`])
}

fn is_ascii_digit(c u8) bool {
	return c >= `0` && c <= `9`
}

fn is_identifier_byte(c u8) bool {
	return c == `_` || (c >= `a` && c <= `z`) || (c >= `A` && c <= `Z`) || is_ascii_digit(c)
		|| c >= 0x80
}
