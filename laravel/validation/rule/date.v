module rule

import context
import time
import laravel.date as civil
import laravel.validation

// date needs a calendar date with a four-digit year, such as
// 2026-02-28.
pub const date = Check{
	name:   'date'
	passes: fn (f validation.Field) bool {
		calendar(f.value) or { return false }
		return true
	}
}

// date_time needs an RFC 3339 timestamp with seconds and an offset, such
// as 2026-02-28T09:30:00Z.
pub const date_time = Check{
	name:   'date'
	passes: fn (f validation.Field) bool {
		instant(f.value) or { return false }
		return true
	}
}

// date_format needs text that matches one of the Go time layouts (as Go's
// time.Parse takes them) exactly: it parses with the layout and formats back
// to the same text. date_format('02/01/2006') passes "29/02/2024" and fails
// "29/02/2023" and "1/02/2024".
pub fn date_format(layouts ...string) Check {
	return Check{
		name:    'date_format'
		passes:  fn [layouts] (f validation.Field) bool {
			txt := string_value(f.value) or { return false }
			for layout in layouts {
				t := parse_layout(layout, txt) or { continue }
				if format_layout(t, layout) == txt {
					return true
				}
			}
			return false
		}
		replace: fixed({
			'format': layouts.join(', ')
		})
	}
}

// timezone needs a time zone name from the IANA database, such as
// "America/Chicago", as Go's time.LoadLocation takes it: the names of Go
// 1.27's embedded database (tzdata 2026c) and UTC. Empty text and "Local"
// fail.
pub const timezone = Check{
	name:   'timezone'
	passes: fn (f validation.Field) bool {
		name := string_value(f.value) or { return false }
		if name == '' || name == 'Local' {
			return false
		}
		return name == 'UTC' || name in timezone_names
	}
}

// after_today needs a date after today. Today is the application clock's
// date in UTC, and a timestamp counts by its date in UTC.
pub const after_today = today_rule('after_today', fn (order int) bool {
	return order > 0
})

// today_or_after needs today's date or a later one.
pub const today_or_after = today_rule('today_or_after', fn (order int) bool {
	return order >= 0
})

// before_today needs a date before today.
pub const before_today = today_rule('before_today', fn (order int) bool {
	return order < 0
})

// today_or_before needs today's date or an earlier one.
pub const today_or_before = today_rule('today_or_before', fn (order int) bool {
	return order <= 0
})

// after needs a date or timestamp after other: a pointer to another field
// of the form, such as &f.starts_on, a date.Date or a time.Time. Both must
// be calendar dates, as date reads them, or both timestamps, as
// date_time reads them; timestamps compare as instants.
//
// after panics when other is a zero date or time, or of another type.
pub fn after[T](other T) Check {
	return dated('after', other, fn (order int) bool {
		return order > 0
	})
}

// after_or_equal needs a date or timestamp on or after other.
pub fn after_or_equal[T](other T) Check {
	return dated('after_or_equal', other, fn (order int) bool {
		return order >= 0
	})
}

// before needs a date or timestamp before other.
pub fn before[T](other T) Check {
	return dated('before', other, fn (order int) bool {
		return order < 0
	})
}

// before_or_equal needs a date or timestamp on or before other.
pub fn before_or_equal[T](other T) Check {
	return dated('before_or_equal', other, fn (order int) bool {
		return order <= 0
	})
}

// date_equals needs the same date or timestamp as other.
pub fn date_equals[T](other T) Check {
	return dated('date_equals', other, fn (order int) bool {
		return order == 0
	})
}

// A Moment is a field's date or timestamp.
struct Moment {
	t       time.Time
	instant bool
}

fn parse_moment(value validation.Value) ?Moment {
	if t := calendar(value) {
		return Moment{
			t: t
		}
	}
	t := instant(value)?
	return Moment{
		t:       t
		instant: true
	}
}

fn dated[T](name string, other T, passes fn (int) bool) Check {
	$if T is civil.Date {
		t := calendar(other) or {
			panic('validation: rule.${name} needs a valid date.Date (give &f.field to compare with another field)')
		}
		return fixed_dated(name, Moment{
			t: t
		}, other.str(), passes)
	} $else $if T is time.Time {
		if other.year == 0 && other.month == 0 && other.day == 0 {
			panic('validation: rule.${name} needs a time.Time that is not zero (give &f.field to compare with another field)')
		}
		return fixed_dated(name, Moment{
			t:       other
			instant: true
		}, validation.format_rfc3339_nano(other), passes)
	} $else $if T is $pointer {
		ptr, typ, type_name := pointee(other)
		return Check{
			name:        name
			other_ptr:   ptr
			other_typ:   typ
			other_name:  type_name
			passes_ref:  fn [passes] (f validation.Field, other_path string) bool {
				value := parse_moment(f.value) or { return false }
				limit := parse_moment(f.other(other_path).value) or { return false }
				return limit.instant == value.instant
					&& passes(validation.compare_times(value.t, limit.t))
			}
			replace_ref: fn (f validation.Field, other_path string) map[string]string {
				label := f.other(other_path).label()
				return {
					'date':  label
					'other': label
				}
			}
		}
	} $else {
		$compile_error('rule: compare a date with a field pointer, a date.Date or a time.Time')
	}
	return Check{}
}

fn pointee[E](p &E) (voidptr, int, string) {
	return other_ref(p)
}

fn fixed_dated(name string, limit Moment, label string, passes fn (int) bool) Check {
	return Check{
		name:    name
		passes:  fn [limit, passes] (f validation.Field) bool {
			value := parse_moment(f.value) or { return false }
			return limit.instant == value.instant && passes(validation.compare_times(value.t, limit.t))
		}
		replace: fixed({
			'date':  label
			'other': label
		})
	}
}

// today_rule returns a rule that compares a field's date in UTC with
// today's.
fn today_rule(name string, passes fn (int) bool) Check {
	return Check{
		name:       name
		passes_ctx: fn [passes] (ctx context.Context, f validation.Field) bool {
			value := parse_moment(f.value) or { return false }
			day := civil.of(validation.to_utc(value.t)).str()
			today := civil.of(validation.to_utc(civil.now(ctx))).str()
			return passes(validation.compare_strings(day, today))
		}
	}
}

fn calendar(value validation.Value) ?time.Time {
	if value is civil.Date {
		return validation.parse_calendar_date(value.str())
	}
	txt := string_value(value)?
	return validation.parse_calendar_date(txt)
}

fn instant(value validation.Value) ?time.Time {
	if value is time.Time {
		return value
	}
	txt := string_value(value)?
	return validation.parse_timestamp(txt)
}
