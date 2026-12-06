module schedule

import time

const minute_field = 0
const hour_field = 1
const day_field = 2
const month_field = 3
const weekday_field = 4

fn (mut t Task) set(field int, value string) &Task {
	t.fields[field] = value
	return t
}

fn list(values []int) string {
	return values.map(it.str()).join(',')
}

// cron runs the task on a cron expression, such as */5 8-17 * * MON-FRI.
pub fn (mut t Task) cron(expression string) &Task {
	fields := expression.fields()
	if fields.len != 5 {
		return t.fail('the cron expression "${expression}" needs five fields, such as */5 8-17 * * MON-FRI')
	}
	t.fields = fields
	return t
}

pub fn (mut t Task) every_minute() &Task {
	return t.set(minute_field, '*')
}

// every_second and the others below run the task again and again within
// each minute it runs, as Laravel's sub-minute tasks.
pub fn (mut t Task) every_second() &Task {
	return t.repeat_every(time.second)
}

pub fn (mut t Task) every_two_seconds() &Task {
	return t.repeat_every(2 * time.second)
}

pub fn (mut t Task) every_five_seconds() &Task {
	return t.repeat_every(5 * time.second)
}

pub fn (mut t Task) every_ten_seconds() &Task {
	return t.repeat_every(10 * time.second)
}

pub fn (mut t Task) every_fifteen_seconds() &Task {
	return t.repeat_every(15 * time.second)
}

pub fn (mut t Task) every_twenty_seconds() &Task {
	return t.repeat_every(20 * time.second)
}

pub fn (mut t Task) every_thirty_seconds() &Task {
	return t.repeat_every(30 * time.second)
}

fn (mut t Task) repeat_every(d time.Duration) &Task {
	t.repeat = d
	return t.every_minute()
}

pub fn (mut t Task) every_two_minutes() &Task {
	return t.set(minute_field, '*/2')
}

pub fn (mut t Task) every_three_minutes() &Task {
	return t.set(minute_field, '*/3')
}

pub fn (mut t Task) every_four_minutes() &Task {
	return t.set(minute_field, '*/4')
}

pub fn (mut t Task) every_five_minutes() &Task {
	return t.set(minute_field, '*/5')
}

pub fn (mut t Task) every_ten_minutes() &Task {
	return t.set(minute_field, '*/10')
}

pub fn (mut t Task) every_fifteen_minutes() &Task {
	return t.set(minute_field, '*/15')
}

pub fn (mut t Task) every_thirty_minutes() &Task {
	return t.set(minute_field, '*/30')
}

pub fn (mut t Task) hourly() &Task {
	return t.hourly_at(0)
}

pub fn (mut t Task) hourly_at(minute int) &Task {
	t.set(minute_field, minute.str())
	return t.set(hour_field, '*')
}

pub fn (mut t Task) every_two_hours() &Task {
	return t.every_hours(2)
}

pub fn (mut t Task) every_three_hours() &Task {
	return t.every_hours(3)
}

pub fn (mut t Task) every_four_hours() &Task {
	return t.every_hours(4)
}

pub fn (mut t Task) every_six_hours() &Task {
	return t.every_hours(6)
}

fn (mut t Task) every_hours(hours int) &Task {
	t.set(minute_field, '0')
	return t.set(hour_field, '*/${hours}')
}

pub fn (mut t Task) daily() &Task {
	return t.at('00:00')
}

pub fn (mut t Task) daily_at(at string) &Task {
	return t.at(at)
}

// at runs the task at a time of day, in UTC, such as 13:00.
pub fn (mut t Task) at(at string) &Task {
	minutes := parse_time(at) or { return t.fail(err.msg()) }
	t.set(minute_field, (minutes % 60).str())
	return t.set(hour_field, (minutes / 60).str())
}

pub fn (mut t Task) twice_daily(first int, second int) &Task {
	return t.twice_daily_at(first, second, 0)
}

pub fn (mut t Task) twice_daily_at(first int, second int, minute int) &Task {
	t.set(minute_field, minute.str())
	return t.set(hour_field, list([first, second]))
}

pub fn (mut t Task) weekly() &Task {
	t.daily()
	return t.sundays()
}

// weekly_on runs the task on a day of the week (0 is Sunday) at a time.
pub fn (mut t Task) weekly_on(day int, at string) &Task {
	t.days(day)
	return t.at(at)
}

// days runs the task on days of the week, 0 for Sunday to 6 for Saturday.
pub fn (mut t Task) days(days ...int) &Task {
	return t.set(weekday_field, list(days))
}

pub fn (mut t Task) weekdays() &Task {
	return t.set(weekday_field, '1-5')
}

pub fn (mut t Task) weekends() &Task {
	return t.set(weekday_field, '0,6')
}

pub fn (mut t Task) mondays() &Task {
	return t.days(1)
}

pub fn (mut t Task) tuesdays() &Task {
	return t.days(2)
}

pub fn (mut t Task) wednesdays() &Task {
	return t.days(3)
}

pub fn (mut t Task) thursdays() &Task {
	return t.days(4)
}

pub fn (mut t Task) fridays() &Task {
	return t.days(5)
}

pub fn (mut t Task) saturdays() &Task {
	return t.days(6)
}

pub fn (mut t Task) sundays() &Task {
	return t.days(0)
}

pub fn (mut t Task) monthly() &Task {
	return t.monthly_on(1, '00:00')
}

pub fn (mut t Task) monthly_on(day int, at string) &Task {
	t.set(day_field, day.str())
	return t.at(at)
}

pub fn (mut t Task) days_of_month(days ...int) &Task {
	t.daily()
	return t.set(day_field, list(days))
}

pub fn (mut t Task) twice_monthly(first int, second int, at string) &Task {
	t.days_of_month(first, second)
	return t.at(at)
}

pub fn (mut t Task) last_day_of_month(at string) &Task {
	t.set(day_field, 'L')
	return t.at(at)
}

pub fn (mut t Task) quarterly() &Task {
	return t.quarterly_on(1, '00:00')
}

pub fn (mut t Task) quarterly_on(day int, at string) &Task {
	t.monthly_on(day, at)
	return t.set(month_field, '1,4,7,10')
}

pub fn (mut t Task) yearly() &Task {
	return t.yearly_on(1, 1, '00:00')
}

// yearly_on runs the task on a day of a month (1 for January) at a time.
pub fn (mut t Task) yearly_on(month int, day int, at string) &Task {
	t.monthly_on(day, at)
	return t.set(month_field, month.str())
}
