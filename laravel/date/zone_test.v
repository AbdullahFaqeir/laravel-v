module date

import os
import time

// testdata/zones.txt holds instants from 1906 to 2103 in ten zones, with
// their offsets and abbreviations as Python's zoneinfo reads the system's
// zoneinfo files: V's zoneinfo support, which strftime relies on, agrees.
fn test_zones_agree_with_the_system_database() {
	lines := os.read_lines(os.join_path(@DIR, 'testdata', 'zones.txt'))!
	assert lines.len == 400
	for line in lines {
		parts := line.split(' ')
		loc := load_location(parts[0])!
		zone := zone_at(loc, parts[1].i64())
		assert zone.offset == parts[2].int(), line
		assert zone.name == parts[3], line
	}
}

fn test_unknown_zones_are_errors() {
	for name in ['Mars/Olympus', '../etc/passwd', '/etc/localtime'] {
		if _ := load_location(name) {
			assert false, name
		} else {
			assert err.msg() == '`${name}` isn\'t a timezone, such as `UTC` or `America/Chicago`'
		}
	}
}

fn test_wall_clocks_find_their_instants() {
	loc := load_location('America/Chicago')!
	// 2026-03-08 02:30 doesn't happen in Chicago; 2026-11-01 01:30 happens twice.
	gap := to_utc(loc, time.new(year: 2026, month: 3, day: 8, hour: 2, minute: 30))
	assert gap.unix() == time.new(year: 2026, month: 3, day: 8, hour: 8, minute: 30).unix()
	twice := to_utc(loc, time.new(year: 2026, month: 11, day: 1, hour: 1, minute: 30))
	assert twice.unix() == time.new(year: 2026, month: 11, day: 1, hour: 6, minute: 30).unix()
	plain := to_utc(loc, time.new(year: 2026, month: 7, day: 1, hour: 9))
	assert plain.unix() == time.new(year: 2026, month: 7, day: 1, hour: 14).unix()
}
