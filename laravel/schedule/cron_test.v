module schedule

import time

fn at(text string) time.Time {
	return time.parse(text + ':00') or { panic(err) }
}

// The Go port's cron_test.go.
fn test_expressions_match_their_minutes() {
	for expression, cases in {
		'*/15 * * * *':       {
			'2026-10-05 13:45': true
			'2026-10-05 13:46': false
		}
		'5-20/5 * * * *':     {
			'2026-10-05 13:20': true
			'2026-10-05 13:25': false
		}
		'10/20 * * * *':      {
			'2026-10-05 13:50': true
			'2026-10-05 13:00': false
		}
		'0 8-17 * * MON-FRI': {
			'2026-10-09 17:00': true
			'2026-10-10 12:00': false
		}
		'0 0 * JAN,jul *':    {
			'2026-07-01 00:00': true
		}
		'0 0 * * 7':          {
			'2026-10-04 00:00': true
		}
		'0 0 * * 0':          {
			'2026-10-04 00:00': true
		}
		'0 0 1 * MON':        {
			'2026-10-05 00:00': true
			'2026-10-01 00:00': true
			'2026-10-06 00:00': false
		}
		'0 0 * * MON':        {
			'2026-10-01 00:00': false
		}
		'0 15 L * *':         {
			'2026-02-28 15:00': true
			'2028-02-28 15:00': false
			'2028-02-29 15:00': true
		}
		'0 15 1,L * *':       {
			'2026-03-01 15:00': true
		}
	} {
		e := parse_expression(expression)!
		for text, want in cases {
			assert e.matches(at(text)) == want, '${expression} matched ${text}: want ${want}'
		}
	}
}

fn test_expressions_find_their_next_minute() {
	for row in [
		['* * * * *', '2026-10-05 13:45', '2026-10-05 13:46'],
		['30 2 * * *', '2026-10-05 13:45', '2026-10-06 02:30'],
		['0 0 1 1 *', '2026-10-05 13:45', '2027-01-01 00:00'],
		['0 15 L * *', '2026-02-10 00:00', '2026-02-28 15:00'],
		['0 0 29 2 *', '2026-03-01 00:00', '2028-02-29 00:00'],
		['0 0 29 2 *', '2024-02-29 00:00', '2028-02-29 00:00'],
	] {
		e := parse_expression(row[0])!
		got, ok := e.next(at(row[1]))
		assert ok && got.unix() == at(row[2]).unix(), '${row[0]} after ${row[1]}: ${got}, want ${row[2]}'
	}
	february30 := parse_expression('0 0 30 2 *')!
	got, ok := february30.next(at('2026-01-01 00:00'))
	assert !ok, 'February 30 ran next at ${got}'
}

fn test_expressions_that_arent_valid() {
	for expression in ['* * * *', '60 * * * *', '* 24 * * *', '* * 0 * *', '* * * 13 *', '* * * * 8',
		'*/0 * * * *', '20-10 * * * *', '* * * FOO *'] {
		if _ := parse_expression(expression) {
			assert false, '"${expression}" parsed'
		}
	}
}
