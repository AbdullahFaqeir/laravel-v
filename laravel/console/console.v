// Module console gives commands terminal output, styled markup,
// interactive prompts and live progress displays, as the Go port's console
// package does.
//
// Write a command's results to standard output with line, table and
// markup. Status messages, written with info, success, warn and error, go
// to standard error, so scripts piping standard output get only the
// results:
//
//	fn (p PrunePosts) run(ctx context.Context, mut c console.Console) ! {
//		c.info('Deleting stale drafts...')
//		deleted := prune_drafts(ctx, p.days)!
//		c.success('Deleted ${deleted} drafts.')
//	}
//
// Interactive commands ask with ask, confirm, choice and select_one, and
// show long work with progress, spinner and spin. Return console.exit to
// end a command with a status of its own.
module console

import context
import io
import os
import strings
import sync
import laravel.terminal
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

// Verbosity is which output a console writes.
pub enum Verbosity {
	// quiet writes nothing but the errors error writes. -q selects it.
	quiet = -1
	// normal writes results and status messages. It is the default.
	normal = 0
	// verbose also writes what verbose writes. -v selects it.
	verbose = 1
	// very_verbose also writes what very_verbose writes. -vv selects it.
	very_verbose = 2
	// debug also writes what debug writes. -vvv selects it.
	debug = 3
}

// Answerer answers prompts in place of a person, as a test's scripted
// answers do.
pub interface Answerer {
mut:
	answer(question string) !string
}

// Console is a command's terminal: its arguments, options and output.
@[heap]
pub struct Console {
pub mut:
	// args are the positional arguments after the command's name.
	args []string
	// options are --name=value and --flag (value "true").
	options map[string]string
	// repeated keeps every value of an option given more than once, such
	// as --attribute=a=1 --attribute=b=2, in order.
	repeated map[string][]string
	// verbosity is the output level. Check it before working out costly
	// detail: if c.verbosity >= .verbose { ... }.
	verbosity Verbosity = .normal
	// signals receives the signals the command traps, instead of their
	// canceling its context. It is none when the command traps none.
	signals ?chan os.Signal
	// flags are the options the command declares, with their defaults.
	flags &Flags = &Flags{}
	// input is what prompts read answers from. Without it, such as with -n
	// or when standard input isn't a terminal, prompts take their defaults
	// or fail. An Answerer answers each prompt itself.
	input ?io.Reader
mut:
	stdout io.Writer
	stderr io.Writer
	// colors are the colors each stream shows.
	out_colors terminal.Colors
	err_colors terminal.Colors
	// marks says whether messages show their markers, which they do on a
	// terminal, uncolored under NO_COLOR.
	marks bool
	// lines reads input a line at a time.
	lines &LineReader = unsafe { nil }
	// state is the display redrawing in place, and whether a prompt was
	// just answered on a terminal, so the next output starts after a blank
	// line.
	state &ConsoleState = &ConsoleState{}
}

@[heap]
struct ConsoleState {
mut:
	mu       &sync.Mutex = sync.new_mutex()
	board    &Board      = unsafe { nil }
	answered bool
}

// new returns a console that writes results to stdout, and messages,
// prompts and progress to stderr, and reads answers from stdin. When stdin
// is a file that isn't a terminal, such as a pipe, prompts don't wait for
// it: they take their defaults.
pub fn new(stdin ?io.Reader, stdout io.Writer, stderr io.Writer) &Console {
	mut c := &Console{
		input:  stdin
		stdout: stdout
		stderr: stderr
	}
	dumb := os.getenv('TERM') == 'dumb'
	c.marks = terminal.writer_is_terminal(stderr) && !dumb
	if input := stdin {
		if input is os.File {
			if !terminal.is_terminal(input.fd) || dumb {
				c.input = none
			}
		}
	}
	c.out_colors = terminal.writer_colors(stdout)
	c.err_colors = terminal.writer_colors(stderr)
	return c
}

// standard returns a console on the process's standard streams.
pub fn standard() &Console {
	return new(os.stdin(), os.stdout(), os.stderr())
}

