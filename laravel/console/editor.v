module console

import context
import os
import laravel.terminal

// max_suggestions is how many suggestions show under the answer at once.
const max_suggestions = 5

// Editor is the state of a prompt answered on a terminal in raw mode, for
// suggestions and answers of several lines.
@[heap]
struct Editor {
mut:
	answer []rune
	// suggestions match the answer. selected is the highlighted one, or -1
	// before the arrow keys pick one.
	suggestions []string
	selected    int = -1
	// reviewing shows a multiline answer before it's submitted.
	reviewing bool
	// invalid is why the last answer submitted wasn't accepted.
	invalid string
	// rows is how many rows the last draw took, to redraw over them.
	rows  int
	value string
}

// edit asks p on a terminal in raw mode, and returns the answer once the
// prompt takes it.
fn (mut c Console) edit(ctx context.Context, file os.File, mut p Prompt) !string {
	mut e := &Editor{}
	e.suggest(p)
	mut con := unsafe { &c }
	question := p.question
	c.raw(ctx, file, fn [mut con, mut e, p] () {
		con.draw_editor(mut e, p)
	}, fn [mut con, mut e, question] (answer string, cancelled bool) {
		con.finish(e.rows, question, answer, cancelled)
	}, fn [mut e, p] (key string) (string, bool) {
		value, done := e.press(key, p)
		if done {
			e.value = value
		}
		return value, done
	})!
	return e.value
}

// press handles one key, and reports the answer once one is accepted.
fn (mut e Editor) press(key string, p &Prompt) (string, bool) {
	match key {
		'\x1b' {
			if p.multiline {
				e.reviewing = !e.reviewing
			}
		}
		'\x1b[A' {
			if e.suggestions.len > 0 {
				from := if e.selected > 0 { e.selected } else { 0 }
				e.selected = (from + e.suggestions.len - 1) % e.suggestions.len
			}
		}
		'\x1b[B' {
			if e.suggestions.len > 0 {
				e.selected = (e.selected + 1) % e.suggestions.len
			}
		}
		'\t' {
			if e.suggestions.len > 0 {
				e.answer = e.suggestions[if e.selected > 0 { e.selected } else { 0 }].runes()
				e.suggest(p)
			}
		}
		'\r', '\n' {
			if p.multiline && !e.reviewing {
				e.answer << `\n`
				return '', false
			}
			mut answer := e.answer.string()
			if !p.multiline && e.selected >= 0 {
				answer = e.suggestions[e.selected]
			}
			value := p.check(answer.trim_space()) or {
				e.invalid = err.msg()
				e.reviewing = false
				return '', false
			}
			return value, true
		}
		'\x7f', '\b' {
			if e.answer.len > 0 {
				e.answer.delete_last()
				e.suggest(p)
			}
		}
		'\x15' {
			e.answer.clear()
			e.suggest(p)
		}
		else {
			r := key.runes()
			if r.len > 0 && is_print(r[0]) {
				e.answer << r
				e.reviewing = false
				e.suggest(p)
			}
		}
	}
	return '', false
}

// suggest finds the suggestions for the answer so far.
fn (mut e Editor) suggest(p &Prompt) {
	e.selected = -1
	suggest := p.suggest or { return }
	e.suggestions = suggest(e.answer.string())
	if e.suggestions.len == 1 && e.suggestions[0].to_lower() == e.answer.string().to_lower() {
		e.suggestions = []
	}
}

// draw_editor draws the question, the answer so far, and the hint, the
// suggestions, or the review hint under it.
fn (mut c Console) draw_editor(mut e Editor, p &Prompt) {
	colors := c.err_colors
	marker := if e.invalid != '' { terminal.Tone.warning } else { terminal.Tone.accent }
	mut lines := [marker.paint('›', colors) + ' ' + p.question]
	answer := e.answer.string().split('\n')
	if p.multiline {
		for line in answer {
			lines << '  ' + line
		}
	} else {
		lines[0] += ' ' + answer[0]
	}
	cursor := lines.len - 1
	column := terminal.width(lines[cursor])
	if e.answer.len == 0 {
		if p.placeholder != '' {
			lines[cursor] += terminal.Tone.muted.paint(p.placeholder, colors)
		} else if fallback := p.fallback {
			if fallback != '' {
				lines[cursor] += terminal.Tone.muted.paint(fallback, colors)
			}
		}
	}
	if p.hint != '' {
		lines << terminal.Tone.muted.paint('  ' + p.hint, colors)
	}
	if e.invalid != '' {
		lines << '  ' + terminal.Tone.warning.paint('▲', colors) + ' ' + e.invalid
	}
	if e.reviewing {
		lines << terminal.Tone.muted.paint('  Press Enter to submit, or Escape to keep editing.', colors)
	} else if p.multiline {
		lines << terminal.Tone.muted.paint('  Press Escape, then Enter, to submit.', colors)
	}
	shown := if e.suggestions.len < max_suggestions { e.suggestions.len } else { max_suggestions }
	for i, suggestion in e.suggestions[..shown] {
		if i == e.selected {
			lines << '  ' + terminal.Tone.accent.paint('●', colors) + ' ' + suggestion
		} else {
			lines << '  ' + terminal.Tone.muted.paint('○', colors) + ' ' + suggestion
		}
	}
	e.rows = c.redraw(e.rows, lines, cursor, column)
}
