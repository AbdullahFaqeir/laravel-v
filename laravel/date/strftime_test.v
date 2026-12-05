module date

import compress.gzip
import os
import time

// testdata/strftime.tsv.gz holds 60 instants formatted in UTC with each of
// glibc's strftime directives that Jiff shares, with and without the flags
// - _ 0 ^ and a width, as glibc formats them. Left out are two of glibc's
// quirks Jiff doesn't share: %^P stays lowercase, and %z pads its digits.
fn test_strftime_agrees_with_glibc() {
	data := gzip.decompress(os.read_bytes(os.join_path(@DIR, 'testdata', 'strftime.tsv.gz'))!)!
	mut failures := []string{}
	for line in data.bytestr().split_into_lines() {
		parts := line.split('\t')
		t := time.unix(parts[0].i64())
		got := strftime(zoned(t, utc_location()), parts[1]) or { 'error: ${err.msg()}' }
		if got != parts[2] {
			failures << '${parts[0]} ${parts[1]}: got "${got}", want "${parts[2]}"'
		}
	}
	assert failures.len == 0, '${failures.len} differ:\n' + failures#[..30].join('\n')
}

fn test_strftime_writes_jiffs_own_directives() {
	t := time.unix_nanosecond(time.new(year: 2024, month: 7, day: 14, hour: 17, minute: 31, second: 59).unix(),
		456000)
	z := zoned(t, utc_location())
	assert strftime(z, '%B %-d, %Y')! == 'July 14, 2024'
	assert strftime(z, '%c')! == '2024 M07 14, Sun 17:31:59'
	assert strftime(z, '%x|%X|%r')! == '2024 M07 14|17:31:59|5:31:59 PM'
	assert strftime(z, '%f|%.f|%N|%3f|%.3f')! == '000456|.000456|000456000|000|.000'
	assert strftime(z, '%q|%Q|%:z|%::z|%:::z')! == '3|+0000|+00:00|+00:00:00|+00'
	chicago := zoned(t, load_location('America/Chicago')!)
	assert strftime(chicago, '%H:%M %Z %z %Q')! == '12:31 CDT -0500 America/Chicago'
	if _ := strftime(z, '%E') {
		assert false
	} else {
		assert err.msg() == 'unrecognized directive `%E`'
	}
}
