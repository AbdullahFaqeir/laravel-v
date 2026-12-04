// Module console runs commands such as `serve`, `route:list` and your own.
module console

import context
import os
import strings
import term

// Command is a console command. Its name may include a namespace (`route:list`).
pub interface Command {
	name() string
	description() string
	run(ctx context.Context, mut c Console) !
}

// Console gives a command its arguments, options and output.
@[heap]
pub struct Console {
pub:
	args    []string          // positional arguments after the command name
	options map[string]string // --name=value and --flag (value "true")
mut:
	out strings.Builder = strings.new_builder(256)
	err strings.Builder = strings.new_builder(64)
pub mut:
	capture bool // tests read output instead of printing it
}

// parse splits command-line words into positional arguments and options.
pub fn parse(words []string) Console {
	mut args := []string{}
	mut options := map[string]string{}
	mut only_args := false
	for w in words {
		if only_args || !w.starts_with('--') {
			args << w
		} else if w == '--' {
			only_args = true
		} else if w.contains('=') {
			options[w[2..].all_before('=')] = w.all_after('=')
		} else {
			options[w[2..]] = 'true'
		}
	}
	return Console{
		args:    args
		options: options
	}
}

pub fn (c &Console) option(name string, fallback string) string {
	return c.options[name] or { fallback }
}

pub fn (c &Console) has_option(name string) bool {
	return name in c.options
}

pub fn (mut c Console) line(s string) {
	if c.capture {
		c.out.writeln(s)
	} else {
		println(s)
	}
}

pub fn (mut c Console) info(s string) {
	c.line(if !c.capture && term.can_show_color_on_stdout() { term.green(s) } else { s })
}

pub fn (mut c Console) error(s string) {
	if c.capture {
		c.err.writeln(s)
	} else {
		eprintln(if term.can_show_color_on_stderr() { term.red(s) } else { s })
	}
}

// confirm asks a yes-or-no question and returns the answer. Without a
// terminal to answer it, such as in a deploy script, the answer is no.
pub fn (mut c Console) confirm(question string) bool {
	if c.capture || os.is_atty(0) <= 0 {
		return false
	}
	answer := os.input('${question} (yes/no) [no]: ').trim_space().to_lower()
	return answer in ['y', 'yes']
}

// table prints rows in aligned columns.
pub fn (mut c Console) table(headers []string, rows [][]string) {
	// Widths count characters, not bytes, so non-ASCII text stays aligned.
	mut widths := headers.map(it.len_utf8())
	for row in rows {
		for i, cell in row {
			if i >= widths.len {
				widths << 0
			}
			if cell.len_utf8() > widths[i] {
				widths[i] = cell.len_utf8()
			}
		}
	}
	fmt := fn [widths] (cells []string) string {
		mut parts := []string{}
		for i, cell in cells {
			parts << cell + ' '.repeat(widths[i] - cell.len_utf8())
		}
		return '  ' + parts.join('  ').trim_right(' ')
	}
	c.line(fmt(headers))
	for row in rows {
		c.line(fmt(row))
	}
}

// output returns what a captured console printed.
pub fn (mut c Console) output() string {
	return c.out.str()
}

pub fn (mut c Console) error_output() string {
	return c.err.str()
}
