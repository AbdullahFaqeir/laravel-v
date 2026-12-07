// The Go port's terminal_linux_test.go: prompts, tables and progress on a
// pseudo-terminal, which the test types keys into and reads.
module console

import context
import os
import sync
import time
import term.termios
import laravel.log
import laravel.terminal

#include <stdlib.h>
#include <fcntl.h>

fn C.posix_openpt(flags int) int
fn C.grantpt(fd int) int
fn C.unlockpt(fd int) int
fn C.ptsname(fd int) &char
fn C.dup(fd int) int
fn C.dup2(fd int, fd2 int) int

// Screen is a pseudo-terminal: the console reads keys from it and draws
// on it, and the test types and reads what was drawn.
@[heap]
struct Screen {
mut:
	master int
	tty    os.File
	mu     &sync.Mutex = sync.new_mutex()
	drawn  []u8
}

fn open_screen() &Screen {
	os.setenv('TERM', 'xterm-256color', true)
	os.setenv('NO_COLOR', '1', true)
	os.unsetenv('COLORTERM')
	master := C.posix_openpt(C.O_RDWR | C.O_NOCTTY)
	assert master >= 0, 'no pseudo-terminals here'
	assert C.grantpt(master) == 0
	assert C.unlockpt(master) == 0
	name := unsafe { cstring_to_vstring(C.ptsname(master)) }
	tty := os.open_file(name, 'r+') or { panic(err) }
	mut s := &Screen{
		master: master
		tty:    tty
	}
	spawn fn [mut s] () {
		mut buf := []u8{len: 4096}
		for {
			n := C.read(s.master, unsafe { &buf[0] }, 4096)
			if n <= 0 {
				return
			}
			s.mu.lock()
			s.drawn << buf[..n]
			s.mu.unlock()
		}
	}()
	return s
}

// type_keys sends each key in turn, as someone pressing them would.
fn (s &Screen) type_keys(keys ...string) {
	for key in keys {
		time.sleep(20 * time.millisecond)
		C.write(s.master, key.str, key.len)
	}
}

fn (mut s Screen) output() string {
	time.sleep(50 * time.millisecond)
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	return s.drawn.bytestr()
}

fn (s &Screen) console(with_input bool) &Console {
	if with_input {
		return new(s.tty, s.tty, s.tty)
	}
	return new(none, s.tty, s.tty)
}

fn timeout(d time.Duration) context.Context {
	mut background := context.background()
	ctx, _ := context.with_timeout(mut background, d)
	return ctx
}

fn local_mode(tty os.File) termios.TcFlag {
	mut mode := termios.Termios{}
	termios.tcgetattr(tty.fd, mut mode)
	return mode.c_lflag
}

fn wait_mode(tty os.File, check fn (termios.TcFlag) bool) {
	deadline := time.now().add(time.second)
	for time.now() < deadline {
		if check(local_mode(tty)) {
			return
		}
		time.sleep(5 * time.millisecond)
	}
	assert false, 'timed out waiting for the terminal mode to change'
}

fn test_suggestions_complete_the_answer_on_a_terminal() {
	for keys, want in {
		'r|\t|\r':          'Rust'
		'\x1b[B|\x1b[B|\r': 'Rust'
		'Zig|\r':           'Zig'
		'r\t\r':            'Rust'
	} {
		mut s := open_screen()
		mut c := s.console(true)
		spawn s.type_keys(...keys.split('|'))
		answer := c.ask(timeout(2 * time.second), 'Which language?', suggest('Go', 'Rust',
			'TypeScript')) or { 'error: ${err}' }
		assert answer == want, keys
		out := s.output()
		assert out.contains('› Which language?\r\n  ${want}\r\n'), out
	}
}

fn test_multiline_answers_on_a_terminal() {
	mut s := open_screen()
	mut c := s.console(true)
	spawn s.type_keys('A blog', '\r', 'for cats', '\x1b', '\r')
	assert c.ask(timeout(2 * time.second), 'Describe your project', multiline(), required())! == 'A blog\nfor cats'
	out := s.output()
	assert out.contains('› Describe your project\r\n  A blog\r\n  for cats\r\n'), out
}

