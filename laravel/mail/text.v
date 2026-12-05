module mail

import encoding.html
import strings

// text_from_html is the plain text version of an email's HTML, after the
// Go port's textFromHTML: paragraphs separated by blank lines, links as
// `text: url`, headings underlined, quotes indented, list items with
// markers, and data tables as rows of cells. Layout tables, marked
// role="presentation", read as plain blocks, and heads, styles, scripts and
// comments, such as Outlook's conditional ones, disappear. It parses the
// markup leniently, as the Rust port does, so broken markup still gives its
// text, and decodes entities once, so values the view escaped come out as
// written.
fn text_from_html(markup string) string {
	mut w := TextWriter{}
	w.children(parse_html(markup))
	return w.finish()
}

// HtmlNode is an element, or text when its name is empty.
struct HtmlNode {
	name       string
	text       string
	attributes [][]string
mut:
	children []HtmlNode
}

fn (n &HtmlNode) attribute(name string) ?string {
	for pair in n.attributes {
		if pair[0] == name {
			return pair[1]
		}
	}
	return none
}

const void_elements = ['area', 'base', 'br', 'col', 'embed', 'hr', 'img', 'input', 'link', 'meta',
	'param', 'source', 'track', 'wbr']

const skipped_elements = ['head', 'script', 'style', 'template', 'title', 'noscript']

// sibling_closers are the elements that close an open element of the same
// name, as a second <li> closes the first.
const sibling_closers = ['p', 'li', 'tr', 'td', 'th', 'option']

fn parse_html(markup string) []HtmlNode {
	mut stack := [HtmlNode{}]
	mut rest := markup
	for rest.len > 0 {
		start := rest.index('<') or {
			push_text(mut stack, rest)
			break
		}
		push_text(mut stack, rest[..start])
		rest = rest[start..]
		if rest.starts_with('<!--') {
			comment := rest[4..]
			end := comment.index('-->') or { -1 }
			rest = if end < 0 { '' } else { comment[end + 3..] }
		} else if rest.starts_with('<!') || rest.starts_with('<?') {
			end := rest.index('>') or { -1 }
			rest = if end < 0 { '' } else { rest[end + 1..] }
		} else if rest.starts_with('</') {
			tag := rest[2..]
			end := tag.index('>') or { tag.len }
			name := tag[..end].trim_space().to_lower()
			rest = if end + 1 <= tag.len { tag[end + 1..] } else { '' }
			mut open := -1
			for i := stack.len - 1; i >= 0; i-- {
				if stack[i].name == name {
					open = i
					break
				}
			}
			if open > 0 {
				for stack.len > open {
					close_element(mut stack)
				}
			}
		} else if rest.len > 1 && rest[1].is_letter() {
			name, attributes, self_closed, after := start_tag(rest[1..])
			rest = after
			if name in skipped_elements {
				if !self_closed {
					rest = skip_contents(rest, name)
				}
				continue
			}
			element := HtmlNode{
				name:       name
				attributes: attributes
			}
			if name in sibling_closers && stack.last().name == name {
				close_element(mut stack)
			}
			if self_closed || name in void_elements {
				stack[stack.len - 1].children << element
			} else {
				stack << element
			}
		} else {
			push_text(mut stack, '<')
			rest = rest[1..]
		}
	}
	for stack.len > 1 {
		close_element(mut stack)
	}
	return stack[0].children
}

fn close_element(mut stack []HtmlNode) {
	element := stack.pop()
	stack[stack.len - 1].children << element
}

fn push_text(mut stack []HtmlNode, text string) {
	if text.len > 0 {
		stack[stack.len - 1].children << HtmlNode{
			text: html.unescape(text, all: true)
		}
	}
}

// skip_contents skips an element whose contents never show, such as
// <style>, through its end tag.
fn skip_contents(markup string, name string) string {
	start := markup.to_lower().index('</${name}') or { return '' }
	end := markup[start..].index('>') or { return '' }
	return markup[start + end + 1..]
}

// start_tag reads a start tag after its <: its name, its attributes,
// whether it closes itself, and the markup after it.
fn start_tag(tag string) (string, [][]string, bool, string) {
	mut name_end := tag.len
	for i, c in tag {
		if c.is_space() || c == `>` || c == `/` {
			name_end = i
			break
		}
	}
	name := tag[..name_end].to_lower()
	mut attributes := [][]string{}
	mut rest := tag[name_end..]
	for {
		rest = rest.trim_left(' \t\n\r\f\v')
		if rest.starts_with('/>') {
			return name, attributes, true, rest[2..]
		}
		if rest.starts_with('>') {
			return name, attributes, false, rest[1..]
		}
		if rest.len == 0 {
			return name, attributes, false, rest
		}
		if rest.starts_with('/') {
			rest = rest[1..]
			continue
		}
		attribute, value, after := read_attribute(rest)
		if attribute != '' {
			attributes << [attribute, value]
		}
		rest = after
	}
	return name, attributes, false, rest
}

