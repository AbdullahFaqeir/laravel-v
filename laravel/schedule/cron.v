// Module schedule runs an application's tasks on a schedule, as Laravel's
// task scheduling and the Go port's schedule package: a cron line on the
// server runs `schedule:run` every minute, which runs the tasks that are
// due, or `schedule:work` does it in the foreground.
module schedule

import strconv
import time

// Expression is a parsed cron expression: a bit set for each field, as the
// Go port's expression.
struct Expression {
mut:
	minute      u64
	hour        u64
	day         u64
	month       u64
	weekday     u64
	last_day    bool
	any_day     bool
	any_weekday bool
}

struct CronField {
	name  string
	min   int
	max   int
	names []string
}

const cron_fields = [
	CronField{
		name: 'minute'
		min:  0
		max:  59
	},
	CronField{
		name: 'hour'
		min:  0
		max:  23
	},
	CronField{
		name: 'day of the month'
		min:  1
		max:  31
	},
	CronField{
		name:  'month'
		min:   1
		max:   12
		names: ['JAN', 'FEB', 'MAR', 'APR', 'MAY', 'JUN', 'JUL', 'AUG', 'SEP', 'OCT', 'NOV', 'DEC']
	},
	CronField{
		name:  'day of the week'
		min:   0
		max:   7
		names: ['SUN', 'MON', 'TUE', 'WED', 'THU', 'FRI', 'SAT']
	},
]

// parse_expression reads a cron expression of five fields, with lists,
// ranges, steps, month and weekday names, and L for the last day of the
// month.
fn parse_expression(text string) !Expression {
	parts := text.fields()
	if parts.len != 5 {
		return error('the cron expression "${text}" needs five fields, such as */5 8-17 * * MON-FRI')
	}
	mut e := Expression{}
	for i, given in parts {
		mut part := given
		if i == 2 {
			kept, last := without_last(part)
			part = kept
			e.last_day = last
			if part == '' {
				continue
			}
		}
		set := cron_fields[i].parse(part) or {
			return error('the cron expression "${text}": ${err.msg()}')
		}
		match i {
			0 { e.minute = set }
			1 { e.hour = set }
			2 { e.day = set }
			3 { e.month = set }
			else { e.weekday = set }
		}
	}
	if e.weekday & (u64(1) << 7) != 0 {
		e.weekday |= 1
	}
	e.any_day = parts[2] == '*'
	e.any_weekday = parts[4] == '*'
	return e
}

fn without_last(part string) (string, bool) {
	mut kept := []string{}
	mut last := false
	for item in part.split(',') {
		if item.to_upper() == 'L' {
			last = true
			continue
		}
		kept << item
	}
	return kept.join(','), last
}

fn (f CronField) parse(part string) !u64 {
	mut set := u64(0)
	for item in part.split(',') {
		span := item.all_before('/')
		stepped := item.contains('/')
		mut step := 1
		if stepped {
			step_text := item.all_after('/')
			n := strconv.atoi(step_text) or { 0 }
			if n < 1 {
				return error('the ${f.name} step "${step_text}" isn\'t a whole number above zero')
			}
			step = n
		}
		mut low, mut high := f.min, f.max
		if span == '*' {
		} else if span.contains('-') {
			low = f.value(span.all_before('-'))!
			high = f.value(span.all_after('-'))!
			if low > high {
				return error('the ${f.name} range "${span}" runs backward')
			}
		} else {
			low = f.value(span)!
			if !stepped {
				high = low
			}
		}
		for v := low; v <= high; v += step {
			set |= u64(1) << v
		}
	}
	return set
}

fn (f CronField) value(text string) !int {
	for i, name in f.names {
		if text.to_upper() == name {
			return i + f.min
		}
	}
	n := strconv.atoi(text) or { return error('the ${f.name} "${text}" isn\'t from ${f.min} to ${f.max}') }
	if n < f.min || n > f.max {
		return error('the ${f.name} "${text}" isn\'t from ${f.min} to ${f.max}')
	}
	return n
}

// matches reports whether the expression runs at a minute, in UTC.
fn (e Expression) matches(t time.Time) bool {
	return has(e.minute, t.minute) && has(e.hour, t.hour) && has(e.month, t.month)
		&& e.matches_day(t)
}

fn (e Expression) matches_day(t time.Time) bool {
	day := has(e.day, t.day) || (e.last_day && add_days(t, 1).day == 1)
	weekday := has(e.weekday, weekday_of(t))
	if e.any_day || e.any_weekday {
		return day && weekday
	}
	return day || weekday
}

fn has(set u64, v int) bool {
	return set & (u64(1) << v) != 0
}

// next returns the first minute after t that the expression runs at,
// within four years, and false when there is none.
fn (e Expression) next(after time.Time) (time.Time, bool) {
	mut end_day := after.day
	if after.month == 2 && after.day == 29 && !time.is_leap_year(after.year + 4) {
		end_day = 28
	}
	end := utc(after.year + 4, after.month, end_day, after.hour, after.minute)
	mut t := time.unix(after.unix() - after.unix() % 60 + 60)
	for t.unix() <= end.unix() {
		if !has(e.month, t.month) {
			t = utc(t.year, t.month + 1, 1, 0, 0)
		} else if !e.matches_day(t) {
			t = add_days(utc(t.year, t.month, t.day, 0, 0), 1)
		} else if !has(e.hour, t.hour) {
			t = time.unix(t.unix() - t.unix() % 3600 + 3600)
		} else if !has(e.minute, t.minute) {
			t = time.unix(t.unix() + 60)
		} else {
			return t, true
		}
	}
	return time.Time{}, false
}

// utc makes a time in UTC, carrying a 13th month into the next year.
fn utc(year int, month int, day int, hour int, minute int) time.Time {
	mut y, mut m := year, month
	for m > 12 {
		m -= 12
		y++
	}
	first := time.new(time.Time{
		year:  y
		month: m
		day:   1
	})
	return time.unix(first.unix() + i64(day - 1) * 86400 + i64(hour) * 3600 + i64(minute) * 60)
}

fn add_days(t time.Time, days int) time.Time {
	return time.unix(t.unix() + i64(days) * 86400)
}

// weekday_of is Go's Weekday: Sunday is 0.
fn weekday_of(t time.Time) int {
	return t.day_of_week() % 7
}
