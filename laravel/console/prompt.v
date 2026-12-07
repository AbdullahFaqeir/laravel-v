module console

import context
import io
import os
import term.termios
import laravel.mime
import laravel.terminal

// Opt sets how a prompt behaves: its default, its checks, or how it shows.
pub type Opt = fn (mut p Prompt)

// Boxed is a value of a prompt's option kept with its type's name, which
// is checked against the prompt's answers.
struct Boxed {
	ptr       voidptr
	type_name string
	text      string
}

struct CheckBox[T] {
	check fn (T) ! = unsafe { nil }
}

// Prompt is one question and the answers it takes.
@[heap]
pub struct Prompt {
mut:
	question string
	// suffix follows the question, such as [y/N].
	suffix string
	// answer is what default gives, values what defaults gives, which may
	// be none, and validators what validate gives, each of a type that
	// must be the type of the prompt's answers.
	answer     Boxed
	has_answer bool
	values     []Boxed
	has_values bool
	validators []Boxed
	// fallback and checks are the default and the checks of a prompt
	// whose answer is its text.
	fallback ?string
	checks   []fn (string) !
	required bool
	// hint shows under the question, and placeholder in the empty answer.
	hint        string
	placeholder string
	searchable  bool
	// parse turns an answer into its value, such as yes for y.
	parse ?fn (string) !string
	// secret hides what's typed.
	secret bool
	// suggest returns the suggestions for what's typed so far.
	suggest ?fn (string) []string
	// multiline takes an answer of several lines.
	multiline bool
}

// default sets the answer taken for an empty answer, or when nobody can
// answer, such as with -n. Its type is the prompt's: a string for ask and
// choice, and T for select_one.
pub fn default[T](answer T) Opt {
	boxed := box(answer)
	return fn [boxed] (mut p Prompt) {
		p.answer = boxed
		p.has_answer = true
	}
}

// defaults sets the choices multi_choice and multi_select start with,
// taken for an empty answer or when nobody can answer. With none, nothing
// is picked.
pub fn defaults[T](choices ...T) Opt {
	mut boxed := []Boxed{}
	for choice in choices {
		boxed << box(choice)
	}
	return fn [boxed] (mut p Prompt) {
		p.values << boxed
		p.has_values = true
	}
}

fn box[T](value T) Boxed {
	copied := &[]T{len: 1, init: value}
	return Boxed{
		ptr:       voidptr(copied)
		type_name: typeof[T]().name
		text:      '${value}'
	}
}

fn unbox[T](b Boxed) T {
	values := unsafe { &[]T(b.ptr) }
	return values[0]
}

// required refuses an empty answer, or a multiple choice with nothing
// picked.
pub fn required() Opt {
	return fn (mut p Prompt) {
		p.required = true
	}
}

// placeholder shows dimmed example text in the empty answer on a
// terminal. Unlike default, it isn't an answer.
pub fn placeholder(text string) Opt {
	return fn [text] (mut p Prompt) {
		p.placeholder = text
	}
}

// hint shows guidance with the question: under it on a terminal, and above
// it elsewhere.
pub fn hint(text string) Opt {
	return fn [text] (mut p Prompt) {
		p.hint = text
	}
}

// searchable filters a menu's choices as one types, on a terminal.
// Elsewhere, choices are still answered by name or number.
pub fn searchable() Opt {
	return fn (mut p Prompt) {
		p.searchable = true
	}
}

// validate checks each answer, or each choice picked, and the prompt asks
// again with check's message when it fails. T is the type of the prompt's
// answers.
pub fn validate[T](check fn (T) !) Opt {
	b := &CheckBox[T]{
		check: check
	}
	boxed := Boxed{
		ptr:       voidptr(b)
		type_name: typeof[T]().name
	}
	return fn [boxed] (mut p Prompt) {
		p.validators << boxed
	}
}

// suggest shows the suggestions that start with what's typed, ignoring
// case, on a terminal: the arrow keys pick one and Tab takes it. They
// don't limit the answer; validate does.
pub fn suggest(suggestions ...string) Opt {
	all := suggestions.clone()
	return suggest_func(fn [all] (input string) []string {
		return all.filter(it.to_lower().starts_with(input.to_lower()))
	})
}

