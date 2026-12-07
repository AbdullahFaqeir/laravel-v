module console

import os
import sync
import time
import laravel.terminal

// Progress is a live progress bar for work of a known size, or a spinner
// for work of unknown length. Start one with progress or spinner, update
// it with advance, message or hint, and end it with finish, cancel or
// fail.
//
// On a terminal, it redraws in place on standard error, and the command's
// other output goes above it. Elsewhere, such as in a log or a test, only
// its last message is written.
@[heap]
pub struct Progress {
mut:
	b &Board = unsafe { nil }
	// total is how much work there is, or -1 for a spinner.
	total int
	// These change under b.mu.
	done    int
	message string
	hint    string
	ended   bool
}

// ProgressGroup shows several bars and spinners at once under a heading.
// Start one with progress_group, add bars and spinners with progress and
// spinner, end each of them, and end the group with finish, cancel or
// fail. A bar that ends leaves the group, with its message above it, and
// the group ends as the worst of its bars did, even with finish.
@[heap]
pub struct ProgressGroup {
mut:
	b       &Board = unsafe { nil }
	message string
	// These change under b.mu.
	outcome Outcome
	ended   bool
}

// Outcome is how a display ended, from best to worst.
enum Outcome {
	finished
	cancelled
	failed
}

// Board is what redraws in place below the command's output: a lone bar
// or spinner, or a group's heading and its bars and spinners.
@[heap]
struct Board {
mut:
	c &Console = unsafe { nil }
	// group is the group the board shows, or nil for a lone display.
	group &ProgressGroup = unsafe { nil }
	mu    &sync.Mutex    = sync.new_mutex()
	bars  []&Progress
	frame int
	drawn time.Time
	// rows is how many rows the last draw took, to redraw over them.
	rows int
	// stop ends the animation, and stopped closes once it has.
	stop     chan bool
	animated bool
	spinner  thread
	// hide stops the log's lines going above the board.
	hide ?fn ()
}

// progress_width is the bar's width, in cells.
const progress_width = 24

// progress_frames are the spinner's frames, which advance with each draw.
const progress_frames = ['◒', '◐', '◓', '◑']

// progress starts a bar for total units of work, labelled message. Call
// advance as units finish, and end it with finish, cancel or fail:
//
//	mut bar := c.progress(drafts.len, 'Deleting drafts...')
//	for draft in drafts {
//		model.delete(ctx, draft) or {
//			bar.fail("Couldn't delete the drafts.")
//			return err
//		}
//		bar.advance(1)
//	}
//	bar.finish('Drafts deleted.')
//
// Run one top-level display at a time; for several, use progress_group.
pub fn (mut c Console) progress(total int, message string) &Progress {
	return c.lone(if total > 0 { total } else { 0 }, message)
}

// spinner starts a spinner for work of unknown length, labelled message.
// End it with finish, cancel or fail, or use spin.
pub fn (mut c Console) spinner(message string) &Progress {
	return c.lone(-1, message)
}

// progress_group starts a group of bars and spinners under the heading
// message:
//
//	mut group := c.progress_group('Preparing the application...')
//	mut assets := group.spinner('Building assets...')
//	mut records := group.progress(rows.len, 'Importing records...')
//	// Advance and end each of them, from any thread...
//	group.finish('Application ready.')
pub fn (mut c Console) progress_group(message string) &ProgressGroup {
	mut b := &Board{
		c: unsafe { &c }
	}
	mut g := &ProgressGroup{
		b:       b
		message: message
	}
	b.group = g
	b.show(true)
	return g
}

// spin runs work with a spinner labelled message, and ends it with message,
// as finished, or as failed when work fails:
//
//	users := c.spin('Loading users...', fn [ctx] () ![]User {
//		return model.query[User]().get(ctx)
//	})!
pub fn (mut c Console) spin[T](message string, work fn () !T) !T {
	mut spinner := c.spinner(message)
	value := work() or {
		spinner.fail(message)
		return err
	}
	spinner.finish(message)
	return value
}

// progress_each runs work on each item with a bar labelled message, which
// advances by one after each item and finishes when they all succeed:
//
//	c.progress_each('Deleting drafts...', drafts, fn [ctx] (draft Post, mut bar console.Progress) ! {
//		bar.message('Deleting ${draft.title}...')
//		model.delete(ctx, draft)!
//	})!
//
// work may change the bar's label or hint. At the first error, it stops,
// ends the bar with its label, as cancelled for a canceled context or a
// passed deadline and as failed otherwise, and returns the error.
pub fn (mut c Console) progress_each[T](message string, items []T, work fn (T, mut Progress) !) ! {
	mut bar := c.progress(items.len, message)
	for item in items {
		work(item, mut bar) or {
			mut ending := Outcome.failed
			if is_context_error(err) {
				ending = .cancelled
			}
			bar.end(ending, bar.label())
			return err
		}
		bar.advance(1)
	}
	bar.finish(message)
}

