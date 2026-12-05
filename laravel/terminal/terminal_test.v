module terminal

import time

fn test_tones_paint_by_the_colors_a_stream_shows() {
	assert Tone.success.paint('200', .plain) == '200'
	assert Tone.success.paint('200', .ansi) == '\x1b[32m200\x1b[0m'
	assert Tone.muted.paint('x', .ansi) == '\x1b[90mx\x1b[0m'
	assert Tone.error.paint('x', .indexed) == '\x1b[38;5;204mx\x1b[0m'
	assert Tone.accent.paint('x', .rgb) == '\x1b[38;2;116;212;255mx\x1b[0m'
	assert bold('x', .plain) == 'x'
	assert width(Tone.accent.paint('héllo', .rgb)) == 5
	assert strip_escapes('\x1b]8;;http://x\x07link\x1b]8;;\x07') == 'link'
}

fn test_elapsed_reads_like_gos() {
	assert elapsed(1500 * time.microsecond) == '1.5ms'
	assert elapsed(250 * time.microsecond) == '0.2ms'
	assert elapsed(1250 * time.millisecond) == '1.25s'
	assert elapsed(65 * time.second) == '1m 5s'
	assert elapsed(3 * time.minute) == '3m'
	assert elapsed(2 * time.hour + 15 * time.minute) == '2h 15m'
	assert elapsed(4 * 24 * time.hour + 6 * time.hour) == '4d 6h'
}

fn test_marked_indents_later_lines() {
	assert marked('●', 'one\ntwo\n\nthree') == '● one\n  two\n\n  three'
}