fn read_attribute(markup string) (string, string, string) {
	mut name_end := markup.len
	for i, c in markup {
		if c.is_space() || c in [`=`, `>`, `/`] {
			name_end = i
			break
		}
	}
	name := markup[..name_end].to_lower()
	mut rest := markup[name_end..].trim_left(' \t\n\r\f\v')
	if !rest.starts_with('=') {
		return name, '', rest
	}
	rest = rest[1..].trim_left(' \t\n\r\f\v')
	if rest.len > 0 && rest[0] in [`"`, `'`] {
		inner := rest[1..]
		end := inner.index_u8(rest[0])
		if end < 0 {
			return name, html.unescape(inner, all: true), ''
		}
		return name, html.unescape(inner[..end], all: true), inner[end + 1..]
	}
	mut end := rest.len
	for i, c in rest {
		if c.is_space() || c == `>` {
			end = i
			break
		}
	}
	return name, html.unescape(rest[..end], all: true), rest[end..]
}

const block_elements = ['address', 'article', 'aside', 'body', 'center', 'dd', 'div', 'dl', 'dt',
	'figcaption', 'figure', 'footer', 'form', 'header', 'html', 'main', 'nav', 'p', 'section',
	'tbody', 'td', 'th']

// TextWriter writes elements as text: the blocks it has finished, and the
// inline text of the block it is writing.
struct TextWriter {
mut:
	blocks []string
	line   string
}

fn (mut w TextWriter) children(nodes []HtmlNode) {
	for node in nodes {
		if node.name == '' {
			w.text(node.text)
		} else {
			w.element(node)
		}
	}
}

// text adds inline text, collapsing whitespace as HTML does.
fn (mut w TextWriter) text(text string) {
	for i, word in split_whitespace(text) {
		if i > 0 && w.line != '' && !w.line.ends_with(' ') && !w.line.ends_with('\n') {
			w.line += ' '
		}
		w.line += word
	}
}

fn (mut w TextWriter) element(n HtmlNode) {
	match n.name {
		'br' {
			w.line += '\n'
		}
		'hr' {
			w.block('---')
		}
		'img' {
			alt := n.attribute('alt') or { '' }
			if trim_space(alt) != '' {
				w.text(alt)
			}
		}
		'a' {
			w.link(n)
		}
		'h1', 'h2' {
			title := inline_text(n.children)
			rule := if n.name == 'h1' { '=' } else { '-' }
			w.block(title + '\n' + rule.repeat(title.runes().len))
		}
		'h3', 'h4', 'h5', 'h6' {
			w.block(inline_text(n.children))
		}
		'blockquote' {
			for quoted in text_blocks(n.children) {
				w.block(indent(quoted, '    ', '    '))
			}
		}
		'ul', 'ol' {
			w.list(n)
		}
		'li' {
			w.block('- ' + text_blocks(n.children).join('\n'))
		}
		'pre' {
			w.flush()
			text := raw_text(n.children).trim('\n')
			if text != '' {
				w.blocks << text
			}
		}
		else {
			if n.name == 'table' && (n.attribute('role') or { '' }) != 'presentation' {
				w.table(n)
			} else if n.name in ['table', 'tr', 'thead', 'tfoot'] || n.name in block_elements {
				w.flush()
				w.children(n.children)
				w.flush()
			} else {
				w.children(n.children)
			}
		}
	}
}

// link writes a link as `text: url`, or just one of them when that says
// it all.
fn (mut w TextWriter) link(n HtmlNode) {
	text := inline_text(n.children)
	href := trim_space(n.attribute('href') or { '' })
	shown := href.trim_string_left('mailto:')
	linked := href != '' && !href.starts_with('#') && !href.starts_with('javascript:')
	if !linked || text == shown {
		w.text(text)
	} else if text == '' {
		w.text(shown)
	} else {
		w.text(text + ': ' + shown)
	}
}

