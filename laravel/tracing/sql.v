module tracing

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
