// The Go port's date/date_test.go and civil_test.go, for relative times.
module date

import time

fn at_utc(year int, month int, day int, hour int, minute int, second int) time.Time {
	return time.new(year: year, month: month, day: day, hour: hour, minute: minute, second: second)
}

fn rel(then time.Time, now_at time.Time) string {
	return relative(utc_of(then), utc_of(now_at), 'just now', false)
}

fn test_for_humans() {
	now_at := at_utc(2000, 1, 1, 0, 0, 0)
	cases := {
		i64(0):                                          'just now'
		-61 * i64(time.second):                          '1 minute ago'
		-3 * i64(time.minute):                           '3 minutes ago'
		2 * i64(time.hour) + 30 * i64(time.minute):      'in 2 hours'
		-25 * i64(time.hour):                            '1 day ago'
		-9 * 24 * i64(time.hour):                        '1 week ago'
		-45 * 24 * i64(time.hour):                       '1 month ago'
		-400 * 24 * i64(time.hour):                      '1 year ago'
	}
	for offset, want in cases {
		got := rel(now_at.add(time.Duration(offset)), now_at)
		assert got == want, '${offset}: ${got}'
	}
}

fn test_compact_for_humans() {
	now_at := at_utc(2024, 3, 1, 12, 0, 0)
	compact := fn [now_at] (then time.Time) string {
		return relative(utc_of(then), utc_of(now_at), 'just now', true)
	}
	assert compact(now_at.add(500 * time.millisecond)) == 'just now'
	assert compact(now_at.add(-4 * time.minute - 30 * time.second)) == '4m ago'
	assert compact(now_at.add(2 * time.hour + 45 * time.minute)) == 'in 2h'
	month_ago := at_utc(2024, 2, 1, 12, 0, 0)
	assert compact(month_ago) == '1mo ago'
	assert compact(month_ago.add(time.second)) == '4w ago'
}

fn test_for_humans_follows_the_calendar() {
	now_at := at_utc(2026, 10, 5, 14, 30, 0)
	assert rel(at_utc(2026, 11, 4, 14, 30, 0), now_at) == 'in 4 weeks'
	assert rel(at_utc(2026, 9, 6, 14, 30, 0), now_at) == '4 weeks ago'
	assert rel(at_utc(2026, 9, 5, 14, 30, 0), now_at) == '1 month ago'
	assert rel(at_utc(2026, 11, 5, 14, 29, 59), now_at) == 'in 4 weeks'
	assert rel(at_utc(2025, 10, 5, 14, 30, 0), now_at) == '1 year ago'
	assert rel(at_utc(2025, 10, 6, 0, 0, 0), now_at) == '11 months ago'
	assert rel(now_at.add(-23 * time.hour), now_at) == '23 hours ago'
	assert rel(now_at.add(-59 * time.second), now_at) == '59 seconds ago'
	assert rel(now_at.add(500 * time.millisecond), now_at) == 'just now'
	assert rel(at_utc(2026, 2, 1, 9, 0, 0), at_utc(2026, 3, 1, 9, 0, 0)) == '1 month ago'
}

fn test_date_for_humans_counts_whole_days() {
	today_at := Date{2026, 11, 18}
	day := fn [today_at] (d Date) string {
		return relative(d.utc(), today_at.utc(), 'today', false)
	}
	assert day(today_at) == 'today'
	assert day(today_at.add_days(1)) == 'in 1 day'
	assert day(today_at.add_days(-3)) == '3 days ago'
	assert day(today_at.add_days(15)) == 'in 2 weeks'
	assert day(today_at.add_months(-2)) == '2 months ago'
	assert day(today_at.add_years(1)) == 'in 1 year'
}
