// Module console runs commands such as `serve`, `route:list` and your own.
module console

import context
import os
import strings
import term
import laravel.tracing

// Command is a console command. Its name may include a namespace (`route:list`).
pub interface Command {
	name() string
	description() string
	run(ctx context.Context, mut c Console) !
}

// LongRunning is a command that runs until it's stopped, such as a queue
// worker: its lines don't carry command=<name>, since the work it does,
// such as each job, tags its own.
pub interface LongRunning {
	long_running() bool
}

// WithTicks is a long-running command that runs the application's ticks
// while it runs, when with_ticks returns true, as the server and the
// queue workers do.
pub interface WithTicks {
	with_ticks() bool
}

// Console gives a command its arguments, options and output.
@[heap]
pub struct Console {
pub:
	args    []string          // positional arguments after the command name
	options map[string]string // --name=value and --flag (value "true")
	// repeated keeps every value of an option given more than once, such
	// as --attribute=a=1 --attribute=b=2, in order.
	repeated map[string][]string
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
	mut repeated := map[string][]string{}
	mut only_args := false
	for w in words {
		if only_args || !w.starts_with('--') {
			args << w
		} else if w == '--' {
			only_args = true
		} else if w.contains('=') {
			name := w[2..].all_before('=')
			options[name] = w.all_after('=')
			repeated[name] << w.all_after('=')
		} else {
			options[w[2..]] = 'true'
			repeated[w[2..]] << 'true'
		}
	}
	return Console{
		args:     args
		options:  options
		repeated: repeated
	}
}

pub fn (c &Console) option(name string, fallback string) string {
	return c.options[name] or { fallback }
}

// option_values returns every value given for the option name, in order,
// for an option that may be repeated.
pub fn (c &Console) option_values(name string) []string {
	if values := c.repeated[name] {
		return values.clone()
	}
	if value := c.options[name] {
		return [value]
	}
	return []
}

pub fn (c &Console) has_option(name string) bool {
	return name in c.options
}

// line prints a line of a command's result to standard output.
pub fn (mut c Console) line(s string) {
	if c.capture {
		c.out.writeln(s)
	} else {
		println(s)
	}
}

// message prints what a command has to say about its work to standard
// error, so a command's result on standard output can go to a file or
// another program by itself. On a terminal, a marker comes first.
fn (mut c Console) message(marker string, paint fn (string) string, s string) {
	if c.capture {
		c.err.writeln(s)
		return
	}
	if os.is_atty(2) > 0 && os.getenv('TERM') != 'dumb' {
		mark := if term.can_show_color_on_stderr() { paint(marker) } else { marker }
		eprintln('${mark} ${s.replace('\n', '\n  ')}')
	} else {
		eprintln(s)
	}
}

// info prints something worth knowing.
pub fn (mut c Console) info(s string) {
	c.message('●', term.blue, s)
}

// success prints that something worked.
pub fn (mut c Console) success(s string) {
	c.message('◆', term.green, s)
}

// step prints a step the command is on.
pub fn (mut c Console) step(s string) {
	c.message('◇', term.green, s)
}

// warn prints something that may need attention.
pub fn (mut c Console) warn(s string) {
	c.message('▲', term.yellow, s)
}

// error prints that something failed.
pub fn (mut c Console) error(s string) {
	c.message('■', term.red, s)
}

// interactive reports whether someone can answer a question: the command
// runs on a terminal, and isn't under test.
pub fn (c &Console) interactive() bool {
	return !c.capture && os.is_atty(0) > 0 && os.getenv('TERM') != 'dumb'
}

// confirm asks a yes-or-no question and returns the answer. Without a
// terminal to answer on, such as in a deploy script, or with an empty
// answer, it returns the fallback.
pub fn (mut c Console) confirm(question string, fallback bool) bool {
	if !c.interactive() {
		return fallback
	}
	for {
		answer := os.input('${question} ${if fallback { '[Y/n]' } else { '[y/N]' }} ').trim_space().to_lower()
		match answer {
			'' { return fallback }
			'y', 'yes' { return true }
			'n', 'no' { return false }
			else { eprintln('Answer yes or no.') }
		}
	}
	return fallback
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

// output returns what a captured console printed to standard output:
// its lines and tables.
pub fn (mut c Console) output() string {
	return c.out.str()
}

// error_output returns what a captured console printed to standard
// error: its messages.
pub fn (mut c Console) error_output() string {
	return c.err.str()
}

// ExitError ends a command with a status other than 1, as the Go port's
// console.ExitError: the console prints err, when there is one, and the
// command exits with code.
pub struct ExitError {
	Error
pub:
	code int
	err  ?IError
}

// exit ends a command with a status of its own, without a message:
//
//	if problems.len > 0 {
//		return console.exit(3)
//	}
pub fn exit(code int) IError {
	return ExitError{
		code: code
	}
}

pub fn (e ExitError) msg() string {
	if err := e.err {
		return err.msg()
	}
	return 'exit status ${e.code}'
}

pub fn (e ExitError) code() int {
	return e.code
}

// trace_summary describes an exit without an error by its status. One with
// an error is described by its error.
pub fn (e ExitError) trace_summary() tracing.TraceSummary {
	if err := e.err {
		kind, description := tracing.summary(err)
		return tracing.TraceSummary{kind, description}
	}
	return tracing.TraceSummary{e.code.str(), 'exited with code ${e.code}'}
}