// is_context_error reports a canceled context or a passed deadline.
fn is_context_error(err IError) bool {
	return err.msg() in ['context canceled', 'context deadline exceeded']
}

// progress adds a bar for total units of work to the group, as the
// console's progress does.
pub fn (mut g ProgressGroup) progress(total int, message string) &Progress {
	return g.add(if total > 0 { total } else { 0 }, message)
}

// spinner adds a spinner to the group, as the console's spinner does.
pub fn (mut g ProgressGroup) spinner(message string) &Progress {
	return g.add(-1, message)
}

fn (mut g ProgressGroup) add(total int, message string) &Progress {
	mut b := g.b
	mut p := &Progress{
		b:       b
		total:   total
		message: message
	}
	b.mu.lock()
	defer {
		b.mu.unlock()
	}
	if g.ended {
		p.ended = true
		return p
	}
	b.bars << p
	if b.shown() {
		b.draw()
	}
	return p
}

// finish ends the group and writes message after ◆, unless one of its
// bars or spinners was cancelled or failed.
pub fn (mut g ProgressGroup) finish(message string) {
	g.end(.finished, message)
}

// cancel ends the group and writes message after ▲, unless one of its
// bars or spinners failed.
pub fn (mut g ProgressGroup) cancel(message string) {
	g.end(.cancelled, message)
}

// fail ends the group and writes message after ■. Return an error from the
// command too, for it to exit with a status other than 0.
pub fn (mut g ProgressGroup) fail(message string) {
	g.end(.failed, message)
}

// end stops the group's display and writes message in its place. The bars
// and spinners still running leave without a message. Only the first end
// writes.
fn (mut g ProgressGroup) end(ending_in Outcome, message string) {
	mut b := g.b
	b.mu.lock()
	if g.ended {
		b.mu.unlock()
		return
	}
	g.ended = true
	ending := if int(g.outcome) > int(ending_in) { g.outcome } else { ending_in }
	for mut p in b.bars {
		p.ended = true
	}
	b.bars = []
	b.mu.unlock()
	b.close()
	mut c := b.c
	c.ended(ending, message)
}

fn (mut c Console) lone(total int, message string) &Progress {
	mut b := &Board{
		c: unsafe { &c }
	}
	mut p := &Progress{
		b:       b
		total:   total
		message: message
	}
	b.bars = [p]
	b.show(total < 0)
	return p
}

// show draws the board and keeps it below the output, on a terminal. An
// animated board redraws itself as its spinners turn.
fn (mut b Board) show(animate bool) {
	mut c := b.c
	if !c.animates() {
		return
	}
	c.space_after_prompt()
	mut state := c.state
	state.mu.lock()
	state.board = b
	state.mu.unlock()
	// On the process's standard error, the log's lines, which go through
	// terminal.stderr, go above the board.
	if c.stderr is os.File && c.stderr.fd == 2 {
		mut shown := c
		b.hide = terminal.show(fn [mut shown] (write fn ()) {
			shown.above(write)
		})
	}
	b.mu.lock()
	b.draw()
	b.mu.unlock()
	if animate {
		b.stop = chan bool{cap: 1}
		b.animated = true
		b.spinner = spawn b.spin()
	}
}

// animates reports whether displays redraw in place: on a terminal, unless
// the command is quiet.
fn (c &Console) animates() bool {
	return c.marks && c.verbosity != .quiet
}

fn (mut b Board) spin() {
	for {
		select {
			_ := <-b.stop {
				return
			}
			80 * time.millisecond {
				b.mu.lock()
				if b.shown() {
					b.draw()
				}
				b.mu.unlock()
			}
		}
	}
}

// shown reports whether the board is the console's display.
fn (b &Board) shown() bool {
	mut state := b.c.state
	state.mu.lock()
	defer {
		state.mu.unlock()
	}
	return voidptr(state.board) == voidptr(b)
}

// close stops the board's animation and clears it from the terminal.
fn (mut b Board) close() {
	if b.animated {
		b.stop <- true
		b.spinner.wait()
		b.animated = false
	}
	if hide := b.hide {
		hide()
	}
	mut state := b.c.state
	state.mu.lock()
	mine := voidptr(state.board) == voidptr(b)
	if mine {
		state.board = unsafe { nil }
	}
	state.mu.unlock()
	if mine {
		b.mu.lock()
		text := b.clear()
		write_to(b.c.stderr, text)
		b.mu.unlock()
	}
}

