module jinja

// SyntaxConfig is a template syntax: its delimiters, and optional line
// statement and line comment prefixes, as MiniJinja's with its
// custom_syntax feature. The zero value is the default syntax.
pub struct SyntaxConfig {
	block_start           string = '{%'
	block_end             string = '%}'
	variable_start        string = '{{'
	variable_end          string = '}}'
	comment_start         string = '{#'
	comment_end           string = '#}'
	line_statement_prefix string
	line_comment_prefix   string
	// patterns are the start markers searched for, in MiniJinja's order:
	// variable, block, comment, then the line prefixes that are set. They
	// are empty for the default syntax, which is searched for directly.
	patterns []string
}

// SyntaxConfigBuilder builds a SyntaxConfig.
pub struct SyntaxConfigBuilder {
mut:
	config SyntaxConfig
}

// SyntaxConfig.builder starts a syntax from the default one.
pub fn SyntaxConfig.builder() SyntaxConfigBuilder {
	return SyntaxConfigBuilder{}
}

// block_delimiters sets the delimiters of blocks: {% and %} by default.
pub fn (b SyntaxConfigBuilder) block_delimiters(start string, end string) SyntaxConfigBuilder {
	mut n := b
	n.config = SyntaxConfig{
		...b.config
		block_start: start
		block_end:   end
	}
	return n
}

// variable_delimiters sets the delimiters of variables: {{ and }} by
// default.
pub fn (b SyntaxConfigBuilder) variable_delimiters(start string, end string) SyntaxConfigBuilder {
	mut n := b
	n.config = SyntaxConfig{
		...b.config
		variable_start: start
		variable_end:   end
	}
	return n
}

// comment_delimiters sets the delimiters of comments: {# and #} by
// default.
pub fn (b SyntaxConfigBuilder) comment_delimiters(start string, end string) SyntaxConfigBuilder {
	mut n := b
	n.config = SyntaxConfig{
		...b.config
		comment_start: start
		comment_end:   end
	}
	return n
}

// line_statement_prefix sets the prefix of line statements, which are
// blocks on a line of their own. Empty turns them off, as by default.
pub fn (b SyntaxConfigBuilder) line_statement_prefix(prefix string) SyntaxConfigBuilder {
	mut n := b
	n.config = SyntaxConfig{
		...b.config
		line_statement_prefix: prefix
	}
	return n
}

// line_comment_prefix sets the prefix of line comments, which run to the
// end of the line. Empty turns them off, as by default.
pub fn (b SyntaxConfigBuilder) line_comment_prefix(prefix string) SyntaxConfigBuilder {
	mut n := b
	n.config = SyntaxConfig{
		...b.config
		line_comment_prefix: prefix
	}
	return n
}

// build checks the syntax: the variable, block and comment starts must be
// set, and no two start markers may be the same. Otherwise it fails with
// invalid_delimiter.
pub fn (b SyntaxConfigBuilder) build() !SyntaxConfig {
	c := b.config
	if c.is_default() {
		return SyntaxConfig{}
	}
	mut patterns := []string{cap: 5}
	starts := [c.variable_start, c.block_start, c.comment_start, c.line_statement_prefix,
		c.line_comment_prefix]
	for i, delim in starts {
		if delim == '' {
			if i < 3 {
				return new_error(.invalid_delimiter, '')
			}
		} else if delim in patterns {
			return new_error(.invalid_delimiter, '')
		} else {
			patterns << delim
		}
	}
	return SyntaxConfig{
		...c
		patterns: patterns
	}
}

fn (c SyntaxConfig) is_default() bool {
	return c.block_start == '{%' && c.block_end == '%}' && c.variable_start == '{{'
		&& c.variable_end == '}}' && c.comment_start == '{#' && c.comment_end == '#}'
		&& c.line_statement_prefix == '' && c.line_comment_prefix == ''
}

// block_delimiters is the start and end of blocks.
pub fn (c SyntaxConfig) block_delimiters() (string, string) {
	return c.block_start, c.block_end
}

// variable_delimiters is the start and end of variables.
pub fn (c SyntaxConfig) variable_delimiters() (string, string) {
	return c.variable_start, c.variable_end
}

// comment_delimiters is the start and end of comments.
pub fn (c SyntaxConfig) comment_delimiters() (string, string) {
	return c.comment_start, c.comment_end
}

// line_statement is the line statement prefix, if one is set.
pub fn (c SyntaxConfig) line_statement() ?string {
	return if c.line_statement_prefix == '' { none } else { c.line_statement_prefix }
}

// line_comment is the line comment prefix, if one is set.
pub fn (c SyntaxConfig) line_comment() ?string {
	return if c.line_comment_prefix == '' { none } else { c.line_comment_prefix }
}

// pattern_to_marker is the marker of the pattern at index i.
fn (c SyntaxConfig) pattern_to_marker(i int) StartMarker {
	return match i {
		0 {
			.variable
		}
		1 {
			.block
		}
		2 {
			.comment
		}
		3 {
			if c.line_statement_prefix != '' {
				StartMarker.line_statement
			} else {
				StartMarker.line_comment
			}
		}
		else {
			.line_comment
		}
	}
}

// find_start_marker_custom finds the next start marker of a custom syntax
// as MiniJinja does with overlapping Aho-Corasick matches: by where they
// end, and the longest first among those ending at one place. A line
// statement counts only after nothing but spaces and tabs on its line. The
// first match is kept until one starting later turns up, and any match
// starting no later replaces it.
fn find_start_marker_custom(s string, offset int, c SyntaxConfig) ?Found {
	mut order := []int{len: c.patterns.len, init: index}
	order.sort_with_compare(fn [c] (a &int, b &int) int {
		return c.patterns[*b].len - c.patterns[*a].len
	})
	mut longest := ?Found(none)
	mut max_len := 0
	for p in c.patterns {
		if p.len > max_len {
			max_len = p.len
		}
	}
	for end := offset + 1; end <= s.len; end++ {
		if best := longest {
			// No match ending here or later starts at or before the kept one.
			if end - max_len > offset + best.start {
				break
			}
		}
		for i in order {
			p := c.patterns[i]
			if end - offset < p.len || s[end - p.len..end] != p {
				continue
			}
			start := end - p.len - offset
			marker := c.pattern_to_marker(i)
			mut ws := Whitespace.default
			if marker == .line_statement {
				mut at := offset + start - 1
				for at >= 0 && (s[at] == ` ` || s[at] == `\t`) {
					at--
				}
				if at >= 0 && s[at] != `\r` && s[at] != `\n` {
					continue
				}
			} else {
				ws = whitespace_of(s, end)
			}
			if best := longest {
				if start > best.start {
					return best
				}
			}
			longest = Found{start, marker, p.len + ws.len(), ws}
		}
	}
	return longest
}