fn test_a_table_lines_up_cells_by_the_text_they_show() {
	mut s := open_screen()
	os.unsetenv('NO_COLOR')
	mut c := s.console(false)
	c.table(['Status', 'Run'], [[c.paint(.success, 'Completed'), '1'],
		[c.paint(.error, 'Failed'), '2']])
	want := '┌───────────┬─────┐\r\n' + '│ Status    ┆ Run │\r\n' + '╞═══════════╪═════╡\r\n' +
		'│ \x1b[38;5;42mCompleted\x1b[0m ┆ 1   │\r\n' + '│ \x1b[38;5;204mFailed\x1b[0m    ┆ 2   │\r\n' +
		'└───────────┴─────┘\r\n'
	assert s.output() == want
}

fn test_progress_draws_a_bar_and_ends_with_its_message() {
	mut s := open_screen()
	mut c := s.console(false)
	mut bar := c.progress(4, 'Deleting drafts...')
	bar.advance(2)
	c.warn('Skipped a locked draft.')
	bar.advance(2)
	bar.finish('Drafts deleted.')
	out := s.output()
	for want in ['Deleting drafts...  ' + '━'.repeat(24) + '  0/4', '\r\x1b[2K▲ Skipped a locked draft.\r\n',
		'  4/4', '\r\x1b[2K◆ Drafts deleted.\r\n'] {
		assert out.contains(want), out
	}
	assert out.ends_with('◆ Drafts deleted.\r\n'), out
}

fn test_a_progress_hint_shows_under_the_bar() {
	mut s := open_screen()
	mut c := s.console(false)
	mut bar := c.progress(2, 'Importing users...')
	bar.hint('users.csv')
	bar.advance(1)
	bar.hint('')
	bar.advance(1)
	bar.finish('Imported.')
	out := s.output()
	assert out.contains('  0/2\r\n  users.csv'), out
	last := out[out.last_index('2/2') or { 0 }..]
	assert !last.contains('users.csv') && out.ends_with('◆ Imported.\r\n'), last
}

fn test_spin_fails_with_its_message_on_a_terminal() {
	mut s := open_screen()
	mut c := s.console(false)
	if _ := c.spin[int]('Loading users...', fn () !int {
		time.sleep(200 * time.millisecond)
		return error('the database is down')
	})
	{
		assert false, 'spin returned no error'
	}
	out := s.output()
	assert out.contains('◐ Loading users...') && out.ends_with('\r\x1b[2K■ Loading users...\r\n'), out
}

struct MenuCase {
	keys    []string
	want    string
	showing string
}

fn test_menus_on_a_terminal() {
	roles := ['admin', 'editor', 'viewer', 'billing']
	no_admin := validate[string](fn (role string) ! {
		if role == 'admin' {
			return error('Pick a role without full access.')
		}
	})
	cases := [
		MenuCase{['\x1b[B', '\x1b[B', '\r'], 'viewer', '  Pick one.\r\n'},
		MenuCase{['bil', '\r'], 'billing', '› Which role? Type to search'},
		MenuCase{['\r', '\x1b[B', '\r'], 'editor', 'Pick a role without full access.'},
		MenuCase{[' ', '\x1b[B', '\x1b[B', ' ', '\r'], 'admin, editor, viewer', '◼ editor'},
		MenuCase{['\r', ' ', '\r'], 'admin', 'Choose at least one option.'},
	]
	for i, tt in cases {
		mut s := open_screen()
		mut c := s.console(true)
		spawn s.type_keys(...tt.keys)
		ctx := timeout(2 * time.second)
		answer := match i {
			0 { c.choice(ctx, 'Which role?', roles, hint('Pick one.')) or { 'error: ${err}' } }
			1 { c.choice(ctx, 'Which role?', roles, searchable(), placeholder('Type to search')) or {
					'error: ${err}'
				} }
			2 { c.choice(ctx, 'Which role?', roles, no_admin) or { 'error: ${err}' } }
			3 { (c.multi_choice(ctx, 'Which roles?', roles, defaults('editor')) or { ['error: ${err}'] }).join(', ') }
			else { (c.multi_choice(ctx, 'Which roles?', roles, required()) or { ['error: ${err}'] }).join(', ') }
		}
		assert answer == tt.want, '${i}'
		out := s.output()
		assert out.contains(tt.showing) && out.ends_with('\r\n  ${tt.want}\r\n'), out
	}
}

