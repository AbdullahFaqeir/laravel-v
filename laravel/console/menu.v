module console

import context
import os
import laravel.terminal

// max_menu_rows is how many choices a menu shows at once.
const max_menu_rows = 10

// MenuItem is a menu's line for one choice: its label, and a dimmed hint
// beside it.
struct MenuItem {
	label string
	hint  string
}

// Picker is the state of a menu answered on a terminal in raw mode.
@[heap]
struct Picker {
	items      []MenuItem
	multi      bool
	searchable bool
	// accept fails with the message to show when the choices picked
	// aren't accepted.
	accept fn ([]int) ! @[required]
mut:
	// picked says which choices a multiple-choice menu has picked.
	picked []bool
	// search is what's typed to filter a searchable menu, and visible the
	// indexes of the choices that match it.
	search  []rune
	visible []int
	// at is the highlighted choice's place in visible.
	at int
	// invalid is why the last answer submitted wasn't accepted.
	invalid string
	// rows is how many rows the last draw took, to redraw over them.
	rows int
}

@[heap]
struct MenuResult {
mut:
	indexes []int
}

// menu shows the items under the question, with the item at highlighted,
// and returns the indexes of the items picked with the arrow keys, Space
// for a multiple-choice menu, and Enter, once accept takes them.
fn (mut c Console) menu(ctx context.Context, file os.File, mut p Prompt, items []MenuItem, multi bool, at int, picked []bool, accept fn ([]int) !) ![]int {
	mut m := &Picker{
		items:      items
		multi:      multi
		searchable: p.searchable
		picked:     picked.clone()
		accept:     accept
	}
	m.filter()
	m.at = if at > 0 { at } else { 0 }
	mut result := &MenuResult{}
	mut con := unsafe { &c }
	question := p.question
	c.raw(ctx, file, fn [mut con, mut m, p] () {
		con.draw_menu(mut m, p)
	}, fn [mut con, mut m, question] (answer string, cancelled bool) {
		con.finish(m.rows, question, answer, cancelled)
	}, fn [mut m, mut result, items] (key string) (string, bool) {
		indexes, done := m.press(key)
		if !done {
			return '', false
		}
		result.indexes = indexes
		return indexes.map(items[it].label).join(', '), true
	})!
	return result.indexes
}

// press handles one key, and reports the choices picked once they're
// accepted.
fn (mut m Picker) press(key string) ([]int, bool) {
	match key {
		'\x1b[A' {
			m.move(-1)
		}
		'\x1b[B', '\t' {
			m.move(1)
		}
		' ' {
			if !m.multi {
				m.typed(key)
			} else if m.visible.len > 0 {
				m.picked[m.visible[m.at]] = !m.picked[m.visible[m.at]]
				m.invalid = ''
			}
		}
		'\r', '\n' {
			mut indexes := []int{}
			if m.multi {
				for i, yes in m.picked {
					if yes {
						indexes << i
					}
				}
			} else if m.visible.len == 0 {
				return []int{}, false
			} else {
				indexes = [m.visible[m.at]]
			}
			m.accept(indexes) or {
				m.invalid = err.msg()
				return []int{}, false
			}
			return indexes, true
		}
		'\x7f', '\b' {
			if m.searchable && m.search.len > 0 {
				m.search.delete_last()
				m.filter()
			}
		}
		'\x15' {
			m.search.clear()
			m.filter()
		}
		else {
			m.typed(key)
		}
	}
	return []int{}, false
}

// typed handles printable keys: they filter a searchable menu, and k and
// j move through another.
fn (mut m Picker) typed(key string) {
	if m.searchable {
		r := key.runes()
		if r.len > 0 && is_print(r[0]) {
			m.search << r
			m.filter()
		}
	} else if key == 'k' {
		m.move(-1)
	} else if key == 'j' {
		m.move(1)
	}
}

// is_print reports a printable rune, as Go's unicode.IsPrint does for the
// keys a terminal sends: not a control character.
fn is_print(r rune) bool {
	return !is_control(r) && r != 0xad
}

// move highlights the choice by places after the highlighted one,
// wrapping around the visible choices.
fn (mut m Picker) move(by int) {
	if m.visible.len > 0 {
		m.at = (m.at + by + m.visible.len) % m.visible.len
	}
}

// filter finds the items whose labels contain what's typed, ignoring case.
fn (mut m Picker) filter() {
	search := m.search.string().to_lower()
	m.visible = []int{}
	m.at = 0
	for i, choice in m.items {
		if choice.label.to_lower().contains(search) {
			m.visible << i
		}
	}
}

// draw_menu draws the question, the search, and the choices around the
// highlighted one.
fn (mut c Console) draw_menu(mut m Picker, p &Prompt) {
	colors := c.err_colors
	marker_tone := if m.invalid != '' { terminal.Tone.warning } else { terminal.Tone.accent }
	mut lines := [marker_tone.paint('›', colors) + ' ' + p.question]
	if m.searchable {
		lines[0] += ' ' + m.search.string()
	}
	column := terminal.width(lines[0])
	if m.searchable && m.search.len == 0 && p.placeholder != '' {
		lines[0] += terminal.Tone.muted.paint(p.placeholder, colors)
	}
	if p.hint != '' {
		lines << terminal.Tone.muted.paint('  ' + p.hint, colors)
	}
	if m.invalid != '' {
		lines << '  ' + terminal.Tone.warning.paint('▲', colors) + ' ' + m.invalid
	}
	if m.visible.len == 0 {
		lines << terminal.Tone.muted.paint('  No matches.', colors)
	}
	first := if m.at - max_menu_rows + 1 > 0 { m.at - max_menu_rows + 1 } else { 0 }
	last := if first + max_menu_rows < m.visible.len { first + max_menu_rows } else { m.visible.len }
	for i, index in m.visible[first..last] {
		mut marker := if i + first == m.at { '●' } else { '○' }
		if m.multi {
			marker = if m.picked[index] { '◼' } else { '◻' }
		}
		choice := m.items[index]
		mut line := '  ' + terminal.Tone.muted.paint(marker, colors) + ' ' + choice.label
		if i + first == m.at {
			line = '  ' + terminal.Tone.accent.paint(marker, colors) + ' ' + choice.label
		}
		if choice.hint != '' {
			line += '  ' + terminal.Tone.muted.paint(choice.hint, colors)
		}
		lines << line
	}
	if m.multi {
		lines << terminal.Tone.muted.paint('  Press Space to pick, then Enter to submit.', colors)
	}
	m.rows = c.redraw(m.rows, lines, 0, column)
}