// suggest_func shows the suggestions suggest returns for what's typed, as
// suggest does. It runs on every key, so keep it fast.
pub fn suggest_func(suggest fn (string) []string) Opt {
	return fn [suggest] (mut p Prompt) {
		p.suggest = suggest
	}
}

// multiline takes an answer of several lines for ask. On a terminal,
// Enter starts a new line, Escape shows the answer to review, and Enter
// then submits it. Elsewhere, an empty line ends the answer.
pub fn multiline() Opt {
	return fn (mut p Prompt) {
		p.multiline = true
	}
}

// NotAccepted is why a prompt didn't take an answer, which it shows before
// asking again.
struct NotAccepted {
	Error
	message string
}

fn (n NotAccepted) msg() string {
	return n.message
}

fn not_accepted(message string) IError {
	return NotAccepted{
		message: message
	}
}

// ask asks question and returns the answer, trimmed:
//
//	name := c.ask(ctx, "What is the user's name?", console.required())!
//
// When nobody can answer, it is the default, or an error without one. When
// ctx ends first, it is ctx's error.
pub fn (mut c Console) ask(ctx context.Context, question string, options ...Opt) !string {
	mut p := new_text_prompt(question, options)!
	if fallback := p.fallback {
		if fallback != '' {
			p.suffix = '[${fallback}]'
		}
	}
	return c.ask_prompt(ctx, mut p)
}

// secret asks question without showing what's typed on a terminal, such
// as for a password or a token.
pub fn (mut c Console) secret(ctx context.Context, question string, options ...Opt) !string {
	mut p := new_text_prompt(question, options)!
	p.secret = true
	return c.ask_prompt(ctx, mut p)
}

// confirm asks a yes-or-no question. An empty answer, or nobody to answer,
// is fallback.
pub fn (mut c Console) confirm(ctx context.Context, question string, fallback bool) !bool {
	if file := c.terminal_input() {
		return c.confirm_raw(ctx, file, question, fallback)
	}
	mut p := new_prompt(question, [])
	p.suffix, p.fallback = if fallback { '[Y/n]', ?string('yes') } else { '[y/N]', ?string('no') }
	p.parse = fn (answer string) !string {
		return match answer.to_lower() {
			'y', 'yes' { 'yes' }
			'n', 'no' { 'no' }
			else { not_accepted('Answer yes or no.') }
		}
	}
	answer := c.ask_prompt(ctx, mut p)!
	return answer == 'yes'
}

// terminal_input returns the input when someone answers on a terminal,
// which prompts draw on in raw mode.
fn (c &Console) terminal_input() ?os.File {
	input := c.input or { return none }
	if input is os.File && c.marks {
		return input
	}
	return none
}

// confirm_raw asks a yes-or-no question in raw mode on a terminal.
fn (mut c Console) confirm_raw(ctx context.Context, file os.File, question string, fallback bool) !bool {
	mut state := &ConfirmState{
		yes: fallback
	}
	label := fn (v bool) string {
		return if v { 'Yes' } else { 'No' }
	}
	mut con := unsafe { &c }
	c.raw(ctx, file, fn [mut con, mut state, question] () {
		colors := con.err_colors
		mut yes_choice := terminal.Tone.muted.paint('○', colors) + ' ' + terminal.Tone.muted.paint('Yes', colors)
		mut no_choice := terminal.Tone.muted.paint('○', colors) + ' ' + terminal.Tone.muted.paint('No', colors)
		if state.yes {
			yes_choice = terminal.Tone.accent.paint('●', colors) + ' Yes'
		} else {
			no_choice = terminal.Tone.accent.paint('●', colors) + ' No'
		}
		lines := [terminal.Tone.accent.paint('›', colors) + ' ' + question,
			'  ' + yes_choice + ' ' + terminal.Tone.muted.paint('/', colors) + ' ' + no_choice]
		state.rows = con.redraw(state.rows, lines, 1, terminal.width(lines[1]))
	}, fn [mut con, mut state, question] (answer string, cancelled bool) {
		con.finish(state.rows, question, answer, cancelled)
	}, fn [mut state, label] (key string) (string, bool) {
		match key {
			'\r', '\n' {
				return label(state.yes), true
			}
			'\x1b[A', '\x1b[B', '\x1b[C', '\x1b[D', '\t', ' ', 'h', 'l', 'j', 'k' {
				state.yes = !state.yes
			}
			'y', 'Y' {
				state.yes = true
			}
			'n', 'N' {
				state.yes = false
			}
			else {}
		}
		return '', false
	})!
	return state.yes
}