// advance adds n to the units done. Threads may call it at once.
pub fn (mut p Progress) advance(n int) {
	mut b := p.b
	b.mu.lock()
	defer {
		b.mu.unlock()
	}
	p.done += n
	// A draw for every unit would flood the terminal in a fast loop.
	if b.shown() && !p.ended && (p.done >= p.total || time.since(b.drawn) >= 50 * time.millisecond) {
		b.draw()
	}
}

// message changes the display's label, such as to name the item it's on.
pub fn (mut p Progress) message(message string) {
	mut b := p.b
	b.mu.lock()
	p.message = message
	if b.shown() && !p.ended {
		b.draw()
	}
	b.mu.unlock()
}

// hint sets dimmed text under the display, such as the file it's on; an
// empty one removes it.
pub fn (mut p Progress) hint(text string) {
	mut b := p.b
	b.mu.lock()
	p.hint = text
	if b.shown() && !p.ended {
		b.draw()
	}
	b.mu.unlock()
}

fn (mut p Progress) label() string {
	mut b := p.b
	b.mu.lock()
	defer {
		b.mu.unlock()
	}
	return p.message
}

// finish ends the display and writes message after ◆, as success does.
pub fn (mut p Progress) finish(message string) {
	p.end(.finished, message)
}

// cancel ends the display and writes message after ▲, as warn does.
pub fn (mut p Progress) cancel(message string) {
	p.end(.cancelled, message)
}

// fail ends the display and writes message after ■, as error does. Return
// an error from the command too, for it to exit with a status other than
// 0.
pub fn (mut p Progress) fail(message string) {
	p.end(.failed, message)
}

// end stops the display and writes message in its place. A bar or spinner
// of a group leaves the group instead, and its message goes above it.
// Only the first end writes.
fn (mut p Progress) end(ending Outcome, message string) {
	mut b := p.b
	b.mu.lock()
	if p.ended {
		b.mu.unlock()
		return
	}
	p.ended = true
	b.bars = b.bars.filter(voidptr(it) != voidptr(p))
	if !isnil(b.group) {
		mut g := b.group
		if int(ending) > int(g.outcome) {
			g.outcome = ending
		}
	}
	b.mu.unlock()
	if isnil(b.group) {
		b.close()
	}
	mut c := b.c
	c.ended(ending, message)
}

// ended writes a display's last message.
fn (mut c Console) ended(ending Outcome, message string) {
	match ending {
		.cancelled { c.warn(message) }
		.failed { c.error(message) }
		.finished { c.success(message) }
	}
}

// draw replaces the board's rows. The caller holds b.mu.
fn (mut b Board) draw() {
	colors := b.c.err_colors
	frame := terminal.Tone.accent.paint(progress_frames[b.frame % progress_frames.len], colors)
	b.frame++
	b.drawn = time.now()
	mut lines := []string{}
	mut indent := ''
	if !isnil(b.group) {
		lines << frame + ' ' + one_line(b.group.message)
		indent = '  '
	}
	for p in b.bars {
		lines << indent + p.line(frame, colors)
		if p.hint != '' {
			lines << indent + '  ' + terminal.Tone.muted.paint(one_line(p.hint), colors)
		}
	}
	mut out := b.clear()
	out += lines.join('\n')
	b.rows = b.c.rows(lines)
	write_to(b.c.stderr, out)
}

// line returns the display's row: a spinner's frame and label, and a bar's
// fill and count.
fn (p &Progress) line(frame string, colors terminal.Colors) string {
	line := frame + ' ' + one_line(p.message)
	if p.total < 0 {
		return line
	}
	mut filled := progress_width
	if p.total > 0 {
		done := if p.done < p.total { p.done } else { p.total }
		filled = done * progress_width / p.total
	}
	return line + '  ' + terminal.Tone.accent.paint('━'.repeat(filled), colors) +
		terminal.Tone.muted.paint('━'.repeat(progress_width - filled), colors) + '  ${p.done}/${p.total}'
}

// clear moves to the board's first row and clears it and the rows below.
// The caller holds b.mu.
fn (mut b Board) clear() string {
	mut w := ''
	if b.rows > 1 {
		w += '\x1b[${b.rows - 1}A'
	}
	w += '\r\x1b[2K'
	if b.rows > 1 {
		w += '\x1b[J'
	}
	b.rows = 0
	return w
}

// above runs write with the display, if any, cleared first and redrawn
// after, so the output appears above it.
fn (mut c Console) above(write fn ()) {
	mut state := c.state
	state.mu.lock()
	board := state.board
	state.mu.unlock()
	if isnil(board) {
		write()
		return
	}
	mut b := board
	b.mu.lock()
	defer {
		b.mu.unlock()
	}
	write_to(c.stderr, b.clear())
	write()
	if b.shown() {
		b.draw()
	}
}
