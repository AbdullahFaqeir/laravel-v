module terminal

import io
import os

// columns returns how many columns wide a writer's terminal is, or 0 when
// it isn't a terminal.
pub fn columns(w io.Writer) int {
	fd := fd_of(w) or { return 0 }
	if !is_terminal(fd) {
		return 0
	}
	return terminal_width(fd)
}

// fd_of returns the file descriptor a writer writes to, when it is a
// file, standard error through stderr included.
pub fn fd_of(w io.Writer) ?int {
	if w is os.File {
		return w.fd
	}
	if w is StderrWriter {
		return 2
	}
	return none
}

// writer_colors returns the colors a writer shows: a terminal's, or plain.
pub fn writer_colors(w io.Writer) Colors {
	fd := fd_of(w) or { return .plain }
	return detect(fd)
}

// writer_is_terminal reports whether a writer is a terminal.
pub fn writer_is_terminal(w io.Writer) bool {
	fd := fd_of(w) or { return false }
	return is_terminal(fd)
}

// table returns rows as aligned columns two spaces apart, under muted
// headers, each line ending in a newline. Each row has a cell for each
// column, and a cell may hold several lines. A cell may be painted
// already, and lines up by the text it shows. With a width, the columns
// after the first wrap to fit it, since the first identifies each row.
pub fn table(headers []string, rows [][]string, colors Colors, width int) string {
	if headers.len == 0 {
		return ''
	}
	mut painted := []string{len: headers.len}
	for i, header in headers {
		if header != '' {
			painted[i] = Tone.muted.paint(header, colors)
		}
	}
	mut all_rows := [headers]
	all_rows << rows
	widths := layout(all_rows, width, 2 * (headers.len - 1), true)
	mut all := [painted]
	all << rows
	mut b := []string{}
	for row in all {
		for line in wrap_row(row, widths) {
			mut out := ''
			for i, cell in line {
				if i > 0 {
					out += '  '
				}
				out += pad(cell, widths[i])
			}
			b << out.trim_right(' ') + '\n'
		}
	}
	return b.join('')
}

// boxed returns rows in a table with a border, its header ruled off from
// the rows, each line ending in a newline. Cells wrap as table's do, but
// any column may wrap.
pub fn boxed(headers []string, rows [][]string, width int) string {
	if headers.len == 0 {
		return ''
	}
	mut all := [headers]
	all << rows
	widths := layout(all, width, 3 * headers.len + 1, false)
	rule := fn [widths] (left string, line string, middle string, right string) string {
		parts := widths.map(line.repeat(it + 2))
		return left + parts.join(middle) + right + '\n'
	}
	mut b := rule('┌', '─', '┬', '┐')
	for at, row in all {
		for line in wrap_row(row, widths) {
			mut cells := []string{}
			for i, cell in line {
				cells << ' ' + pad(cell, widths[i]) + ' '
			}
			b += '│' + cells.join('┆') + '│\n'
		}
		if at == 0 {
			b += rule('╞', '═', '╪', '╡')
		}
	}
	b += rule('└', '─', '┴', '┘')
	return b
}

// min_column is the narrowest a wrapped column gets.
const min_column = 8

// layout returns each column's width: the width of its widest line, or
// narrower when the table and its overhead, the columns' separators and
// borders, would be wider than width. A narrowed column takes an equal
// share of what the columns that fit leave, but no less than min_column,
// past which the terminal wraps the line instead. With keep_first, the
// first column keeps its width. A column with painted text doesn't narrow,
// since its text can't wrap.
fn layout(rows [][]string, width int, overhead int, keep_first bool) []int {
	columns := rows[0].len
	mut widths := []int{len: columns}
	mut fixed := []bool{len: columns}
	for row in rows {
		for i, cell in row {
			if i >= columns {
				break
			}
			for line in cell.split('\n') {
				w := terminal.width(line)
				if w > widths[i] {
					widths[i] = w
				}
			}
			fixed[i] = fixed[i] || cell != strip_escapes(cell)
		}
	}
	fixed[0] = fixed[0] || keep_first
	if width <= 0 {
		return widths
	}
	mut available := width - overhead
	for i, w in widths {
		if fixed[i] {
			available -= w
		}
	}
	// Each pass fixes the columns that fit in an equal share of what's
	// left, until the rest all need narrowing.
	for {
		mut flexible := 0
		for f in fixed {
			if !f {
				flexible++
			}
		}
		if flexible == 0 {
			return widths
		}
		mut share := available / flexible
		if share < min_column {
			share = min_column
		}
		mut settled := false
		for i, w in widths {
			if !fixed[i] && w <= share {
				fixed[i] = true
				available -= w
				settled = true
			}
		}
		if settled {
			continue
		}
		mut extra := available - share * flexible
		if extra < 0 {
			extra = 0
		}
		for i in 0 .. widths.len {
			if !fixed[i] {
				widths[i] = share
				if extra > 0 {
					widths[i]++
					extra--
				}
			}
		}
		return widths
	}
	return widths
}

// wrap_row returns a row's lines: each cell's lines, wrapped to its
// column's width, side by side, with empty cells below a shorter cell.
fn wrap_row(row []string, widths []int) [][]string {
	mut cells := [][]string{}
	mut height := 1
	for i, w in widths {
		cell := if i < row.len { row[i] } else { '' }
		lines := wrap(cell, w)
		if lines.len > height {
			height = lines.len
		}
		cells << lines
	}
	mut lines := [][]string{}
	for at in 0 .. height {
		mut line := []string{len: widths.len}
		for i, cell in cells {
			if at < cell.len {
				line[i] = cell[at]
			}
		}
		lines << line
	}
	return lines
}

// wrap returns text's lines, each broken between words to fit width, as
// Laravel for Rust's tables break them. A word longer than width fills
// what the line has left, if more than two columns, and goes on in the
// next lines. Painted text keeps its lines.
fn wrap(text string, width int) []string {
	if text != strip_escapes(text) || width <= 0 {
		return text.split('\n')
	}
	min_free := 2
	mut lines := []string{}
	for paragraph in text.split('\n') {
		if terminal.width(paragraph) <= width {
			lines << paragraph
			continue
		}
		mut line := ''
		mut words := paragraph.split(' ')
		for words.len > 0 {
			word := words[0]
			words = words[1..].clone()
			mut room := width - terminal.width(line)
			if line != '' {
				room--
			}
			if terminal.width(word) <= room {
				if line != '' {
					line += ' '
				}
				line += word
				// The line ends once no more than min_free columns are left.
				if terminal.width(line) > width - min_free {
					lines << line
					line = ''
				}
			} else if line != '' && room <= min_free {
				lines << line
				line = ''
				words.prepend(word)
			} else if terminal.width(word) > width {
				if line != '' {
					line += ' '
				}
				runes := word.runes()
				lines << line + runes[..room].string()
				line = ''
				words.prepend(runes[room..].string())
			} else {
				lines << line
				line = word
				if terminal.width(line) > width - min_free {
					lines << line
					line = ''
				}
			}
		}
		if line != '' {
			lines << line
		}
	}
	return lines
}

// pad returns text with spaces after it to fill width columns.
fn pad(text string, width int) string {
	w := terminal.width(text)
	return if w >= width { text } else { text + ' '.repeat(width - w) }
}