@[heap]
struct ConfirmState {
mut:
	yes  bool
	rows int
}

// choice asks to pick one of choices. On a terminal, they show as a menu
// for the arrow keys; elsewhere, the answer is a choice or its number,
// from 1. For labels apart from the values, or hints, use select_one.
pub fn (mut c Console) choice(ctx context.Context, question string, choices []string, options ...Opt) !string {
	return c.select_one[string](ctx, question, string_items(choices), ...options)
}

// multi_choice asks to pick any of choices, and returns them in the order
// of choices. On a terminal, Space picks and Enter submits; elsewhere, the
// answer is choices or their numbers, separated by commas:
//
//	roles := c.multi_choice(ctx, 'Which roles?', ['admin', 'editor', 'viewer'], console.defaults('editor'))!
pub fn (mut c Console) multi_choice(ctx context.Context, question string, choices []string, options ...Opt) ![]string {
	return c.multi_select[string](ctx, question, string_items(choices), ...options)
}

// Item is one choice of select_one and multi_select: the value it gives,
// the label shown, '${value}' when empty, and a dimmed hint beside it.
pub struct Item[T] {
pub:
	value T
	label string
	hint  string
}

fn item_label[T](i Item[T]) string {
	return if i.label == '' { '${i.value}' } else { i.label }
}

fn string_items(choices []string) []Item[string] {
	return choices.map(Item[string]{
		value: it
	})
}

// select_one asks to pick one of items, showing each label and hint, and
// returns its value:
//
//	env := c.select_one(ctx, 'Which environment?', [
//		console.Item[Environment]{ value: .production, label: 'Production', hint: 'Live customer traffic' },
//		console.Item[Environment]{ value: .staging, label: 'Staging', hint: 'Testing environment' },
//	], console.default(Environment.staging))!
//
// default and validate take a T. Off a terminal, or from a test's answers,
// an answer is a label or its number, from 1. It fails when the default
// isn't one of items, when nobody can answer without a default, or when
// ctx ends.
pub fn (mut c Console) select_one[T](ctx context.Context, question string, items []Item[T], options ...Opt) !T {
	mut p, mut menu := new_menu[T](question, items, options)!
	mut at := -1
	if p.has_answer {
		answer := default_of[T](p)!
		at = menu.index(answer)
		if at < 0 {
			return error("console: the default ${p.answer.text} of the prompt ${mime.go_quote(question)} isn't one of its choices")
		}
	}
	if file := c.terminal_input() {
		indexes := c.menu(ctx, file, mut p, menu.lines, false, if at < 0 { 0 } else { at },
			[]bool{}, fn [menu] [T](indexes []int) ! {
			menu.accept(indexes)!
		})!
		return items[indexes[0]].value
	}
	if !c.interactive() {
		if at < 0 {
			return unanswered(question, 'a default')
		}
		return items[at].value
	}
	mut picked := &PickedOne{
		index: at
	}
	p.parse = fn [menu, at, mut picked] [T](answer string) !string {
		mut i := at
		if answer != '' || at < 0 {
			i = menu.find(answer)
			if i < 0 {
				return not_accepted('Choose one of the options, by its name or its number.')
			}
		}
		menu.accept([i])!
		picked.index = i
		return menu.lines[i].label
	}
	if at >= 0 {
		p.suffix = '[' + menu.lines[at].label + ']'
	}
	c.list_choices(menu.lines)
	c.ask_prompt(ctx, mut p)!
	return items[picked.index].value
}

@[heap]
struct PickedOne {
mut:
	index int
}

@[heap]
struct PickedMany {
mut:
	indexes []int
}

