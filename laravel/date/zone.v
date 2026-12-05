module date

import time

// load_location finds a time zone by its IANA name, such as
// America/Chicago, or UTC, with V's zoneinfo support: the ZONEINFO
// directory, then the system's zoneinfo files.
pub fn load_location(name string) !&time.Location {
	if name == '' {
		return utc_location()
	}
	return time.load_location(name) or {
		error('`${name}` isn\'t a timezone, such as `UTC` or `America/Chicago`')
	}
}

// utc_location is UTC.
pub fn utc_location() &time.Location {
	return time.load_location('UTC') or { panic(err) }
}

// zone_at is the zone in effect at an instant, in Unix seconds.
fn zone_at(loc &time.Location, unix i64) time.Zone {
	return loc.zone_at(unix) or { time.Zone{
		name: 'UTC'
	} }
}

// to_utc finds the instant of a wall clock (its fields read as is) in a
// location: the earlier one when the clock shows the time twice, and the
// time after the gap when it skips the time.
pub fn to_utc(loc &time.Location, wall time.Time) time.Time {
	guess := time.new(
		year:   wall.year
		month:  wall.month
		day:    wall.day
		hour:   wall.hour
		minute: wall.minute
		second: wall.second
	).unix()
	first := zone_at(loc, guess - 86400)
	second := zone_at(loc, guess + 86400)
	for zone in [first, second] {
		instant := guess - zone.offset
		if zone_at(loc, instant).offset == zone.offset {
			return time.unix_nanosecond(instant, wall.nanosecond)
		}
	}
	// The wall clock falls in a gap: read it with the offset before the gap.
	return time.unix_nanosecond(guess - first.offset, wall.nanosecond)
}