fn (mut w TextWriter) list(n HtmlNode) {
	mut listed := []string{}
	mut number := 0
	for item in n.children {
		if item.name != 'li' {
			continue
		}
		number++
		marker := if n.name == 'ol' { '${number}. ' } else { '- ' }
		text := indent(text_blocks(item.children).join('\n'), marker, ' '.repeat(marker.len))
		if trim_space(text) != '' {
			listed << text
		}
	}
	if listed.len > 0 {
		w.block(listed.join('\n'))
	}
}

// table writes a data table as one line per row, with its cells separated
// by |.
fn (mut w TextWriter) table(n HtmlNode) {
	mut lines := []string{}
	for cells in table_rows(n.children) {
		line := cells.join(' | ')
		if trim_space(line) != '' {
			lines << line
		}
	}
	if lines.len > 0 {
		w.block(lines.join('\n'))
	}
}

fn (mut w TextWriter) block(text string) {
	w.flush()
	if trim_space(text) != '' {
		w.blocks << text
	}
}

// flush finishes the inline text being written as a block.
fn (mut w TextWriter) flush() {
	lines := w.line.split('\n').map(trim_space(it))
	text := lines.join('\n').trim('\n')
	if text != '' {
		w.blocks << text
	}
	w.line = ''
}

fn (mut w TextWriter) finish() string {
	w.flush()
	return w.blocks.join('\n\n')
}

// text_blocks are the blocks that nodes write on their own, as inside a
// quote or a list item.
fn text_blocks(nodes []HtmlNode) []string {
	mut w := TextWriter{}
	w.children(nodes)
	w.flush()
	return w.blocks
}

// inline_text is the text that nodes write, on one line, as inside a link
// or a heading.
fn inline_text(nodes []HtmlNode) string {
	return fields(text_blocks(nodes).join(' ')).join(' ')
}

fn raw_text(nodes []HtmlNode) string {
	mut text := strings.new_builder(64)
	for node in nodes {
		if node.name == '' {
			text.write_string(node.text)
		} else if node.name == 'br' {
			text.write_string('\n')
		} else {
			text.write_string(raw_text(node.children))
		}
	}
	return text.str()
}

fn table_rows(nodes []HtmlNode) [][]string {
	mut all := [][]string{}
	for child in nodes {
		match child.name {
			'tr' {
				mut cells := []string{}
				for cell in child.children {
					if cell.name in ['td', 'th'] {
						cells << inline_text(cell.children)
					}
				}
				all << cells
			}
			'thead', 'tbody', 'tfoot' {
				all << table_rows(child.children)
			}
			else {}
		}
	}
	return all
}

// indent prefixes a block's first line with first, and its other lines
// with rest.
fn indent(block string, first string, rest string) string {
	mut lines := block.split('\n')
	for i, line in lines {
		prefix := if i == 0 { first } else { rest }
		lines[i] = if line == '' { prefix.trim_right(' ') } else { prefix + line }
	}
	return lines.join('\n')
}

// is_space reports whether r is white space, as Go's unicode.IsSpace does.
fn is_space(r rune) bool {
	return match r {
		`\t`, `\n`, `\v`, `\f`, `\r`, ` `, 0x85, 0xA0, 0x1680, 0x2028, 0x2029, 0x202F, 0x205F,
		0x3000 {
			true
		}
		else {
			r >= 0x2000 && r <= 0x200A
		}
	}
}

// split_whitespace splits text at each white space character, as the Go
// port does, so runs of space give empty words.
fn split_whitespace(text string) []string {
	mut words := []string{}
	mut start := 0
	mut i := 0
	for i < text.len {
		length := utf8_len_at(text, i)
		if is_space(text[i..i + length].runes()[0]) {
			words << text[start..i]
			start = i + length
		}
		i += length
	}
	words << text[start..]
	return words
}

// fields splits text around runs of white space, as Go's strings.Fields
// does.
fn fields(text string) []string {
	mut out := []string{}
	mut word := strings.new_builder(16)
	for r in text.runes() {
		if is_space(r) {
			if word.len > 0 {
				out << word.str()
			}
		} else {
			word.write_rune(r)
		}
	}
	if word.len > 0 {
		out << word.str()
	}
	return out
}

// trim_space trims white space from both ends of text, as Go's
// strings.TrimSpace does.
fn trim_space(text string) string {
	runes := text.runes()
	mut start := 0
	mut end := runes.len
	for start < end && is_space(runes[start]) {
		start++
	}
	for end > start && is_space(runes[end - 1]) {
		end--
	}
	if start == 0 && end == runes.len {
		return text
	}
	return runes[start..end].string()
}

fn utf8_len_at(text string, i int) int {
	length := utf8_char_len(text[i])
	if length <= 0 || i + length > text.len {
		return 1
	}
	return length
}