// multi_select asks to pick any of items, showing each label and hint,
// and returns their values in the order of items. defaults and validate
// take T values. Off a terminal, or from a test's answers, the answer is
// labels or their numbers, separated by commas.
pub fn (mut c Console) multi_select[T](ctx context.Context, question string, items []Item[T], options ...Opt) ![]T {
	mut p, mut menu := new_menu[T](question, items, options)!
	mut defaults := p.values.clone()
	if p.has_answer {
		defaults << p.answer
	}
	mut picked := []bool{len: items.len}
	for value in defaults {
		if value.type_name != typeof[T]().name {
			return mistyped[T](question, value)
		}
		choice := unbox[T](value)
		i := menu.index(choice)
		if i < 0 {
			return error("console: the default ${value.text} of the prompt ${mime.go_quote(question)} isn't one of its choices")
		}
		picked[i] = true
	}
	mut starting := []int{}
	for i, yes in picked {
		if yes {
			starting << i
		}
	}
	if file := c.terminal_input() {
		indexes := c.menu(ctx, file, mut p, menu.lines, true, 0, picked, fn [menu] [T](indexes []int) ! {
			menu.accept(indexes)!
		})!
		return indexes.map(items[it].value)
	}
	if !c.interactive() {
		if !p.has_values && !p.has_answer {
			return unanswered(question, 'defaults')
		}
		return starting.map(items[it].value)
	}
	mut chosen := &PickedMany{
		indexes: starting.clone()
	}
	p.parse = fn [menu, starting, mut chosen] [T](answer string) !string {
		mut named := starting.clone()
		if answer != '' {
			named = []int{}
			for part_text in answer.split(',') {
				part := part_text.trim_space()
				if part == '' {
					continue
				}
				i := menu.find(part)
				if i < 0 {
					return not_accepted('Choose from the options, by their names or numbers, separated by commas.')
				}
				if i !in named {
					named << i
				}
			}
			named.sort()
		}
		menu.accept(named)!
		chosen.indexes = named
		return answer
	}
	if starting.len > 0 {
		p.suffix = '[' + starting.map(menu.lines[it].label).join(', ') + ']'
	}
	c.list_choices(menu.lines)
	c.ask_prompt(ctx, mut p)!
	return chosen.indexes.map(items[it].value)
}

// Choices is a menu's items and the checks each pick must pass.
@[heap]
struct Choices[T] {
	items    []Item[T]
	lines    []MenuItem
	required bool
	checks   []fn (T) !
}

// new_menu returns a menu's prompt and its choices. The prompt's own
// default and checks stay unset, since the menu checks the values picked.
fn new_menu[T](question string, items []Item[T], options []Opt) !(&Prompt, &Choices[T]) {
	mut p := new_prompt(question, options)
	checks := checks_of[T](p)!
	mut lines := []MenuItem{}
	for choice in items {
		lines << MenuItem{
			label: item_label(choice)
			hint:  choice.hint
		}
	}
	menu := &Choices[T]{
		items:    items
		lines:    lines
		required: p.required
		checks:   checks
	}
	p.required = false
	return p, menu
}

// index returns the index of the item whose value is value, or -1.
fn (m &Choices[T]) index(value T) int {
	for i, choice in m.items {
		if choice.value == value {
			return i
		}
	}
	return -1
}

// find returns the index of the item an answer names, by its label or its
// number in the list, or -1.
fn (m &Choices[T]) find(answer string) int {
	if answer != '' && answer.bytes().all(it.is_digit() || it == `+` || it == `-`) {
		n := answer.int()
		if '${n}' == answer.trim_left('+') && n >= 1 && n <= m.items.len {
			return n - 1
		}
	}
	for i, line in m.lines {
		if line.label == answer {
			return i
		}
	}
	return -1
}

// accept fails with the message to show when the items picked aren't
// accepted.
fn (m &Choices[T]) accept(indexes []int) ! {
	if m.required && indexes.len == 0 {
		return not_accepted('Choose at least one option.')
	}
	for index in indexes {
		for check in m.checks {
			check(m.items[index].value)!
		}
	}
}

// list_choices numbers the items on standard error, for a person to answer
// by number off a terminal.
fn (mut c Console) list_choices(lines []MenuItem) {
	input := c.input or { return }
	if input is Answerer {
		return
	}
	for i, line in lines {
		hint_text := if line.hint != '' {
			'  ' + terminal.Tone.muted.paint(line.hint, c.err_colors)
		} else {
			''
		}
		write_to(c.stderr, '  ${terminal.Tone.muted.paint('${i + 1})', c.err_colors)} ${line.label}${hint_text}\n')
	}
}