struct Plan {
	seats int
}

fn test_select_shows_labels_and_hints_on_a_terminal() {
	mut s := open_screen()
	mut c := s.console(true)
	spawn s.type_keys('\x1b[B', '\r')
	answer := c.select_one[Plan](timeout(2 * time.second), 'Which plan?', [
		Item[Plan]{
			value: Plan{1}
			label: 'Solo'
			hint:  'One seat'
		},
		Item[Plan]{
			value: Plan{10}
			label: 'Team'
			hint:  'Ten seats'
		},
	])!
	assert answer.seats == 10
	out := s.output()
	assert out.contains('○ Solo  One seat') && out.ends_with('› Which plan?\r\n  Team\r\n'), out
}

fn test_a_placeholder_shows_in_the_empty_answer() {
	mut s := open_screen()
	mut c := s.console(true)
	spawn s.type_keys('taylor@laravel.com', '\r')
	assert c.ask(timeout(2 * time.second), 'Email?', placeholder('you@example.com'), hint('We never share it.'))! == 'taylor@laravel.com'
	out := s.output()
	assert out.contains('› Email? you@example.com\r\n  We never share it.')
		&& out.ends_with('› Email?\r\n  taylor@laravel.com\r\n'), out
}

fn test_prompt_colors_and_spacing_match_the_theme() {
	mut s := open_screen()
	os.unsetenv('NO_COLOR')
	os.setenv('COLORTERM', 'truecolor', true)
	mut c := s.console(true)
	spawn s.type_keys('\r', '\x1b[B', '\r')
	c.choice(timeout(2 * time.second), 'Which role?', ['admin', 'editor'], validate[string](fn (role string) ! {
		if role == 'admin' {
			return error('Pick another role.')
		}
	}))!
	c.success('Role saved.')
	out := s.output()
	accent := terminal.Tone.accent.paint('›', .rgb)
	warning := terminal.Tone.warning.paint('›', .rgb)
	warn_mark := terminal.Tone.warning.paint('▲', .rgb)
	muted := terminal.Tone.muted.paint('›', .rgb)
	muted_answer := terminal.Tone.muted.paint('editor', .rgb)
	for want in [accent + ' Which role?', warning + ' Which role?\r\n  ' + warn_mark + ' Pick another role.',
		muted + ' Which role?\r\n  ' + muted_answer + '\r\n\r\n' + terminal.Tone.success.paint('◆', .rgb) +
		' Role saved.\r\n'] {
		assert out.contains(want), out
	}
}

fn test_a_cancelled_prompt_uses_the_error_marker() {
	mut s := open_screen()
	os.unsetenv('NO_COLOR')
	os.setenv('COLORTERM', 'truecolor', true)
	mut c := s.console(true)
	spawn s.type_keys('\x03')
	if _ := c.choice(timeout(2 * time.second), 'Which role?', ['admin', 'editor']) {
		assert false, 'expected a cancellation'
	}
	out := s.output()
	assert out.ends_with(terminal.Tone.error.paint('›', .rgb) + ' Which role?\r\n'), out
}

fn test_confirm_on_a_terminal() {
	mut s := open_screen()
	os.unsetenv('NO_COLOR')
	os.setenv('COLORTERM', 'truecolor', true)
	mut c := s.console(true)
	spawn s.type_keys('\x1b[C', '\r')
	assert !c.confirm(timeout(2 * time.second), 'Continue?', true)!
	out := s.output()
	assert out.ends_with(terminal.Tone.muted.paint('›', .rgb) + ' Continue?\r\n  ' +
		terminal.Tone.muted.paint('No', .rgb) + '\r\n'), out
}

