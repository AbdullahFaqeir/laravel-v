module date

import context
import time

// The Go port's calendar_test.go, in UTC: V's times have no location.

fn at(t time.Time) context.Context {
	mut clock := new_clock()
	clock.stop_at(t)
	return with_clock(context.background(), clock)
}

fn utc(year int, month int, day int, hour int, minute int, second int, nanosecond int) time.Time {
	return time.unix_nanosecond(Date{year, month, day}.days() * 86400 + (hour * 60 + minute) * 60 +
		second, nanosecond)
}

fn test_checks_against_now() {
	now_at := utc(2000, 1, 1, 0, 0, 0, 0)
	ctx := at(now_at)
	assert is_past(ctx, now_at.add(-time.second)) && !is_past(ctx, now_at.add(time.second))
	assert is_future(ctx, now_at.add(time.second)) && !is_future(ctx, now_at)
}

fn test_day_checks() {
	ctx := at(utc(2000, 1, 1, 0, 0, 0, 0))
	assert is_yesterday(ctx, utc(1999, 12, 31, 16, 0, 0, 0))
	assert !is_today(ctx, utc(1999, 12, 31, 16, 0, 0, 0))
	assert is_today(ctx, utc(2000, 1, 1, 23, 59, 59, 0))
	assert is_tomorrow(ctx, utc(2000, 1, 2, 5, 0, 0, 0))
}

fn test_today_in_is_the_date_in_the_location() {
	chicago := load_location('America/Chicago')!
	ctx := at(utc(2000, 1, 1, 3, 0, 0, 0))
	// At 03:00 UTC, it's still December 31 in Chicago.
	assert today_in(ctx, chicago) == Date{1999, 12, 31}
	assert today_in(ctx, utc_location()) == Date{2000, 1, 1}
}

fn test_weekends() {
	saturday := utc(2000, 1, 1, 12, 0, 0, 0)
	monday := utc(2000, 1, 3, 12, 0, 0, 0)
	assert is_weekend(saturday) && !is_weekday(saturday)
	assert !is_weekend(monday) && is_weekday(monday)
}

fn test_is_same_day() {
	assert is_same_day(utc(2000, 1, 1, 0, 0, 0, 0), utc(2000, 1, 1, 23, 0, 0, 0))
	assert !is_same_day(utc(2000, 1, 1, 23, 0, 0, 0), utc(2000, 1, 2, 1, 0, 0, 0))
}

fn test_is_between_includes_both_ends() {
	start := utc(2000, 1, 1, 0, 0, 0, 0)
	end := start.add(time.hour)
	assert is_between(start, start, end) && is_between(end, start, end)
	assert is_between(start.add(time.minute), start, end)
	assert !is_between(start.add(-time.nanosecond), start, end)
	assert !is_between(end.add(time.nanosecond), start, end)
}

fn test_boundaries() {
	wednesday := utc(2024, 2, 14, 15, 4, 5, 6)
	sunday := utc(2024, 2, 18, 9, 0, 0, 0)
	for name, got_want in {
		'start_of_day':                 [start_of_day(wednesday), utc(2024, 2, 14, 0, 0, 0, 0)]
		'end_of_day':                   [end_of_day(wednesday), utc(2024, 2, 14, 23, 59, 59, 999_999_999)]
		'start_of_week':                [start_of_week(wednesday), utc(2024, 2, 12, 0, 0, 0, 0)]
		'start_of_week on a Sunday':    [start_of_week(sunday), utc(2024, 2, 12, 0, 0, 0, 0)]
		'first_of_month':               [first_of_month(wednesday), utc(2024, 2, 1, 0, 0, 0, 0)]
		'last_of_month in a leap year': [last_of_month(wednesday), utc(2024, 2, 29, 23, 59, 59, 999_999_999)]
		'last_of_month in December':    [last_of_month(utc(2024, 12, 5, 0, 0, 0, 0)), utc(2024, 12, 31, 23, 59, 59, 999_999_999)]
	} {
		assert got_want[0].unix_nano() == got_want[1].unix_nano(), '${name}: ${got_want[0]}, want ${got_want[1]}'
	}
}

fn test_add_months_keeps_the_day_within_the_month() {
	jan31 := utc(2024, 1, 31, 10, 30, 0, 5)
	assert add_months(jan31, 1).unix_nano() == utc(2024, 2, 29, 10, 30, 0, 5).unix_nano()
	assert add_months(jan31, -2).unix_nano() == utc(2023, 11, 30, 10, 30, 0, 5).unix_nano()
	assert add_years(utc(2024, 2, 29, 0, 0, 0, 0), 1).unix_nano() == utc(2025, 2, 28, 0, 0, 0, 0).unix_nano()
}

fn test_duration_for_humans() {
	for d, want in {
		time.Duration(0):     'less than a second'
		999 * time.millisecond: 'less than a second'
		45 * time.second:       '45 seconds'
		61 * time.second:       '1 minute'
		-4 * time.minute:       '4 minutes'
		90 * time.minute:       '1 hour'
		15 * 24 * time.hour:    '2 weeks'
	} {
		assert duration_for_humans(d) == want, '${d}: ${duration_for_humans(d)}'
	}
}