fn new_prompt(question string, options []Opt) &Prompt {
	mut p := &Prompt{
		question: question
	}
	for option in options {
		option(mut p)
	}
	return p
}

// new_text_prompt returns a prompt whose answer is its text, with its
// default and checks as strings.
fn new_text_prompt(question string, options []Opt) !&Prompt {
	mut p := new_prompt(question, options)
	if p.has_answer {
		p.fallback = default_of[string](p)!
	}
	p.checks = checks_of[string](p)!
	return p
}

// default_of returns the prompt's default as a T.
fn default_of[T](p &Prompt) !T {
	if p.answer.type_name != typeof[T]().name {
		return mistyped[T](p.question, p.answer)
	}
	return unbox[T](p.answer)
}

// mistyped is the error of a prompt's default that isn't of the type T
// of its answers.
fn mistyped[T](question string, value Boxed) IError {
	return error('console: the default ${value.text} of the prompt ${mime.go_quote(question)} is a ${value.type_name}, but its answers are ${typeof[T]().name}')
}

// unanswered is the error of a prompt that needs an answer when nobody can
// give one, and without the default it names, such as "a default".
fn unanswered(question string, fallback string) IError {
	return error('the prompt `${question}` needs an answer, but nobody can give one: pass the value as an option, or give the prompt ${fallback}')
}

// checks_of returns the prompt's validate checks, which take a T.
fn checks_of[T](p &Prompt) ![]fn (T) ! {
	mut checks := []fn (T) !{}
	for validator in p.validators {
		if validator.type_name != typeof[T]().name {
			return error("console: the prompt ${mime.go_quote(p.question)} validates its answers as ${validator.type_name}, but they're ${typeof[T]().name}")
		}
		b := unsafe { &CheckBox[T](validator.ptr) }
		checks << b.check
	}
	return checks
}

// check returns an answer's value, or why the prompt doesn't take it.
fn (p &Prompt) check(answer string) !string {
	if answer == '' {
		if fallback := p.fallback {
			return fallback
		}
		if p.required {
			return not_accepted('An answer is required.')
		}
	}
	mut value := answer
	if parse := p.parse {
		value = parse(answer)!
	}
	for check in p.checks {
		check(value)!
	}
	return value
}

// ask_prompt asks until the answer is one the prompt takes.
fn (mut c Console) ask_prompt(ctx context.Context, mut p Prompt) !string {
	mut input := c.input or {
		fallback := p.fallback or { return unanswered(p.question, 'a default') }
		return fallback
	}
	if mut input is Answerer {
		answer := input.answer(p.question)!
		return p.check(answer.trim_space()) or {
			return error('the answer `${answer}` to `${p.question}` isn\'t accepted: ${err.msg()}')
		}
	}
	if file := c.terminal_input() {
		if !p.secret {
			return c.edit(ctx, file, mut p)
		}
	}
	c.space_after_prompt()
	if p.hint != '' {
		write_to(c.stderr, terminal.Tone.muted.paint('  ' + p.hint, c.err_colors) + '\n')
	}
	mut tone := terminal.Tone.accent
	for {
		mut question := p.question
		if p.suffix != '' {
			question += ' ' + terminal.Tone.muted.paint(p.suffix, c.err_colors)
		}
		if c.marks {
			question = tone.paint('›', c.err_colors) + ' ' + question
		}
		write_to(c.stderr, question + ' ')
		mut read := c.read_line(ctx, p.secret)
		for p.multiline && read.ok() && read.line.trim_space() != '' {
			next := c.read_line(ctx, false)
			if next.line.trim_space() != '' {
				read = LineRead{
					line: read.line + next.line
					err:  next.err
					eof:  next.eof
				}
			} else {
				read = LineRead{
					line: read.line
					err:  next.err
					eof:  next.eof
				}
				break
			}
		}
		mut cx := ctx
		if !(cx.err() is none) {
			write_to(c.stderr, '\n')
			return cx.err()
		}
		if err := read.err {
			return err
		}
		if p.secret || read.eof {
			// The terminal didn't echo the Enter key.
			write_to(c.stderr, '\n')
		}
		value := p.check(read.line.trim_space()) or {
			if read.eof {
				return error('the prompt `${p.question}` needs an answer: ${err.msg()}')
			}
			tone = .warning
			if c.marks {
				write_to(c.stderr, '  ' + terminal.Tone.warning.paint('▲', c.err_colors) + ' ' + err.msg() + '\n')
			} else {
				write_to(c.stderr, '  ' + err.msg() + '\n')
			}
			continue
		}
		if c.marks {
			c.set_answered(true)
		} else {
			write_to(c.stderr, '\n')
		}
		return value
	}
	return ''
}

