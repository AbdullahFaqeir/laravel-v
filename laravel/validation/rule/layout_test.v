module rule

import encoding.hex
import os

// The vectors come from Go's time.Parse and Time.Format, run with the local
// zone set to UTC: a layout, a value, and 1 when the value parses and
// formats back to itself.
fn test_date_format_matches_go() {
	lines := os.read_lines(os.join_path(@DIR, 'testdata', 'date_formats.txt')) or { panic(err) }
	mut failures := []string{}
	for line in lines {
		parts := line.split('\t')
		layout := (hex.decode(parts[0]) or { panic(err) }).bytestr()
		value := (hex.decode(parts[1]) or { panic(err) }).bytestr()
		want := parts[2] == '1'
		mut got := false
		if t := parse_layout(layout, value) {
			got = format_layout(t, layout) == value
		}
		if got != want {
			failures << '${layout} on ${value}: got ${got}'
		}
	}
	for f in failures#[..30] {
		eprintln(f)
	}
	assert failures.len == 0, '${failures.len} of ${lines.len} differ'
}
