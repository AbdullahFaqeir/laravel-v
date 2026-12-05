module date

import context
import time

// Date is a day on the calendar, with no time of day and no time zone,
// such as a birthday or a due date. The zero value is no date.
pub struct Date {
pub:
	year  int
	month int
	day   int
}

// of returns the day t falls on, in its own time zone.
pub fn of(t time.Time) Date {
	return Date{
		year:  t.year
		month: t.month
		day:   t.day
	}
}

// parse reads a date written as 2026-10-05: four digits of year, two of
// month and two of day, a day the month has.
pub fn parse(s string) !Date {
	if s.len != 10 || s[4] != `-` || s[7] != `-` || !digits(s[..4]) || !digits(s[5..7])
		|| !digits(s[8..]) {
		return parse_error(s)
	}
	year := s[..4].int()
	month := s[5..7].int()
	day := s[8..].int()
	if month < 1 || month > 12 || day < 1 || day > days_in(year, month) {
		return parse_error(s)
	}
	return Date{year, month, day}
}

fn parse_error(s string) IError {
	return error('date: "${s}" isn\'t a date written as 2026-10-05')
}

fn digits(s string) bool {
	for c in s {
		if c < `0` || c > `9` {
			return false
		}
	}
	return s.len > 0
}

// days_in returns the number of days in a month of a year.
pub fn days_in(year int, month int) int {
	return match month {
		2 { if is_leap(year) { 29 } else { 28 } }
		4, 6, 9, 11 { 30 }
		else { 31 }
	}
}

fn is_leap(year int) bool {
	return year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
}

// is_zero reports whether d is the zero Date.
pub fn (d Date) is_zero() bool {
	return d.year == 0 && d.month == 0 && d.day == 0
}

// str writes d as 2026-10-05.
pub fn (d Date) str() string {
	return '${d.year:04d}-${d.month:02d}-${d.day:02d}'
}

// utc returns the start of d in UTC.
pub fn (d Date) utc() time.Time {
	return time.new(time.Time{
		year:  d.year
		month: d.month
		day:   d.day
	})
}

// days returns the number of days from 1970-01-01 to d.
pub fn (d Date) days() i64 {
	// Howard Hinnant's days_from_civil.
	y := i64(if d.month <= 2 { d.year - 1 } else { d.year })
	era := (if y >= 0 { y } else { y - 399 }) / 400
	yoe := y - era * 400
	m := i64(d.month)
	doy := (153 * (if m > 2 { m - 3 } else { m + 9 }) + 2) / 5 + i64(d.day) - 1
	doe := yoe * 365 + yoe / 4 - yoe / 100 + doy
	return era * 146097 + doe - 719468
}

// from_days returns the date a number of days after 1970-01-01.
pub fn from_days(n i64) Date {
	z := n + 719468
	era := (if z >= 0 { z } else { z - 146096 }) / 146097
	doe := z - era * 146097
	yoe := (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
	y := yoe + era * 400
	doy := doe - (365 * yoe + yoe / 4 - yoe / 100)
	mp := (5 * doy + 2) / 153
	day := doy - (153 * mp + 2) / 5 + 1
	month := if mp < 10 { mp + 3 } else { mp - 9 }
	return Date{
		year:  int(if month <= 2 { y + 1 } else { y })
		month: int(month)
		day:   int(day)
	}
}

// weekday returns the day of the week d falls on: 0 for Sunday to 6 for
// Saturday, as Go's time.Weekday counts.
pub fn (d Date) weekday() int {
	w := (d.days() + 4) % 7
	return int(if w < 0 { w + 7 } else { w })
}

// add_days returns the date n days after d, or before it when n is
// negative.
pub fn (d Date) add_days(n int) Date {
	return from_days(d.days() + n)
}

// add_months returns the date months after d, kept within the month it
// lands in: 2026-01-31 plus one month is 2026-02-28.
pub fn (d Date) add_months(months int) Date {
	total := d.year * 12 + (d.month - 1) + months
	year := if total >= 0 { total / 12 } else { (total - 11) / 12 }
	month := total - year * 12 + 1
	last := days_in(year, month)
	return Date{year, month, if d.day < last { d.day } else { last }}
}

// add_years returns the date years after d, kept within its month.
pub fn (d Date) add_years(years int) Date {
	return d.add_months(12 * years)
}

// days_until returns the number of days from d to other, negative when
// other comes first.
pub fn (d Date) days_until(other Date) int {
	return int(other.days() - d.days())
}

// before reports whether d comes before other.
pub fn (d Date) before(other Date) bool {
	return d.days() < other.days()
}

// after reports whether d comes after other.
pub fn (d Date) after(other Date) bool {
	return other.before(d)
}

// today returns the application clock's date, in the local time zone.
pub fn today(ctx context.Context) Date {
	return of(now(ctx))
}

// to_json writes d as a JSON string, such as "2026-10-05".
pub fn (d Date) to_json() string {
	return '"' + d.str() + '"'
}

// from_json_string reads a date sent as a JSON string.
pub fn (mut d Date) from_json_string(raw string) ! {
	d = parse(raw)!
}
