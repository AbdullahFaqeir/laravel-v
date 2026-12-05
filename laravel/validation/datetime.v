module validation

import time

// parse_calendar_date reads a calendar date such as 2026-02-28, with a year
// from 0001, as the start of that day in UTC.
pub fn parse_calendar_date(text string) ?time.Time {
	if text.len != 10 || text[4] != `-` || text[7] != `-` || text[..4] == '0000'
		|| !digits_at(text, [0, 4, 5, 7, 8, 10]) {
		return none
	}
	year := text[..4].int()
	month := text[5..7].int()
	day := text[8..10].int()
	if month < 1 || month > 12 || day < 1 || day > days_in_month(year, month) {
		return none
	}
	return time.new(time.Time{
		year:  year
		month: month
		day:   day
	})
}

// latest_instant is the latest time that every UTC offset can show with a
// four-digit year: 9999-12-30T22:00:00.999999999Z.
const latest_unix = i64(253402207200)

// parse_timestamp reads an RFC 3339 timestamp with seconds and an offset,
// such as 2026-02-28T09:30:00Z or 2026-02-28T09:30:00.5-05:00, as the
// instant in UTC.
pub fn parse_timestamp(text string) ?time.Time {
	if text.len < 20 || text[4] != `-` || text[7] != `-` || (text[10] != `T` && text[10] != `t`)
		|| text[13] != `:` || text[16] != `:`
		|| !digits_at(text, [0, 4, 5, 7, 8, 10, 11, 13, 14, 16, 17, 19]) || text[11..13] >= '24'
		|| text[14..16] >= '60' || text[17..19] >= '60' {
		return none
	}
	mut end := 19
	mut nanos := 0
	if text[end] == `.` {
		start := end + 1
		end = start
		for end < text.len && text[end] >= `0` && text[end] <= `9` {
			end++
		}
		if end - start < 1 || end - start > 9 {
			return none
		}
		nanos = (text[start..end] + '0'.repeat(9 - (end - start))).int()
	}
	offset := text[end..]
	mut offset_seconds := 0
	if offset == 'Z' || offset == 'z' {
	} else if offset.len == 6 && (offset[0] == `+` || offset[0] == `-`) && offset[3] == `:`
		&& digits_at(offset, [1, 3, 4, 6]) && offset[1..3] < '24' && offset[4..6] < '60' {
		offset_seconds = offset[1..3].int() * 3600 + offset[4..6].int() * 60
		if offset[0] == `-` {
			offset_seconds = -offset_seconds
		}
	} else {
		return none
	}
	year := text[..4].int()
	month := text[5..7].int()
	day := text[8..10].int()
	if month < 1 || month > 12 || day < 1 || day > days_in_month(year, month) {
		return none
	}
	local := time.new(time.Time{
		year:   year
		month:  month
		day:    day
		hour:   text[11..13].int()
		minute: text[14..16].int()
		second: text[17..19].int()
	})
	unix := local.unix() - offset_seconds
	if unix > latest_unix || (unix == latest_unix && nanos > 999999999) {
		return none
	}
	return time.unix_nanosecond(unix, nanos)
}

fn digits_at(text string, bounds []int) bool {
	for i := 0; i < bounds.len; i += 2 {
		for c in text[bounds[i]..bounds[i + 1]] {
			if c < `0` || c > `9` {
				return false
			}
		}
	}
	return true
}

fn days_in_month(year int, month int) int {
	return match month {
		2 { if year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) { 29 } else { 28 } }
		4, 6, 9, 11 { 30 }
		else { 31 }
	}
}

// compare_times compares two instants: -1, 0 or 1.
pub fn compare_times(a time.Time, b time.Time) int {
	au := to_utc(a)
	bu := to_utc(b)
	x := au.unix()
	y := bu.unix()
	if x != y {
		return if x < y { -1 } else { 1 }
	}
	if au.nanosecond != bu.nanosecond {
		return if au.nanosecond < bu.nanosecond { -1 } else { 1 }
	}
	return 0
}