// parse splits command-line words into positional arguments and options,
// for a console on the process's standard streams.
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
	mut c := standard()
	c.args = args
	c.options = options
	c.repeated = repeated
	return *c
}

// capture sends the console's output to buffers, which output and
// error_output read, for a test or a scheduled command.
pub fn (mut c Console) capture() {
	c.stdout = &Buffer{}
	c.stderr = &Buffer{}
	c.out_colors = .plain
	c.err_colors = .plain
	c.marks = false
	c.input = none
}

// is_captured reports whether the console writes to buffers.
pub fn (c &Console) is_captured() bool {
	return c.stdout is Buffer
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

// interactive reports whether someone can answer a prompt.
pub fn (c &Console) interactive() bool {
	if _ := c.input {
		return true
	}
	return false
}

// stdout_writer returns standard output, for code that writes to a
// writer itself, such as a CSV encoder. It writes nothing when quiet.
pub fn (c &Console) stdout_writer() io.Writer {
	if c.verbosity == .quiet {
		return Discard{}
	}
	return c.stdout
}

// stderr_writer returns standard error. It writes nothing when quiet.
pub fn (c &Console) stderr_writer() io.Writer {
	if c.verbosity == .quiet {
		return Discard{}
	}
	return c.stderr
}

// stdout_colors returns the colors standard output shows.
pub fn (c &Console) stdout_colors() terminal.Colors {
	return c.out_colors
}

// stderr_colors returns the colors standard error shows.
pub fn (c &Console) stderr_colors() terminal.Colors {
	return c.err_colors
}

fn write_to(w io.Writer, text string) {
	mut out := w
	out.write(text.bytes()) or {}
	// A file buffers what's written, which a terminal must show at once.
	if mut out is os.File {
		out.flush()
	}
}

// space_after_prompt leaves one blank line after a prompt answered on a
// terminal, before whatever comes next.
fn (mut c Console) space_after_prompt() {
	mut state := c.state
	state.mu.lock()
	answered := state.answered
	state.answered = false
	state.mu.unlock()
	if answered {
		write_to(c.stderr, '\n')
	}
}

fn (mut c Console) set_answered(answered bool) {
	mut state := c.state
	state.mu.lock()
	state.answered = answered
	state.mu.unlock()
}

// line writes text and a newline to standard output.
pub fn (mut c Console) line(text string) {
	if c.verbosity != .quiet {
		c.space_after_prompt()
	}
	w := c.stdout_writer()
	c.above(fn [w, text] () {
		write_to(w, text + '\n')
	})
}

// new_line writes a blank line to standard output.
pub fn (mut c Console) new_line() {
	c.line('')
}

// table writes rows to standard output in a table with a border, under
// headers. Each row has a cell for each header, and a cell may hold
// several lines. On a terminal, the table wraps to its width. Cells
// painted with paint line up by the text they show.
pub fn (mut c Console) table(headers []string, rows [][]string) {
	if c.verbosity != .quiet {
		c.space_after_prompt()
	}
	w := c.stdout_writer()
	text := terminal.boxed(headers, rows, terminal.columns(c.stdout))
	c.above(fn [w, text] () {
		write_to(w, text)
	})
}

// Tone is a color role Laravel's own commands use, such as success for
// migrations that ran.
pub type Tone = terminal.Tone

// paint styles text with a tone when standard output shows colors, and
// returns it as it is otherwise, to pass to line or table.
pub fn (c &Console) paint(tone terminal.Tone, text string) string {
	return tone.paint(text, c.out_colors)
}

// info writes a neutral message to standard error, after ●.
pub fn (mut c Console) info(message string) {
	c.message('●', .info, message)
}

// success writes that something worked, after ◆.
pub fn (mut c Console) success(message string) {
	c.message('◆', .success, message)
}

// step writes a step the command is on, after ◇.
pub fn (mut c Console) step(message string) {
	c.message('◇', .success, message)
}

// warn writes something that may need attention, after ▲.
pub fn (mut c Console) warn(message string) {
	c.message('▲', .warning, message)
}

// error writes that something failed, after ■. Unlike the other output,
// it writes even when quiet.
pub fn (mut c Console) error(message string) {
	c.write(c.stderr, true, '■', .error, message)
}

// note writes a titled message, as info does, with body under title.
pub fn (mut c Console) note(title string, body string) {
	c.info(title + '\n' + body)
}

// verbose writes a plain line of detail to standard error from -v on.
pub fn (mut c Console) verbose(message string) {
	c.detail(.verbose, message)
}

// very_verbose writes a plain line of detail from -vv on.
pub fn (mut c Console) very_verbose(message string) {
	c.detail(.very_verbose, message)
}

// debug writes a plain line of detail at -vvv.
pub fn (mut c Console) debug(message string) {
	c.detail(.debug, message)
}

fn (mut c Console) detail(level Verbosity, message string) {
	if int(c.verbosity) >= int(level) {
		c.space_after_prompt()
		w := c.stderr
		c.above(fn [w, message] () {
			write_to(w, message + '\n')
		})
	}
}

fn (mut c Console) message(marker string, tone terminal.Tone, message string) {
	c.write(c.stderr_writer(), c.verbosity != .quiet, marker, tone, message)
}

// write writes a message to w, standard error or nothing when quiet. On a
// terminal, the marker comes first and the message's later lines are
// indented under its first.
fn (mut c Console) write(w io.Writer, writes bool, marker string, tone terminal.Tone, message string) {
	if writes {
		c.space_after_prompt()
	}
	mut text := message
	if c.marks {
		text = terminal.marked(tone.paint(marker, c.err_colors), message)
	}
	c.above(fn [w, text] () {
		write_to(w, text + '\n')
	})
}

// output returns what a captured console wrote to standard output.
pub fn (c &Console) output() string {
	return buffer_text(c.stdout)
}

// buffer_text returns what a Buffer kept, or '' for another writer.
fn buffer_text(w io.Writer) string {
	if w is Buffer {
		mut b := w
		b.mu.lock()
		defer {
			b.mu.unlock()
		}
		return b.data.bytestr()
	}
	return ''
}

// error_output returns what a captured console wrote to standard error.
pub fn (c &Console) error_output() string {
	return buffer_text(c.stderr)
}

// Buffer keeps what a console writes, for a test.
@[heap]
pub struct Buffer {
mut:
	mu   &sync.Mutex = sync.new_mutex()
	data []u8
}

pub fn (mut b Buffer) write(buf []u8) !int {
	b.mu.lock()
	b.data << buf
	b.mu.unlock()
	return buf.len
}

pub fn (b &Buffer) str() string {
	mut buffer := unsafe { b }
	buffer.mu.lock()
	defer {
		buffer.mu.unlock()
	}
	return b.data.bytestr()
}

// len is how many bytes the buffer holds.
pub fn (b &Buffer) len() int {
	return b.str().len
}

// Discard writes nothing.
pub struct Discard {}

pub fn (d Discard) write(buf []u8) !int {
	return buf.len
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

// unwrap returns the error the exit carries, or none.
pub fn (e ExitError) unwrap() IError {
	if err := e.err {
		return err
	}
	return none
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

// UsageError is a mistake on the command line that a command finds
// itself, such as an option's value it doesn't take. Laravel prints the
// message with the command's usage and exits with status 2, as it does
// for an option the command doesn't have.
pub struct UsageError {
	Error
	message string
}

// usage returns a UsageError. Write the message as an error, in lower case
// without a final period:
//
//	return console.usage('`--visibility` must be `public` or `private`, not `${v}`')
pub fn usage(message string) IError {
	return UsageError{
		message: message
	}
}

// msg returns the message, without the usage.
pub fn (e UsageError) msg() string {
	return e.message
}

// shutdown_signals are the signals that ask a process to stop gracefully,
// SIGINT and SIGTERM, for a command's signals to trap so it can finish its
// work before it exits.
pub fn shutdown_signals() []os.Signal {
	return [os.Signal.int, os.Signal.term]
}

fn one_line(text string) string {
	return text.replace('\n', ' ')
}

fn join_lines(lines []string, separator string) string {
	mut b := strings.new_builder(64)
	for i, line in lines {
		if i > 0 {
			b.write_string(separator)
		}
		b.write_string(line)
	}
	return b.str()
}
