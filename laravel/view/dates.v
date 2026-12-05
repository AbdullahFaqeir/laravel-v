module view

import time
import laravel.date
import laravel.jinja

const default_date_format = '%B %-d, %Y'

// date_filter is `{{ post.created_at|date }}`, `|date("%b %-d, %H:%M")` or
// `|date(tz="America/Chicago")`: the date in strftime's format, in UTC
// unless given another time zone. A missing date displays nothing.
fn date_filter(mut state jinja.State, args []jinja.Value) !jinja.Value {
	positional, kwargs := jinja.split_kwargs(args)
	if positional.len == 0 {
		return jinja.error_of(.missing_argument)
	}
	if positional.len > 2 {
		return jinja.error_of(.too_many_arguments)
	}
	mut kw := unsafe { kwargs }
	zone_name := kw.get('tz') or { jinja.none_value }
	kw.assert_all_used()!
	loc := if zone_name.is_none() || zone_name.is_undefined() {
		date.utc_location()
	} else {
		name := zone_name.as_str() or { return jinja.new_error(.invalid_operation, 'value is not a string') }
		date.load_location(name) or { return jinja.new_error(.invalid_operation, err.msg()) }
	}
	format := if positional.len > 1 && !positional[1].is_none() {
		positional[1].as_str() or { return jinja.new_error(.invalid_operation, 'value is not a string') }
	} else {
		default_date_format
	}
	t, found := read_date(positional[0], 'date', loc)!
	if !found {
		return jinja.none_value
	}
	text := date.strftime(date.zoned(t, loc), format) or {
		return jinja.new_error(.invalid_operation, '`date` can\'t format the date: ${err.msg()}')
	}
	return jinja.from_str(text)
}

// for_humans_filter is `|for_humans` and `|compact_for_humans`: how long
// ago, or until, a date is, from the application's clock. A date without a
// time counts days, so today's date is today.
fn for_humans_filter(mut state jinja.State, args []jinja.Value, compact bool) !jinja.Value {
	value := one_arg(args)!
	ctx := context_of(state)!
	if text := value.as_str() {
		if day := date.parse(text) {
			return jinja.from_str(if compact { day.compact_for_humans(ctx) } else { day.for_humans(ctx) })
		}
	}
	filter := if compact { 'compact_for_humans' } else { 'for_humans' }
	t, found := read_date(value, filter, date.utc_location())!
	if !found {
		return jinja.none_value
	}
	return jinja.from_str(if compact {
		date.compact_for_humans(ctx, t)
	} else {
		date.for_humans(ctx, t)
	})
}

// read_date reads a date for a filter: a timestamp such as
// 2026-10-05T14:30:00Z, a date and time without an offset or a date such
// as 2026-10-05, read in the zone, or a Unix timestamp. None and undefined
// read as no date.
fn read_date(value jinja.Value, filter string, loc &time.Location) !(time.Time, bool) {
	if value.is_none() || value.is_undefined() {
		return time.Time{}, false
	}
	if value.kind() == .number {
		seconds := value.as_i64() or { return unreadable(filter, value.display()) }
		return time.unix(seconds), true
	}
	text := value.as_str() or { return unreadable(filter, value.display()) }
	if t := parse_timestamp(text) {
		return t, true
	}
	if wall := parse_civil(text) {
		return date.to_utc(loc, wall), true
	}
	if day := date.parse(text) {
		return date.to_utc(loc, day.utc()), true
	}
	return unreadable(filter, text)
}

fn unreadable(filter string, value string) IError {
	return jinja.new_error(.invalid_operation, '`${filter}` can\'t read `${value}` as a date: give it a timestamp such as `2026-10-05T14:30:00Z`, a date such as `2026-10-05`, or a Unix timestamp')
}

// parse_timestamp reads a date and time with an offset, such as
// 2026-10-05T14:30:00Z or 2026-10-05 14:30:00.5-05:00, and the zoned form
// that names a zone after it in brackets.
fn parse_timestamp(text string) ?time.Time {
	mut s := text
	if s.ends_with(']') {
		s = s.all_before('[')
	}
	mut offset := 0
	if s.ends_with('Z') || s.ends_with('z') {
		s = s[..s.len - 1]
	} else {
		// The offset is the last + or -, after the date's own dashes.
		mut i := s.len - 1
		for i >= 0 && s[i] != `+` && s[i] != `-` {
			i--
		}
		if i < 10 {
			return none
		}
		sign := if s[i] == `-` { -1 } else { 1 }
		digits := s[i + 1..].replace(':', '')
		if digits.len !in [2, 4, 6] || !digits.bytes().all(it.is_digit()) {
			return none
		}
		hours := digits[..2].int()
		minutes := if digits.len >= 4 { digits[2..4].int() } else { 0 }
		seconds := if digits.len == 6 { digits[4..6].int() } else { 0 }
		if hours > 25 || minutes > 59 || seconds > 59 {
			return none
		}
		offset = sign * (hours * 3600 + minutes * 60 + seconds)
		s = s[..i]
	}
	wall := parse_civil(s)?
	return time.unix_nanosecond(wall.unix() - offset, wall.nanosecond)
}

// parse_civil reads a date and time without an offset, such as
// 2026-10-05T14:30, 2026-10-05T14:30:00 or 2026-10-05 14:30:00.123.
fn parse_civil(s string) ?time.Time {
	if s.len < 16 || s[10] !in [`T`, `t`, ` `] {
		return none
	}
	day := date.parse(s[..10]) or { return none }
	clock := s[11..]
	if clock.len < 5 || clock[2] != `:` {
		return none
	}
	hour := two_digits(clock[0..2])?
	minute := two_digits(clock[3..5])?
	mut second := 0
	mut nanos := 0
	if clock.len > 5 {
		if clock[5] != `:` || clock.len < 8 {
			return none
		}
		second = two_digits(clock[6..8])?
		rest := clock[8..]
		if rest != '' {
			if rest[0] !in [`.`, `,`] || rest.len < 2 || rest.len > 10
				|| !rest[1..].bytes().all(it.is_digit()) {
				return none
			}
			nanos = (rest[1..] + '0'.repeat(9 - (rest.len - 1))).int()
		}
	}
	if hour > 23 || minute > 59 || second > 59 {
		return none
	}
	base := time.new(year: day.year, month: day.month, day: day.day, hour: hour, minute: minute, second: second)
	return time.unix_nanosecond(base.unix(), nanos)
}

fn two_digits(s string) ?int {
	if s.len != 2 || !s[0].is_digit() || !s[1].is_digit() {
		return none
	}
	return s.int()
}
