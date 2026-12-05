module db

import time

// where_exists keeps rows for which a subquery finds a row:
//
//	users := db.table('users').where_exists(
//		db.table('orders').select_raw('1').where_column('orders.user_id', '=', 'users.id'))
pub fn (q Query) where_exists(sub Query) Query {
	return q.exists_cond('exists', sub)
}

// where_not_exists keeps rows for which a subquery finds no row.
pub fn (q Query) where_not_exists(sub Query) Query {
	return q.exists_cond('not exists', sub)
}

fn (q &Query) exists_cond(word string, sub Query) Query {
	return q.custom('and', fn [word, sub] (dialect Dialect) !Expr {
		stmt, args := sub.select_sql(dialect)!
		return Expr{
			sql:  '${word} (${stmt})'
			args: args
		}
	})
}

// where_sub compares the one value a subquery reads with a value:
//
//	recent := db.table('posts').select_raw('count(*)').where_column('posts.user_id', '=', 'users.id')
//	authors := db.table('users').where_sub(recent, '>=', 3)
pub fn (q Query) where_sub(sub Query, op string, value Value) Query {
	checked := operator(op) or { return q.fail(err.msg()) }
	return q.custom('and', fn [sub, checked, value] (dialect Dialect) !Expr {
		left := operand(dialect, Value(sub))!
		return comparison(dialect, left, checked, value)
	})
}

// where_distinct_from keeps rows whose column differs from a value,
// counting NULL as a value: a NULL column differs from 5, and doesn't
// differ from db.null. A plain <> skips the rows where either side is NULL.
pub fn (q Query) where_distinct_from(column string, value Value) Query {
	return q.distinct_from(column, value, false)
}

// where_not_distinct_from keeps rows whose column equals a value,
// counting NULL as a value: a NULL column equals db.null.
pub fn (q Query) where_not_distinct_from(column string, value Value) Query {
	return q.distinct_from(column, value, true)
}

fn (q &Query) distinct_from(column string, value Value, negated bool) Query {
	return q.custom('and', fn [column, value, negated] (dialect Dialect) !Expr {
		left, bound := compared(dialect, column, [value])!
		right := operand(dialect, bound[0])!
		text := match dialect {
			.postgres {
				if negated {
					'${left} is not distinct from ${right.sql}'
				} else {
					'${left} is distinct from ${right.sql}'
				}
			}
			.sqlite {
				if negated {
					'${left} is ${right.sql}'
				} else {
					'${left} is not ${right.sql}'
				}
			}
			.mysql, .mariadb {
				if negated {
					'${left} <=> ${right.sql}'
				} else {
					'not (${left} <=> ${right.sql})'
				}
			}
		}
		return Expr{
			sql:  text
			args: right.args
		}
	})
}

// where_past keeps rows whose time column is before now. Now is the
// application's clock, which a test may stop; the time is compared in UTC.
pub fn (q Query) where_past(column string) Query {
	return q.compare('and', column, '<', Value(Clock{}))
}

pub fn (q Query) where_now_or_past(column string) Query {
	return q.compare('and', column, '<=', Value(Clock{}))
}

// where_future keeps rows whose time column is after now.
pub fn (q Query) where_future(column string) Query {
	return q.compare('and', column, '>', Value(Clock{}))
}

pub fn (q Query) where_now_or_future(column string) Query {
	return q.compare('and', column, '>=', Value(Clock{}))
}

// where_today keeps rows whose time column is on today's date in UTC.
pub fn (q Query) where_today(column string) Query {
	return q.part_cond(.date, column, '=', Value(Clock{ today: true }))
}

pub fn (q Query) where_before_today(column string) Query {
	return q.part_cond(.date, column, '<', Value(Clock{ today: true }))
}

pub fn (q Query) where_today_or_before(column string) Query {
	return q.part_cond(.date, column, '<=', Value(Clock{ today: true }))
}

pub fn (q Query) where_after_today(column string) Query {
	return q.part_cond(.date, column, '>', Value(Clock{ today: true }))
}

pub fn (q Query) where_today_or_after(column string) Query {
	return q.part_cond(.date, column, '>=', Value(Clock{ today: true }))
}

// where_date compares the date of a time column with a date, given as a
// time or as text such as '2026-12-31':
// q.where_date('created_at', '>=', '2026-01-01').
pub fn (q Query) where_date(column string, op string, value Value) Query {
	return q.part_cond(.date, column, op, if value is time.Time {
		Value(value.ymmdd())
	} else {
		value
	})
}

// where_time compares the time of day of a time column with a time,
// given as a time or as text such as '11:20:45'.
pub fn (q Query) where_time(column string, op string, value Value) Query {
	return q.part_cond(.time, column, op, if value is time.Time {
		Value(value.hhmmss())
	} else {
		value
	})
}

// where_year compares the year of a time column with a number.
pub fn (q Query) where_year(column string, op string, year int) Query {
	return q.part_cond(.year, column, op, Value(year))
}

// where_month compares the month of a time column, from 1 to 12.
pub fn (q Query) where_month(column string, op string, month int) Query {
	return q.part_cond(.month, column, op, Value(month))
}

// where_day compares the day of the month of a time column.
pub fn (q Query) where_day(column string, op string, day int) Query {
	return q.part_cond(.day, column, op, Value(day))
}

enum Part {
	date
	time
	year
	month
	day
}

fn (q &Query) part_cond(part Part, column string, op string, value Value) Query {
	checked := operator(op) or { return q.fail(err.msg()) }
	return q.custom('and', fn [part, column, checked, value] (dialect Dialect) !Expr {
		left := column_sql(dialect, column)!
		right := operand(dialect, value)!
		return Expr{
			sql:  '${part_sql(dialect, part, left)} ${checked} ${right.sql}'
			args: right.args
		}
	})
}

// part_sql writes one part of a time column, as each database reads it.
fn part_sql(dialect Dialect, part Part, column string) string {
	return match dialect {
		.postgres {
			match part {
				.date { '(${column})::date' }
				.time { '(${column})::time' }
				.year { 'extract(year from ${column})::integer' }
				.month { 'extract(month from ${column})::integer' }
				.day { 'extract(day from ${column})::integer' }
			}
		}
		.sqlite {
			match part {
				.date { "strftime('%Y-%m-%d', ${column})" }
				.time { "strftime('%H:%M:%S', ${column})" }
				.year { "cast(strftime('%Y', ${column}) as integer)" }
				.month { "cast(strftime('%m', ${column}) as integer)" }
				.day { "cast(strftime('%d', ${column}) as integer)" }
			}
		}
		.mysql, .mariadb {
			match part {
				.date { 'date(${column})' }
				.time { 'time(${column})' }
				.year { 'year(${column})' }
				.month { 'month(${column})' }
				.day { 'day(${column})' }
			}
		}
	}
}

// where_lower keeps rows whose column equals a value without regard to
// case, comparing lower(column) with lower(value) on every database.
pub fn (q Query) where_lower(column string, value Value) Query {
	return q.custom('and', fn [column, value] (dialect Dialect) !Expr {
		right := operand(dialect, value)!
		return Expr{
			sql:  'lower(${quote(dialect, column)}) = lower(${right.sql})'
			args: right.args
		}
	})
}
