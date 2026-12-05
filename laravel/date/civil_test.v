module date

import json2

fn test_date_arithmetic_follows_the_calendar() {
	jan31 := Date{2024, 1, 31}
	assert jan31.add_days(1).str() == '2024-02-01'
	assert jan31.add_days(-31).str() == '2023-12-31'
	assert jan31.add_months(1).str() == '2024-02-29'
	assert jan31.add_months(13).str() == '2025-02-28'
	assert Date{2024, 2, 29}.add_years(1).str() == '2025-02-28'
	assert jan31.add_months(-2).str() == '2023-11-30'
	assert jan31.days_until(Date{2024, 3, 1}) == 30
	assert jan31.days_until(Date{2024, 1, 1}) == -30
	assert jan31.before(jan31.add_days(1)) && !jan31.before(jan31) && jan31.add_days(1).after(jan31)
	// January 31, 2024 is a Wednesday.
	assert jan31.weekday() == 3
	assert Date{1970, 1, 1}.days() == 0
	assert from_days(-1).str() == '1969-12-31'
	assert Date{1, 1, 1}.add_days(-1).str() == '0000-12-31'
}

struct Invoice {
	due_on  Date
	paid_on ?Date
}

fn test_dates_are_text_and_json() {
	got := json2.decode[Invoice]('{"due_on": "2026-11-20", "paid_on": null}')!
	assert got.due_on == Date{2026, 11, 20}
	assert got.paid_on == none
	assert json2.encode(got) == '{"due_on":"2026-11-20"}'
	for bad in ['2026-02-30', '11/20/2026', '2026-11-20T00:00:00Z', '2026-1-20', '+026-01-20'] {
		if d := parse(bad) {
			assert false, '${bad} parsed as ${d}'
		}
	}
	assert parse('2024-02-29')!.str() == '2024-02-29'
	assert parse('0000-01-01')!.str() == '0000-01-01'
	assert Date{}.is_zero()
	assert of(Date{2026, 3, 4}.utc()) == Date{2026, 3, 4}
}
