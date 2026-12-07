module date

import context
import time

// The Go port's calendar helpers. V's time.Time has no location, so these
// read a time's calendar in UTC; for a time zone's calendar, work on the
// wall clock zoned gives and turn the result back with to_utc:
//
//	wall := date.zoned(t, chicago).wall
//	midnight := date.to_utc(chicago, date.start_of_day(wall))

// is_past reports whether t is before the application's now.
pub fn is_past(ctx context.Context, t time.Time) bool {
	return utc_of(t).unix_nano() < utc_of(now(ctx)).unix_nano()
}

// is_future reports whether t is after the application's now.
pub fn is_future(ctx context.Context, t time.Time) bool {
	return utc_of(t).unix_nano() > utc_of(now(ctx)).unix_nano()
}

// is_today reports whether t falls on today's date.
pub fn is_today(ctx context.Context, t time.Time) bool {
	return days_from_today(ctx, t) == 0
}

// is_tomorrow reports whether t falls on tomorrow's date.
pub fn is_tomorrow(ctx context.Context, t time.Time) bool {
	return days_from_today(ctx, t) == 1
}

// is_yesterday reports whether t falls on yesterday's date.
pub fn is_yesterday(ctx context.Context, t time.Time) bool {
	return days_from_today(ctx, t) == -1
}

fn days_from_today(ctx context.Context, t time.Time) i64 {
	return dates_between(now(ctx), t)
}

// dates_between is how many dates b's date is after a's.
fn dates_between(a time.Time, b time.Time) i64 {
	return of(utc_of(b)).days() - of(utc_of(a)).days()
}

// is_weekend reports whether t falls on a Saturday or Sunday.
pub fn is_weekend(t time.Time) bool {
	weekday := of(utc_of(t)).weekday()
	return weekday == 0 || weekday == 6
}

// is_weekday reports whether t falls on Monday through Friday.
pub fn is_weekday(t time.Time) bool {
	return !is_weekend(t)
}

// is_same_day reports whether a and b fall on the same date.
pub fn is_same_day(a time.Time, b time.Time) bool {
	return dates_between(a, b) == 0
}

// is_between reports whether t is from start to end, both included.
pub fn is_between(t time.Time, start time.Time, end time.Time) bool {
	n := utc_of(t).unix_nano()
	return n >= utc_of(start).unix_nano() && n <= utc_of(end).unix_nano()
}

fn at_clock(d Date, hour int, minute int, second int, nanosecond int) time.Time {
	return time.unix_nanosecond(d.days() * 86400 + (hour * 60 + minute) * 60 + second, nanosecond)
}

// start_of_day is midnight at the start of t's date.
pub fn start_of_day(t time.Time) time.Time {
	return at_clock(of(utc_of(t)), 0, 0, 0, 0)
}

// end_of_day is the last nanosecond of t's date, so that start_of_day and
// end_of_day bound the whole day, as for a day's orders.
pub fn end_of_day(t time.Time) time.Time {
	return at_clock(of(utc_of(t)), 23, 59, 59, 999_999_999)
}

// start_of_week is midnight on the Monday that starts t's week.
pub fn start_of_week(t time.Time) time.Time {
	d := of(utc_of(t))
	return at_clock(d.add_days(-((d.weekday() + 6) % 7)), 0, 0, 0, 0)
}

// first_of_month is midnight on the first of t's month.
pub fn first_of_month(t time.Time) time.Time {
	d := of(utc_of(t))
	return at_clock(Date{d.year, d.month, 1}, 0, 0, 0, 0)
}

// last_of_month is the last nanosecond of t's month, so that
// first_of_month and last_of_month bound the whole month.
pub fn last_of_month(t time.Time) time.Time {
	d := of(utc_of(t))
	return at_clock(Date{d.year, d.month, days_in(d.year, d.month)}, 23, 59, 59, 999_999_999)
}

// add_months is t months later, or earlier for a negative count, at the
// same time of day, kept within the month it lands in: January 31 and a
// month is February 28, or 29 in a leap year.
pub fn add_months(t time.Time, months int) time.Time {
	u := utc_of(t)
	d := of(u).add_months(months)
	return at_clock(d, u.hour, u.minute, u.second, u.nanosecond)
}

// add_years is t years later, kept within its month as add_months: a year
// after February 29 is February 28.
pub fn add_years(t time.Time, years int) time.Time {
	return add_months(t, 12 * years)
}

// today_in is today's date in a time zone, such as a user's: at 03:00 UTC
// it's still yesterday in Chicago.
pub fn today_in(ctx context.Context, loc &time.Location) Date {
	return of(zoned(now(ctx), loc).wall)
}

// duration_for_humans says how long a duration is in its largest whole
// unit: "less than a second", "45 seconds", "4 minutes", "2 weeks". A
// negative one is said as its length.
pub fn duration_for_humans(d time.Duration) string {
	n := if i64(d) < 0 { -i64(d) } else { i64(d) }
	if n < i64(time.second) {
		return 'less than a second'
	}
	day := 24 * i64(time.hour)
	mut amount := n / i64(time.second)
	mut unit := 'second'
	for size, name in {
		365 * day:         'year'
		30 * day:          'month'
		7 * day:           'week'
		day:               'day'
		i64(time.hour):    'hour'
		i64(time.minute):  'minute'
	} {
		if n >= size {
			amount, unit = n / size, name
			break
		}
	}
	return '${amount} ${unit}${if amount != 1 { 's' } else { '' }}'
}
