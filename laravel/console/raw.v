module console

import context
import os
import term.termios
import encoding.utf8
import laravel.terminal

#include <termios.h>

// make_raw puts a terminal in raw mode, as Go's x/term MakeRaw does, and
// returns its state before, to restore.
fn make_raw(fd int) !termios.Termios {
	mut old := termios.Termios{}
	if termios.tcgetattr(fd, mut old) != 0 {
		return error('console: the terminal state can\'t be read: ${os.posix_get_error_msg(C.errno)}')
	}
	mut raw := old
	raw.c_iflag &= termios.invert(termios.flag(C.IGNBRK | C.BRKINT | C.PARMRK | C.ISTRIP | C.INLCR | C.IGNCR | C.ICRNL | C.IXON))
	raw.c_oflag &= termios.invert(termios.flag(C.OPOST))
	raw.c_lflag &= termios.invert(termios.flag(C.ECHO | C.ECHONL | C.ICANON | C.ISIG | C.IEXTEN))
	raw.c_cflag &= termios.invert(termios.flag(C.CSIZE | C.PARENB))
	raw.c_cflag |= termios.flag(C.CS8)
	raw.c_cc[C.VMIN] = 1
	raw.c_cc[C.VTIME] = 0
	if termios.tcsetattr(fd, C.TCSANOW, mut raw) != 0 {
		return error('console: the terminal can\'t be put in raw mode: ${os.posix_get_error_msg(C.errno)}')
	}
	return old
}

fn restore(fd int, state termios.Termios) {
	mut s := state
	termios.tcsetattr(fd, C.TCSANOW, mut s)
}

// without_echo stops a terminal showing what's typed, for a secret, as
// Go's x/term ReadPassword does, and returns its state before.
fn without_echo(fd int) !termios.Termios {
	mut old := termios.Termios{}
	if termios.tcgetattr(fd, mut old) != 0 {
		return error('console: the terminal state can\'t be read: ${os.posix_get_error_msg(C.errno)}')
	}
	mut quiet := old
	quiet.c_lflag &= termios.invert(termios.flag(C.ECHO))
	quiet.c_lflag |= termios.flag(C.ICANON | C.ISIG)
	quiet.c_iflag |= termios.flag(C.ICRNL)
	if termios.tcsetattr(fd, C.TCSANOW, mut quiet) != 0 {
		return error('console: the terminal can\'t hide what\'s typed: ${os.posix_get_error_msg(C.errno)}')
	}
	return old
}

// read_secret reads a line typed without echo, a byte at a time, as Go's
// x/term readPasswordLine does: a backspace takes back a byte, and \r is
// dropped.
fn read_secret(fd int) LineRead {
	mut line := []u8{}
	mut b := [1]u8{}
	for {
		n := C.read(fd, &b[0], 1)
		if n <= 0 {
			if line.len > 0 {
				return LineRead{
					line: line.bytestr()
					eof:  true
				}
			}
			return LineRead{
				eof: true
			}
		}
		match b[0] {
			`\b` {
				if line.len > 0 {
					line.delete_last()
				}
			}
			`\n` {
				return LineRead{
					line: line.bytestr()
				}
			}
			`\r` {}
			else {
				line << b[0]
			}
		}
	}
	return LineRead{}
}

// KeyRead is what one read of the terminal returned.
struct KeyRead {
	key string
	err ?IError
}

// read_key reads the next key pressed, such as \x1b[A for the up arrow,
// or returns early when ctx ends or a trapped SIGINT or SIGTERM arrives.
fn (mut c Console) read_key(ctx context.Context, fd int) KeyRead {
	keys := chan KeyRead{cap: 1}
	spawn fn [fd, keys] () {
		mut buf := []u8{len: 8}
		n := C.read(fd, unsafe { &buf[0] }, 8)
		if n <= 0 {
			keys <- KeyRead{
				err: error('console: the terminal closed')
			}
			return
		}
		keys <- KeyRead{
			key: buf[..n].bytestr()
		}
	}()
	signals := c.signals or { chan os.Signal{} }
	mut cx := ctx
	done := cx.done()
	for {
		select {
			read := <-keys {
				return read
			}
			_ := <-done {
				return KeyRead{
					err: cx.err()
				}
			}
			sig := <-signals {
				if sig == .int || sig == .term {
					return KeyRead{
						err: interrupted()
					}
				}
			}
		}
	}
	return KeyRead{}
}