fn test_a_progress_group_draws_its_bars_together() {
	mut s := open_screen()
	mut c := s.console(false)
	mut group := c.progress_group('Preparing...')
	mut assets := group.spinner('Building assets...')
	mut records := group.progress(2, 'Importing records...')
	records.advance(2)
	records.finish('Records imported.')
	assets.fail('The build failed.')
	group.finish('Ready.')
	out := s.output()
	for want in [' Preparing...\r\n  ◓ Building assets...\r\n  ◓ Importing records...',
		'Importing records...  ' + '━'.repeat(24) + '  2/2', '◆ Records imported.', '■ The build failed.'] {
		assert out.contains(want), out
	}
	assert out.ends_with('■ Ready.\r\n'), out
}

fn test_a_secret_restores_terminal_echo_on_a_trapped_signal() {
	mut s := open_screen()
	mut c := s.console(true)
	signals := chan os.Signal{cap: 1}
	c.signals = signals
	done := chan string{cap: 1}
	spawn fn [mut c, done] () {
		c.secret(timeout(time.second), 'Password') or {
			done <- if err is ExitError { '${err.code}' } else { err.msg() }
			return
		}
		done <- 'answered'
	}()
	wait_mode(s.tty, fn (mode termios.TcFlag) bool {
		return mode & termios.flag(C.ECHO) == 0
	})
	signals <- .int
	assert <-done == '130'
	assert local_mode(s.tty) & termios.flag(C.ECHO) != 0, 'secret left echo off after a trapped signal'
}

fn test_raw_prompts_stop_and_restore_the_terminal_on_a_trapped_signal() {
	for menu in [true, false] {
		mut s := open_screen()
		mut c := s.console(true)
		signals := chan os.Signal{cap: 2}
		c.signals = signals
		done := chan string{cap: 1}
		spawn fn [mut c, done, menu] () {
			ctx := timeout(500 * time.millisecond)
			if menu {
				c.choice(ctx, 'Which role?', ['admin', 'editor']) or {
					done <- if err is ExitError { '${err.code}' } else { err.msg() }
					return
				}
			} else {
				c.ask(ctx, 'Email?', hint('Work address.')) or {
					done <- if err is ExitError { '${err.code}' } else { err.msg() }
					return
				}
			}
			done <- 'answered'
		}()
		wait_mode(s.tty, fn (mode termios.TcFlag) bool {
			return mode & termios.flag(C.ICANON) == 0
		})
		signals <- .hup
		signals <- .term
		assert <-done == '130', '${menu}'
		mode := local_mode(s.tty)
		assert mode & termios.flag(C.ICANON) != 0 && mode & termios.flag(C.ECHO) != 0, 'left in raw mode'
	}
}

fn test_the_log_writes_above_a_progress_bar() {
	mut s := open_screen()
	// Standard error is the terminal for the test, as the Go port's test
	// sets os.Stderr.
	saved := C.dup(2)
	C.dup2(s.tty.fd, 2)
	defer {
		C.dup2(saved, 2)
	}
	mut c := new(none, os.stdout(), os.stderr())
	logger := log.new(log.new_text_handler(terminal.stderr,
		replace_attr: fn (_ []string, a log.Attr) log.Attr {
			if a.key == log.time_key {
				return log.Attr{}
			}
			return a
		}
	))
	mut bar := c.progress(2, 'Deploying...')
	logger.info(context.background(), 'Step finished.')
	bar.advance(1)
	bar.finish('Deployed.')
	// The bar is cleared before the line, and drawn again after it.
	drawn := s.output()
	assert drawn.contains('0/2\r\x1b[2Klevel=INFO msg="Step finished."\r\n\r\x1b[2K◐ Deploying...  '), drawn
}
