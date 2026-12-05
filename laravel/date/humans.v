module date

import context
import time

// utc_of is a time's instant with UTC wall-clock fields. A local time is
// read with the local zone's offset at that time: V's unix() reads it with
// today's offset, which is an hour off across a daylight saving change.
fn utc_of(t time.Time) time.Time {
	if t.is_local {
		if local := time.load_location('Local') {
			return to_utc(local, t)
		}
	}
	return time.unix_nanosecond(t.unix(), t.nanosecond)
}

// for_humans says how long ago, or until, a time is, in its largest whole
// calendar unit: "just now", "3 minutes ago", "in 2 hours", "1 week ago".
// Days and months follow the calendar in UTC.
pub fn for_humans(ctx context.Context, t time.Time) string {
	return relative(utc_of(t), utc_of(now(ctx)), 'just now', false)
}

// compact_for_humans is for_humans with the unit abbreviated, such as
// "4m ago" or "in 2h"; "just now" stays.
pub fn compact_for_humans(ctx context.Context, t time.Time) string {
	return relative(utc_of(t), utc_of(now(ctx)), 'just now', true)
}

// for_humans says how many days, weeks, months or years ago, or until, a
// date is: "today", "in 1 day", "2 weeks ago".
pub fn (d Date) for_humans(ctx context.Context) string {
	return relative(d.utc(), today(ctx).utc(), 'today', false)
}

// compact_for_humans is Date.for_humans with the unit abbreviated, such as
// "in 3d" or "2w ago"; "today" stays.
pub fn (d Date) compact_for_humans(ctx context.Context) string {
	return relative(d.utc(), today(ctx).utc(), 'today', true)
}

fn relative(t time.Time, now_at time.Time, same string, compact bool) string {
	mut earlier, mut later := t, now_at
	future := earlier.unix_nano() > later.unix_nano()
	if future {
		earlier, later = later, earlier
	}
	amount, unit, short := calendar_unit(earlier, later)
	if amount == 0 {
		return same
	}
	mut suffix := ''
	if compact {
		suffix = short
	} else {
		suffix = ' ' + unit
		if amount != 1 {
			suffix += 's'
		}
	}
	if future {
		return 'in ${amount}${suffix}'
	}
	return '${amount}${suffix} ago'
}

// calendar_unit is the count in the largest whole calendar unit, its name
// and its abbreviation. The count is zero under a second.
fn calendar_unit(earlier time.Time, later time.Time) (i64, string, string) {
	months := diff_in_months(earlier, later)
	if months >= 12 {
		return months / 12, 'year', 'y'
	} else if months > 0 {
		return months, 'month', 'mo'
	}
	days := diff_in_days(earlier, later)
	if days >= 7 {
		return days / 7, 'week', 'w'
	} else if days > 0 {
		return days, 'day', 'd'
	}
	d := later.unix_nano() - earlier.unix_nano()
	if d >= i64(time.hour) {
		return d / i64(time.hour), 'hour', 'h'
	}
	if d >= i64(time.minute) {
		return d / i64(time.minute), 'minute', 'm'
	}
	return d / i64(time.second), 'second', 's'
}

// diff_in_days is the whole calendar days from a to b in UTC, negative when
// b is earlier. A day completes at the same time on the next date.
pub fn diff_in_days(a time.Time, b time.Time) i64 {
	ua, ub := utc_of(a), utc_of(b)
	mut days := (Date{ub.year, ub.month, ub.day}.days()) - (Date{ua.year, ua.month, ua.day}.days())
	if days > 0 && clock_of(ub) < clock_of(ua) {
		days--
	} else if days < 0 && clock_of(ub) > clock_of(ua) {
		days++
	}
	return days
}

// diff_in_months is the whole calendar months from a to b in UTC, negative
// when b is earlier. A month completes on the same day and time of the next
// month, so January 31 to February 28 is no whole month, and January 15 to
// March 14 is one.
pub fn diff_in_months(a time.Time, b time.Time) i64 {
	ua, ub := utc_of(a), utc_of(b)
	mut months := i64(ub.year - ua.year) * 12 + i64(ub.month - ua.month)
	earlier_in_month := ub.day < ua.day || (ub.day == ua.day && clock_of(ub) < clock_of(ua))
	later_in_month := ub.day > ua.day || (ub.day == ua.day && clock_of(ub) > clock_of(ua))
	if months > 0 && earlier_in_month {
		months--
	} else if months < 0 && later_in_month {
		months++
	}
	return months
}

// clock_of is the time of day on a time's wall clock, in nanoseconds.
fn clock_of(t time.Time) i64 {
	return ((i64(t.hour) * 60 + t.minute) * 60 + t.second) * 1_000_000_000 + t.nanosecond
}