// raw puts the terminal in raw mode and hands each key pressed to press
// until it reports an answer, drawing the prompt first and again after
// each read. finish replaces the prompt with the answer, or with none when
// ctx ends or Ctrl+C cancels it.
fn (mut c Console) raw(ctx context.Context, file os.File, draw fn (), finish fn (string, bool), press fn (string) (string, bool)) ! {
	c.space_after_prompt()
	fd := file.fd
	state := make_raw(fd)!
	defer {
		restore(fd, state)
	}
	draw()
	mut cx := ctx
	for {
		read := c.read_key(ctx, fd)
		if !(cx.err() is none) {
			finish('', true)
			return cx.err()
		}
		if err := read.err {
			if err is ExitError && err.code == interrupted_code {
				finish('', true)
				return err
			}
			return err
		}
		for key in split_keys(read.key) {
			if key == '\x03' {
				finish('', true)
				return interrupted()
			}
			answer, done := press(key)
			if done {
				finish(answer, false)
				return
			}
		}
		draw()
	}
}

// split_keys splits what one read returned into the keys pressed: an
// escape sequence such as \x1b[A, a lone Escape, a control key, or a run
// of printable text, as a paste or fast typing sends.
fn split_keys(text string) []string {
	mut keys := []string{}
	mut read := text
	for read != '' {
		mut n := read.len
		r := read[0]
		if r == 0x1b && read.len > 2 && read[1] == `[` {
			// The first letter or ~ ends the sequence.
			mut end := -1
			mut at := 2
			for at < read.len {
				ch_len := utf8_char_len(read[at])
				stop := if at + ch_len > read.len { read.len } else { at + ch_len }
				ch := read[at..stop].runes()[0] or { rune(0) }
				if utf8.is_letter(ch) || ch == `~` {
					end = at - 2
					break
				}
				at = stop
			}
			n = 2 + end + 1
			if n < 3 {
				n = read.len
			}
		} else if r < 0x20 || r == 0x7f {
			n = 1
		} else {
			for i in 0 .. read.len {
				if read[i] < 0x20 || read[i] == 0x7f {
					if i > 0 {
						n = i
					}
					break
				}
			}
		}
		keys << read[..n]
		read = read[n..]
	}
	return keys
}

// redraw replaces the rows a prompt last drew with lines, and puts the
// cursor at column of the line at cursor. It returns the rows from the
// first line to the cursor's, for the next redraw to clear.
fn (mut c Console) redraw(drawn int, lines []string, cursor int, column int) int {
	mut b := ''
	if drawn > 0 {
		b += clear_rows(drawn)
	}
	// The terminal is raw, so each line returns the cursor itself.
	b += lines.join('\r\n')
	below := c.rows(lines[cursor + 1..])
	if below > 0 {
		b += '\x1b[${below}A'
	}
	b += '\r'
	col := column % c.width()
	if col > 0 {
		b += '\x1b[${col}C'
	}
	write_to(c.stderr, b)
	return c.rows(lines) - below
}

// finish replaces the rows a prompt drew with its question, and its answer
// indented under it. A cancelled prompt's marker is in the error tone and
// shows no answer.
fn (mut c Console) finish(rows int, question string, answer string, cancelled bool) {
	mut b := clear_rows(rows)
	tone := if cancelled { terminal.Tone.error } else { terminal.Tone.muted }
	q := tone.paint('›', c.err_colors) + ' ' + question
	b += '${q}\r\n'
	if !cancelled && answer != '' {
		for line in answer.split('\n') {
			b += '  ${terminal.Tone.muted.paint(line, c.err_colors)}\r\n'
		}
	}
	write_to(c.stderr, b)
	if !cancelled {
		c.set_answered(true)
	}
}

// clear_rows moves to the first of the rows a prompt drew, from the last of
// them, and clears everything below.
fn clear_rows(rows int) string {
	mut b := ''
	if rows > 1 {
		b += '\x1b[${rows - 1}A'
	}
	return b + '\r\x1b[J'
}

// width returns the terminal's width in columns, or 80 when it's unknown.
fn (c &Console) width() int {
	w := terminal.columns(c.stderr)
	return if w > 0 { w } else { 80 }
}

// rows returns how many terminal rows lines take, as they wrap.
fn (c &Console) rows(lines []string) int {
	w := c.width()
	mut rows := 0
	for line in lines {
		n := (terminal.width(line) + w - 1) / w
		rows += if n > 1 { n } else { 1 }
	}
	return rows
}
