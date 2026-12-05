// Module terminal paints console output as the Go port's internal/terminal
// does: tones for messages and statuses, colored when the stream is a
// terminal that shows colors.
module terminal

import os
import time

// Colors are the colors a stream can show.
pub enum Colors {
	// plain is uncolored output: a stream that isn't a terminal, NO_COLOR,
	// or TERM=dumb.
	plain
	// ansi is the 16 ANSI colors.
	ansi
	// indexed is the xterm 256 colors.
	indexed
	// rgb is 24-bit color.
	rgb
}

// detect returns the colors a file descriptor shows, such as 2 for
// standard error.
pub fn detect(fd int) Colors {
	if !is_terminal(fd) || os.getenv('NO_COLOR') != '' || os.getenv('TERM') == 'dumb' {
		return .plain
	}
	term := os.getenv('TERM')
	colorterm := os.getenv('COLORTERM')
	if colorterm == 'truecolor' || colorterm == '24bit' {
		return .rgb
	}
	if term.contains('256color') {
		return .indexed
	}
	return .ansi
}

// is_terminal reports whether a file descriptor is a terminal.
pub fn is_terminal(fd int) bool {
	return os.is_atty(fd) > 0
}

// Tone is a role in console output, each with one Tailwind shade.
pub enum Tone {
	// info is neutral status, such as 3xx statuses.
	info
	// success is completed work and 2xx statuses.
	success
	// warning is warnings and 4xx statuses.
	warning
	// error is failures and 5xx statuses.
	error
	// accent is what the reader acts on: command names, options and HTTP
	// methods.
	accent
	// muted is supporting detail: headers, placeholders and durations.
	muted
}

struct Shade {
	rgb     [3]u8
	indexed u8
	ansi    u8
}

fn shade_of(t Tone) Shade {
	return match t {
		.info { Shade{[u8(0x51), 0xa2, 0xff]!, 75, 4} }
		.success { Shade{[u8(0x00), 0xd4, 0x92]!, 42, 2} }
		.warning { Shade{[u8(0xff), 0xb9, 0x00]!, 214, 3} }
		.error { Shade{[u8(0xff), 0x63, 0x7e]!, 204, 1} }
		.accent { Shade{[u8(0x74), 0xd4, 0xff]!, 117, 6} }
		.muted { Shade{[u8(0x71), 0x71, 0x7b]!, 243, 8} }
	}
}

// paint returns text in the tone, or text unchanged for plain output.
pub fn (t Tone) paint(text string, colors Colors) string {
	shade := shade_of(t)
	code := match colors {
		.plain {
			return text
		}
		.ansi {
			if shade.ansi >= 8 { '${90 + shade.ansi - 8}' } else { '${30 + shade.ansi}' }
		}
		.indexed {
			'38;5;${shade.indexed}'
		}
		.rgb {
			'38;2;${shade.rgb[0]};${shade.rgb[1]};${shade.rgb[2]}'
		}
	}
	return '\x1b[${code}m${text}\x1b[0m'
}

// bold returns text in bold, or unchanged for plain output.
pub fn bold(text string, colors Colors) string {
	if colors == .plain {
		return text
	}
	return '\x1b[1m${text}\x1b[0m'
}

// elapsed writes how long something took, as 12.3ms or 1.25s, and from a
// minute up as its two largest units, leaving out a second unit of zero:
// 1m 5s, 3m, 2h 15m or 4d 6h.
pub fn elapsed(d time.Duration) string {
	if d < time.second {
		return fixed(f64(d.microseconds()) / 1000, 1) + 'ms'
	}
	if d < time.minute {
		return fixed(d.seconds(), 2) + 's'
	}
	units := [Unit{24 * time.hour, 'd'}, Unit{time.hour, 'h'}, Unit{time.minute, 'm'},
		Unit{time.second, 's'}]
	for i, unit in units {
		if d < unit.size {
			continue
		}
		mut text := '${i64(d / unit.size)}${unit.name}'
		next := units[i + 1]
		if (d % unit.size) / next.size > 0 {
			text += ' ${i64((d % unit.size) / next.size)}${next.name}'
		}
		return text
	}
	return ''
}

// fixed writes f with prec digits after the point as Go's %.Nf does,
// rounding the exact binary value half to even; C's printf does the same.
fn fixed(f f64, prec int) string {
	mut buf := [64]u8{}
	n := unsafe { C.snprintf(&char(&buf[0]), 64, c'%.*f', prec, f) }
	return unsafe { tos_clone(&buf[0]) }[..n]
}

struct Unit {
	size time.Duration
	name string
}

// marked returns message with the marker before its first line and its
// later lines indented beneath it.
pub fn marked(marker string, message string) string {
	lines := message.split('\n')
	mut out := marker
	if lines[0] != '' {
		out += ' ' + lines[0]
	}
	for line in lines[1..] {
		out += '\n'
		if line != '' {
			out += '  ' + line
		}
	}
	return out
}

// strip_escapes returns text without its terminal escape sequences: CSI
// sequences such as colors, and OSC sequences such as links.
pub fn strip_escapes(text string) string {
	mut out := []u8{cap: text.len}
	mut i := 0
	for i < text.len {
		if text[i] == 0x1b && i + 1 < text.len && text[i + 1] == `[` {
			// CSI: parameter bytes 0x30-0x3f, intermediate 0x20-0x2f, final
			// 0x40-0x7e.
			mut j := i + 2
			for j < text.len && text[j] >= 0x30 && text[j] <= 0x3f {
				j++
			}
			for j < text.len && text[j] >= 0x20 && text[j] <= 0x2f {
				j++
			}
			if j < text.len && text[j] >= 0x40 && text[j] <= 0x7e {
				i = j + 1
				continue
			}
		} else if text[i] == 0x1b && i + 1 < text.len && text[i + 1] == `]` {
			// OSC: anything but BEL and ESC, ended by BEL or ESC \ when
			// there is one.
			mut j := i + 2
			for j < text.len && text[j] != 0x07 && text[j] != 0x1b {
				j++
			}
			if j < text.len && text[j] == 0x07 {
				j++
			} else if j + 1 < text.len && text[j] == 0x1b && text[j + 1] == `\\` {
				j += 2
			}
			i = j
			continue
		}
		out << text[i]
		i++
	}
	return out.bytestr()
}

// width returns how many columns text takes, leaving out its escape
// sequences: its number of runes.
pub fn width(text string) int {
	return strip_escapes(text).runes().len
}