// interrupted is Ctrl+C pressed while a prompt has the terminal, or a
// trapped SIGINT or SIGTERM while it waits.
const interrupted_code = 130

fn interrupted() IError {
	return ExitError{
		code: interrupted_code
	}
}

// LineRead is a line read from the input, with its newline, and whether
// the input ended after it.
struct LineRead {
	line string
	err  ?IError
	eof  bool
}

// read_line reads a line of the input, or returns early when ctx ends or
// the command's trapped SIGINT or SIGTERM arrives. The read then stays
// blocked, so the command should return. Other trapped signals that arrive
// while it waits are dropped. A secret line isn't shown as it's typed on a
// terminal.
fn (mut c Console) read_line(ctx context.Context, secret bool) LineRead {
	input := c.input or { return LineRead{
		err: error('console: no input')
	} }
	if isnil(c.lines) {
		c.lines = &LineReader{
			reader: input
		}
	}
	lines := chan LineRead{cap: 1}
	mut reader := c.lines
	mut fd := -1
	if secret && input is os.File && terminal.is_terminal(input.fd) {
		fd = input.fd
	}
	// The terminal shows what's typed again however the read ends, as a
	// trapped signal or ctx may end it first. A defer runs at the end of
	// its block, so this one is outside the if.
	mut saved := ?termios.Termios(none)
	if fd >= 0 {
		saved = without_echo(fd) or { return LineRead{
			err: err
		} }
	}
	defer {
		if state := saved {
			restore(fd, state)
		}
	}
	spawn fn [mut reader, lines, fd] () {
		if fd >= 0 {
			lines <- read_secret(fd)
			return
		}
		lines <- reader.next()
	}()
	signals := c.signals or { chan os.Signal{} }
	mut cx := ctx
	done := cx.done()
	for {
		select {
			read := <-lines {
				return read
			}
			_ := <-done {
				return LineRead{
					err: cx.err()
				}
			}
			sig := <-signals {
				// A command that traps Ctrl+C still stops at a prompt, as
				// it does in a menu, since its context never ends.
				if sig == .int || sig == .term {
					write_to(c.stderr, '\n')
					return LineRead{
						err: interrupted()
					}
				}
			}
		}
	}
	return LineRead{}
}

fn (r LineRead) ok() bool {
	if _ := r.err {
		return false
	}
	return true
}

// LineReader reads an input a line at a time.
@[heap]
struct LineReader {
mut:
	reader io.Reader
	buf    []u8
	ended  bool
}

// next returns the next line, with its newline, or what's left at the end
// with eof set.
fn (mut l LineReader) next() LineRead {
	for {
		at := l.buf.index(`\n`)
		if at >= 0 {
			line := l.buf[..at + 1].bytestr()
			l.buf = l.buf[at + 1..].clone()
			return LineRead{
				line: line
			}
		}
		if l.ended {
			line := l.buf.bytestr()
			l.buf.clear()
			return LineRead{
				line: line
				eof:  true
			}
		}
		mut chunk := []u8{len: 4096}
		n := l.reader.read(mut chunk) or {
			if err is io.Eof || err is os.Eof || err.msg() == 'EOF' {
				l.ended = true
				continue
			}
			line := l.buf.bytestr()
			l.buf.clear()
			return LineRead{
				line: line
				err:  err
			}
		}
		if n <= 0 {
			l.ended = true
			continue
		}
		l.buf << chunk[..n]
	}
	return LineRead{}
}
