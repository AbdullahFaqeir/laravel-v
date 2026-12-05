module rule

// The date_format rule takes Go time layouts, as the Go port does. This file
// ports Go 1.27's time.Parse and Time.Format for them, as far as the rule
// needs: a value passes when it parses with a layout and formats back to the
// same text.
//
// Parse matches zone offsets and names against the local time zone. The
// port takes the local zone to be UTC, as it is on servers that run in UTC.

// The layout elements, with Go's values.
const std_need_date = 1 << 8
const std_need_yday = 1 << 9
const std_need_clock = 1 << 10
const std_arg_shift = 16
const std_separator_shift = 28
const std_mask = (1 << std_arg_shift) - 1

const std_long_month = 1 + std_need_date
const std_month = 2 + std_need_date
const std_num_month = 3 + std_need_date
const std_zero_month = 4 + std_need_date
const std_long_week_day = 5 + std_need_date
const std_week_day = 6 + std_need_date
const std_day = 7 + std_need_date
const std_under_day = 8 + std_need_date
const std_zero_day = 9 + std_need_date
const std_under_year_day = 10 + std_need_yday
const std_zero_year_day = 11 + std_need_yday
const std_hour = 12 + std_need_clock
const std_hour12 = 13 + std_need_clock
const std_zero_hour12 = 14 + std_need_clock
const std_minute = 15 + std_need_clock
const std_zero_minute = 16 + std_need_clock
const std_second = 17 + std_need_clock
const std_zero_second = 18 + std_need_clock
const std_long_year = 19 + std_need_date
const std_year = 20 + std_need_date
const std_pm_upper = 21 + std_need_clock
const std_pm_lower = 22 + std_need_clock
const std_tz = 23
const std_iso8601_tz = 24
const std_iso8601_seconds_tz = 25
const std_iso8601_short_tz = 26
const std_iso8601_colon_tz = 27
const std_iso8601_colon_seconds_tz = 28
const std_num_tz = 29
const std_num_seconds_tz = 30
const std_num_short_tz = 31
const std_num_colon_tz = 32
const std_num_colon_seconds_tz = 33
const std_frac_second0 = 34
const std_frac_second9 = 35

const std0x = [std_zero_month, std_zero_day, std_zero_hour12, std_zero_minute, std_zero_second,
	std_year]!

const rfc3339_layout = '2006-01-02T15:04:05Z07:00'
const rfc3339_nano_layout = '2006-01-02T15:04:05.999999999Z07:00'

const long_day_names = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday']
const short_day_names = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat']
const short_month_names = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct',
	'Nov', 'Dec']
const long_month_names = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August',
	'September', 'October', 'November', 'December']

// LayoutTime is a parsed time as Format sees it: the wall clock in its
// zone, the zone's offset in seconds and its name.
struct LayoutTime {
	year   int
	month  int
	day    int
	hour   int
	min    int
	sec    int
	nsec   int
	offset int
	zone   string
}

fn starts_with_lower_case(s string) bool {
	return s.len > 0 && s[0] >= `a` && s[0] <= `z`
}

fn layout_is_digit(s string, i int) bool {
	return i < s.len && s[i] >= `0` && s[i] <= `9`
}

fn std_frac_second(code int, n int, c u8) int {
	if c == `.` {
		return code | ((n & 0xfff) << std_arg_shift)
	}
	return code | ((n & 0xfff) << std_arg_shift) | (1 << std_separator_shift)
}

fn digits_len(std int) int {
	return (std >> std_arg_shift) & 0xfff
}

fn frac_separator(std int) u8 {
	return if (std >> std_separator_shift) == 0 { `.` } else { `,` }
}

// next_std_chunk finds the first layout element and returns the text
// before it, the element and the text after it.
fn next_std_chunk(layout string) (string, int, string) {
	for i := 0; i < layout.len; i++ {
		c := layout[i]
		match c {
			`J` {
				if layout.len >= i + 3 && layout[i..i + 3] == 'Jan' {
					if layout.len >= i + 7 && layout[i..i + 7] == 'January' {
						return layout[..i], std_long_month, layout[i + 7..]
					}
					if !starts_with_lower_case(layout[i + 3..]) {
						return layout[..i], std_month, layout[i + 3..]
					}
				}
			}
			`M` {
				if layout.len >= i + 3 {
					if layout[i..i + 3] == 'Mon' {
						if layout.len >= i + 6 && layout[i..i + 6] == 'Monday' {
							return layout[..i], std_long_week_day, layout[i + 6..]
						}
						if !starts_with_lower_case(layout[i + 3..]) {
							return layout[..i], std_week_day, layout[i + 3..]
						}
					}
					if layout[i..i + 3] == 'MST' {
						return layout[..i], std_tz, layout[i + 3..]
					}
				}
			}
			`0` {
				if layout.len >= i + 2 && layout[i + 1] >= `1` && layout[i + 1] <= `6` {
					return layout[..i], std0x[layout[i + 1] - `1`], layout[i + 2..]
				}
				if layout.len >= i + 3 && layout[i + 1] == `0` && layout[i + 2] == `2` {
					return layout[..i], std_zero_year_day, layout[i + 3..]
				}
			}
			`1` {
				if layout.len >= i + 2 && layout[i + 1] == `5` {
					return layout[..i], std_hour, layout[i + 2..]
				}
				return layout[..i], std_num_month, layout[i + 1..]
			}
			`2` {
				if layout.len >= i + 4 && layout[i..i + 4] == '2006' {
					return layout[..i], std_long_year, layout[i + 4..]
				}
				return layout[..i], std_day, layout[i + 1..]
			}
			`_` {
				if layout.len >= i + 2 && layout[i + 1] == `2` {
					// _2006 is a literal _ and then the year.
					if layout.len >= i + 5 && layout[i + 1..i + 5] == '2006' {
						return layout[..i + 1], std_long_year, layout[i + 5..]
					}
					return layout[..i], std_under_day, layout[i + 2..]
				}
				if layout.len >= i + 3 && layout[i + 1] == `_` && layout[i + 2] == `2` {
					return layout[..i], std_under_year_day, layout[i + 3..]
				}
			}
			`3` {
				return layout[..i], std_hour12, layout[i + 1..]
			}
			`4` {
				return layout[..i], std_minute, layout[i + 1..]
			}
			`5` {
				return layout[..i], std_second, layout[i + 1..]
			}
			`P` {
				if layout.len >= i + 2 && layout[i + 1] == `M` {
					return layout[..i], std_pm_upper, layout[i + 2..]
				}
			}
			`p` {
				if layout.len >= i + 2 && layout[i + 1] == `m` {
					return layout[..i], std_pm_lower, layout[i + 2..]
				}
			}
			`-` {
				if layout.len >= i + 7 && layout[i..i + 7] == '-070000' {
					return layout[..i], std_num_seconds_tz, layout[i + 7..]
				}
				if layout.len >= i + 9 && layout[i..i + 9] == '-07:00:00' {
					return layout[..i], std_num_colon_seconds_tz, layout[i + 9..]
				}
				if layout.len >= i + 5 && layout[i..i + 5] == '-0700' {
					return layout[..i], std_num_tz, layout[i + 5..]
				}
				if layout.len >= i + 6 && layout[i..i + 6] == '-07:00' {
					return layout[..i], std_num_colon_tz, layout[i + 6..]
				}
				if layout.len >= i + 3 && layout[i..i + 3] == '-07' {
					return layout[..i], std_num_short_tz, layout[i + 3..]
				}
			}
			`Z` {
				if layout.len >= i + 7 && layout[i..i + 7] == 'Z070000' {
					return layout[..i], std_iso8601_seconds_tz, layout[i + 7..]
				}
				if layout.len >= i + 9 && layout[i..i + 9] == 'Z07:00:00' {
					return layout[..i], std_iso8601_colon_seconds_tz, layout[i + 9..]
				}
				if layout.len >= i + 5 && layout[i..i + 5] == 'Z0700' {
					return layout[..i], std_iso8601_tz, layout[i + 5..]
				}
				if layout.len >= i + 6 && layout[i..i + 6] == 'Z07:00' {
					return layout[..i], std_iso8601_colon_tz, layout[i + 6..]
				}
				if layout.len >= i + 3 && layout[i..i + 3] == 'Z07' {
					return layout[..i], std_iso8601_short_tz, layout[i + 3..]
				}
			}
			`.`, `,` {
				// Repeated 0s or 9s after . or , are a fractional second.
				if i + 1 < layout.len && (layout[i + 1] == `0` || layout[i + 1] == `9`) {
					ch := layout[i + 1]
					mut j := i + 1
					for j < layout.len && layout[j] == ch {
						j++
					}
					// The digits must end here.
					if !layout_is_digit(layout, j) {
						code := if layout[i + 1] == `9` { std_frac_second9 } else { std_frac_second0 }
						std := std_frac_second(code, j - (i + 1), c)
						return layout[..i], std, layout[j..]
					}
				}
			}
			else {}
		}
	}
	return layout, 0, ''
}

// match_fold reports whether two texts of the same length match, ignoring
// the case of ASCII letters.
fn match_fold(s1 string, s2 string) bool {
	for i in 0 .. s1.len {
		mut c1 := s1[i]
		mut c2 := s2[i]
		if c1 != c2 {
			c1 |= 0x20
			c2 |= 0x20
			if c1 != c2 || c1 < `a` || c1 > `z` {
				return false
			}
		}
	}
	return true
}

fn lookup_name(tab []string, val string) ?(int, string) {
	for i, v in tab {
		if val.len >= v.len && match_fold(val[..v.len], v) {
			return i, val[v.len..]
		}
	}
	return none
}

// append_int writes x with at least width digits, padding with zeros.
fn append_int(mut b []u8, x int, width int) {
	mut u := u64(x)
	if x < 0 {
		b << `-`
		u = u64(-i64(x))
	}
	mut rev := []u8{}
	if u == 0 {
		rev << `0`
	}
	for u > 0 {
		rev << u8(`0` + u % 10)
		u /= 10
	}
	for _ in 0 .. width - rev.len {
		b << `0`
	}
	for i := rev.len - 1; i >= 0; i-- {
		b << rev[i]
	}
}

// go_time_atoi is Go's time.atoi: an optional sign, then digits only.
fn go_time_atoi(s_in string) ?int {
	mut s := s_in
	mut neg := false
	if s.len > 0 && (s[0] == `-` || s[0] == `+`) {
		neg = s[0] == `-`
		s = s[1..]
	}
	q, rem := leading_int(s)?
	if rem.len > 0 {
		return none
	}
	x := int(q)
	return if neg { -x } else { x }
}

// leading_int reads the leading digits of s; it fails on overflow.
fn leading_int(s string) ?(u64, string) {
	mut x := u64(0)
	mut i := 0
	for ; i < s.len; i++ {
		c := s[i]
		if c < `0` || c > `9` {
			break
		}
		if x > (u64(1) << 63) / 10 {
			return none
		}
		x = x * 10 + u64(c - `0`)
		if x > u64(1) << 63 {
			return none
		}
	}
	return x, s[i..]
}

fn append_nano(mut b []u8, nanosec int, std int) {
	trim := std & std_mask == std_frac_second9
	n := digits_len(std)
	if trim && (n == 0 || nanosec == 0) {
		return
	}
	dot := frac_separator(std)
	b << dot
	append_int(mut b, nanosec, 9)
	if n < 9 {
		b.trim(b.len - 9 + n)
	}
	if trim {
		for b.len > 0 && b[b.len - 1] == `0` {
			b.trim(b.len - 1)
		}
		if b.len > 0 && b[b.len - 1] == dot {
			b.trim(b.len - 1)
		}
	}
}

fn is_leap_year(year int) bool {
	return year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
}

fn days_in_month(month int, year int) int {
	if month == 2 {
		return if is_leap_year(year) { 29 } else { 28 }
	}
	return 30 + ((month + (month >> 3)) & 1)
}

// days_before is the number of days in a common year before month m,
// for m in 1..13.
fn days_before(m int) int {
	adj := if m >= 3 { -2 } else { 0 }
	return (214 * m - 211) / 7 + adj
}

// civil_days counts the days from 1970-01-01 to a date.
fn civil_days(year int, month int, day int) i64 {
	y := i64(if month <= 2 { year - 1 } else { year })
	era := (if y >= 0 { y } else { y - 399 }) / 400
	yoe := y - era * 400
	mp := i64((month + 9) % 12)
	doy := (153 * mp + 2) / 5 + i64(day) - 1
	doe := yoe * 365 + yoe / 4 - yoe / 100 + doy
	return era * 146097 + doe - 719468
}

// civil_from_days is the date the given number of days after 1970-01-01.
fn civil_from_days(days i64) (int, int, int) {
	z := days + 719468
	era := (if z >= 0 { z } else { z - 146096 }) / 146097
	doe := z - era * 146097
	yoe := (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
	doy := doe - (365 * yoe + yoe / 4 - yoe / 100)
	mp := (5 * doy + 2) / 153
	day := doy - (153 * mp + 2) / 5 + 1
	month := if mp < 10 { mp + 3 } else { mp - 9 }
	year := yoe + era * 400 + (if month <= 2 { i64(1) } else { i64(0) })
	return int(year), int(month), int(day)
}

// add_seconds moves the wall clock by n seconds.
fn (t LayoutTime) add_seconds(n int) LayoutTime {
	if n == 0 {
		return t
	}
	mut total := civil_days(t.year, t.month, t.day) * 86400 + i64(t.hour * 3600 + t.min * 60 + t.sec) + n
	mut days := total / 86400
	mut rem := total % 86400
	if rem < 0 {
		rem += 86400
		days--
	}
	year, month, day := civil_from_days(days)
	return LayoutTime{
		...t
		year:  year
		month: month
		day:   day
		hour:  int(rem / 3600)
		min:   int(rem % 3600 / 60)
		sec:   int(rem % 60)
	}
}

fn (t LayoutTime) weekday() int {
	d := civil_days(t.year, t.month, t.day)
	w := (4 + d) % 7
	return int(if w < 0 { w + 7 } else { w })
}

fn (t LayoutTime) yday() int {
	mut y := days_before(t.month) + t.day
	if is_leap_year(t.year) && t.month > 2 {
		y++
	}
	return y
}

// format_layout is Go's Time.Format.
fn format_layout(t LayoutTime, layout_in string) string {
	if layout_in == rfc3339_layout || layout_in == rfc3339_nano_layout {
		return format_rfc3339(t, layout_in == rfc3339_nano_layout)
	}
	mut layout := layout_in
	mut b := []u8{}
	for layout != '' {
		prefix, std, suffix := next_std_chunk(layout)
		if prefix != '' {
			b << prefix.bytes()
		}
		if std == 0 {
			break
		}
		layout = suffix
		match std & std_mask {
			std_year {
				y := if t.year < 0 { -t.year } else { t.year }
				append_int(mut b, y % 100, 2)
			}
			std_long_year {
				append_int(mut b, t.year, 4)
			}
			std_month {
				b << short_month_names[t.month - 1].bytes()
			}
			std_long_month {
				b << long_month_names[t.month - 1].bytes()
			}
			std_num_month {
				append_int(mut b, t.month, 0)
			}
			std_zero_month {
				append_int(mut b, t.month, 2)
			}
			std_week_day {
				b << short_day_names[t.weekday()].bytes()
			}
			std_long_week_day {
				b << long_day_names[t.weekday()].bytes()
			}
			std_day {
				append_int(mut b, t.day, 0)
			}
			std_under_day {
				if t.day < 10 {
					b << ` `
				}
				append_int(mut b, t.day, 0)
			}
			std_zero_day {
				append_int(mut b, t.day, 2)
			}
			std_under_year_day {
				yday := t.yday()
				if yday < 100 {
					b << ` `
					if yday < 10 {
						b << ` `
					}
				}
				append_int(mut b, yday, 0)
			}
			std_zero_year_day {
				append_int(mut b, t.yday(), 3)
			}
			std_hour {
				append_int(mut b, t.hour, 2)
			}
			std_hour12, std_zero_hour12 {
				mut hr := t.hour % 12
				if hr == 0 {
					hr = 12
				}
				append_int(mut b, hr, if std & std_mask == std_zero_hour12 { 2 } else { 0 })
			}
			std_minute {
				append_int(mut b, t.min, 0)
			}
			std_zero_minute {
				append_int(mut b, t.min, 2)
			}
			std_second {
				append_int(mut b, t.sec, 0)
			}
			std_zero_second {
				append_int(mut b, t.sec, 2)
			}
			std_pm_upper {
				b << (if t.hour >= 12 { 'PM' } else { 'AM' }).bytes()
			}
			std_pm_lower {
				b << (if t.hour >= 12 { 'pm' } else { 'am' }).bytes()
			}
			std_iso8601_tz, std_iso8601_colon_tz, std_iso8601_seconds_tz, std_iso8601_short_tz,
			std_iso8601_colon_seconds_tz, std_num_tz, std_num_colon_tz, std_num_seconds_tz,
			std_num_short_tz, std_num_colon_seconds_tz {
				format_offset(mut b, t.offset, std)
			}
			std_tz {
				if t.zone != '' {
					b << t.zone.bytes()
				} else {
					// No zone name: Go writes -0700.
					mut zone := t.offset / 60
					if zone < 0 {
						b << `-`
						zone = -zone
					} else {
						b << `+`
					}
					append_int(mut b, zone / 60, 2)
					append_int(mut b, zone % 60, 2)
				}
			}
			std_frac_second0, std_frac_second9 {
				append_nano(mut b, t.nsec, std)
			}
			else {}
		}
	}
	return b.bytestr()
}

fn format_offset(mut b []u8, offset int, std int) {
	if offset == 0 && (std == std_iso8601_tz || std == std_iso8601_colon_tz
		|| std == std_iso8601_seconds_tz || std == std_iso8601_short_tz
		|| std == std_iso8601_colon_seconds_tz) {
		b << `Z`
		return
	}
	mut zone := offset / 60
	mut absoffset := offset
	if zone < 0 {
		b << `-`
		zone = -zone
		absoffset = -absoffset
	} else {
		b << `+`
	}
	append_int(mut b, zone / 60, 2)
	if std == std_iso8601_colon_tz || std == std_num_colon_tz || std == std_iso8601_colon_seconds_tz
		|| std == std_num_colon_seconds_tz {
		b << `:`
	}
	if std != std_num_short_tz && std != std_iso8601_short_tz {
		append_int(mut b, zone % 60, 2)
	}
	if std == std_iso8601_seconds_tz || std == std_num_seconds_tz || std == std_num_colon_seconds_tz
		|| std == std_iso8601_colon_seconds_tz {
		if std == std_num_colon_seconds_tz || std == std_iso8601_colon_seconds_tz {
			b << `:`
		}
		append_int(mut b, absoffset % 60, 2)
	}
}

fn format_rfc3339(t LayoutTime, nanos bool) string {
	mut b := []u8{}
	append_int(mut b, t.year, 4)
	b << `-`
	append_int(mut b, t.month, 2)
	b << `-`
	append_int(mut b, t.day, 2)
	b << `T`
	append_int(mut b, t.hour, 2)
	b << `:`
	append_int(mut b, t.min, 2)
	b << `:`
	append_int(mut b, t.sec, 2)
	if nanos {
		append_nano(mut b, t.nsec, std_frac_second(std_frac_second9, 9, `.`))
	}
	if t.offset == 0 {
		b << `Z`
		return b.bytestr()
	}
	mut zone := t.offset / 60
	if zone < 0 {
		b << `-`
		zone = -zone
	} else {
		b << `+`
	}
	append_int(mut b, zone / 60, 2)
	b << `:`
	append_int(mut b, zone % 60, 2)
	return b.bytestr()
}

fn getnum(s string, fixed_width bool) ?(int, string) {
	if !layout_is_digit(s, 0) {
		return none
	}
	if !layout_is_digit(s, 1) {
		if fixed_width {
			return none
		}
		return int(s[0] - `0`), s[1..]
	}
	return int(s[0] - `0`) * 10 + int(s[1] - `0`), s[2..]
}

fn getnum3(s string, fixed_width bool) ?(int, string) {
	mut n := 0
	mut i := 0
	for i < 3 && layout_is_digit(s, i) {
		n = n * 10 + int(s[i] - `0`)
		i++
	}
	if i == 0 || (fixed_width && i != 3) {
		return none
	}
	return n, s[i..]
}

fn cutspace(s string) string {
	mut t := s
	for t.len > 0 && t[0] == ` ` {
		t = t[1..]
	}
	return t
}

// skip removes prefix from value; a run of spaces matches a run of
// spaces.
fn skip(value_in string, prefix_in string) ?string {
	mut value := value_in
	mut prefix := prefix_in
	for prefix.len > 0 {
		if prefix[0] == ` ` {
			if value.len > 0 && value[0] != ` ` {
				return none
			}
			prefix = cutspace(prefix)
			value = cutspace(value)
			continue
		}
		if value.len == 0 || value[0] != prefix[0] {
			return none
		}
		prefix = prefix[1..]
		value = value[1..]
	}
	return value
}

fn comma_or_period(b u8) bool {
	return b == `.` || b == `,`
}

// parse_nanoseconds reads a separator and digits, ok false on bad text,
// in_range false for a negative value.
fn parse_nanoseconds(value_in string, nbytes_in int) ?(int, bool) {
	if !comma_or_period(value_in[0]) {
		return none
	}
	mut value := value_in
	mut nbytes := nbytes_in
	if nbytes > 10 {
		value = value[..10]
		nbytes = 10
	}
	mut ns := go_time_atoi(value[1..nbytes])?
	if ns < 0 {
		return 0, false
	}
	for _ in 0 .. 10 - nbytes {
		ns *= 10
	}
	return ns, true
}

fn parse_signed_offset(value string) int {
	sign := value[0]
	if sign != `-` && sign != `+` {
		return 0
	}
	x, rem := leading_int(value[1..]) or { return 0 }
	if value[1..] == rem {
		return 0
	}
	if x > 23 {
		return 0
	}
	return value.len - rem.len
}

// parse_time_zone returns the length of the zone name at the start of
// value.
fn parse_time_zone(value string) ?int {
	if value.len < 3 {
		return none
	}
	if value.len >= 4 && (value[..4] == 'ChST' || value[..4] == 'MeST') {
		return 4
	}
	if value[..3] == 'GMT' {
		rest := value[3..]
		if rest.len == 0 {
			return 3
		}
		return 3 + parse_signed_offset(rest)
	}
	if value[0] == `+` || value[0] == `-` {
		n := parse_signed_offset(value)
		return if n > 0 { n } else { none }
	}
	mut upper := 0
	for upper = 0; upper < 6; upper++ {
		if upper >= value.len {
			break
		}
		c := value[upper]
		if c < `A` || c > `Z` {
			break
		}
	}
	match upper {
		5 {
			if value[4] == `T` {
				return 5
			}
		}
		4 {
			if value[3] == `T` || value[..4] == 'WITA' {
				return 4
			}
		}
		3 {
			return 3
		}
		else {}
	}
	return none
}

struct ParsedZone {
	offset int
	rest   string
}

// parse_offset reads a numeric zone offset for one of the offset layouts.
fn parse_offset(value string, std int) ?ParsedZone {
	mut sign, mut hour, mut mins, mut seconds, mut rest := '', '', '', '', ''
	if std == std_iso8601_colon_tz || std == std_num_colon_tz {
		if value.len < 6 || value[3] != `:` {
			return none
		}
		sign, hour, mins, seconds, rest = value[..1], value[1..3], value[4..6], '00', value[6..]
	} else if std == std_num_short_tz || std == std_iso8601_short_tz {
		if value.len < 3 {
			return none
		}
		sign, hour, mins, seconds, rest = value[..1], value[1..3], '00', '00', value[3..]
	} else if std == std_iso8601_colon_seconds_tz || std == std_num_colon_seconds_tz {
		if value.len < 9 || value[3] != `:` || value[6] != `:` {
			return none
		}
		sign, hour, mins, seconds, rest = value[..1], value[1..3], value[4..6], value[7..9], value[9..]
	} else if std == std_iso8601_seconds_tz || std == std_num_seconds_tz {
		if value.len < 7 {
			return none
		}
		sign, hour, mins, seconds, rest = value[..1], value[1..3], value[3..5], value[5..7], value[7..]
	} else {
		if value.len < 5 {
			return none
		}
		sign, hour, mins, seconds, rest = value[..1], value[1..3], value[3..5], '00', value[5..]
	}
	hr, _ := getnum(hour, true)?
	mm, _ := getnum(mins, true)?
	ss, _ := getnum(seconds, true)?
	// Go allows offsets of 24 hours, 60 minutes or 60 seconds.
	if hr > 24 || mm > 60 || ss > 60 {
		return none
	}
	mut offset := (hr * 60 + mm) * 60 + ss
	match sign[0] {
		`+` {}
		`-` {
			offset = -offset
		}
		else {
			return none
		}
	}
	return ParsedZone{offset, rest}
}

// parse_layout is Go's time.Parse with a UTC local zone; it fails where
// Go returns an error.
fn parse_layout(layout_in string, value_in string) ?LayoutTime {
	if layout_in == rfc3339_layout || layout_in == rfc3339_nano_layout {
		if t := parse_rfc3339(value_in) {
			return t
		}
	}
	mut layout := layout_in
	mut value := value_in
	mut am_set := false
	mut pm_set := false
	mut year := 0
	mut month := -1
	mut day := -1
	mut yday := -1
	mut hour := 0
	mut minute := 0
	mut sec := 0
	mut nsec := 0
	mut utc := false
	mut zone_offset := -1
	mut zone_name := ''
	for {
		prefix, std, suffix := next_std_chunk(layout)
		value = skip(value, prefix)?
		if std == 0 {
			if value.len != 0 {
				return none
			}
			break
		}
		layout = suffix
		match std & std_mask {
			std_year {
				if value.len < 2 {
					return none
				}
				year = go_time_atoi(value[..2])?
				value = value[2..]
				year += if year >= 69 { 1900 } else { 2000 }
			}
			std_long_year {
				if value.len < 4 || !layout_is_digit(value, 0) {
					return none
				}
				year = go_time_atoi(value[..4])?
				value = value[4..]
			}
			std_month {
				m, rest := lookup_name(short_month_names, value)?
				month = m + 1
				value = rest
			}
			std_long_month {
				m, rest := lookup_name(long_month_names, value)?
				month = m + 1
				value = rest
			}
			std_num_month, std_zero_month {
				m, rest := getnum(value, std == std_zero_month)?
				if m <= 0 || 12 < m {
					return none
				}
				month = m
				value = rest
			}
			std_week_day {
				_, rest := lookup_name(short_day_names, value)?
				value = rest
			}
			std_long_week_day {
				_, rest := lookup_name(long_day_names, value)?
				value = rest
			}
			std_day, std_under_day, std_zero_day {
				if std == std_under_day && value.len > 0 && value[0] == ` ` {
					value = value[1..]
				}
				d, rest := getnum(value, std == std_zero_day)?
				day = d
				value = rest
			}
			std_under_year_day, std_zero_year_day {
				for _ in 0 .. 2 {
					if std == std_under_year_day && value.len > 0 && value[0] == ` ` {
						value = value[1..]
					}
				}
				d, rest := getnum3(value, std == std_zero_year_day)?
				yday = d
				value = rest
			}
			std_hour {
				h, rest := getnum(value, false)?
				if h < 0 || 24 <= h {
					return none
				}
				hour = h
				value = rest
			}
			std_hour12, std_zero_hour12 {
				h, rest := getnum(value, std == std_zero_hour12)?
				if h < 0 || 12 < h {
					return none
				}
				hour = h
				value = rest
			}
			std_minute, std_zero_minute {
				m, rest := getnum(value, std == std_zero_minute)?
				if m < 0 || 60 <= m {
					return none
				}
				minute = m
				value = rest
			}
			std_second, std_zero_second {
				s, rest := getnum(value, std == std_zero_second)?
				if s < 0 || 60 <= s {
					return none
				}
				sec = s
				value = rest
				// A fractional second the layout doesn't have.
				if value.len >= 2 && comma_or_period(value[0]) && layout_is_digit(value, 1) {
					_, next, _ := next_std_chunk(layout)
					if next & std_mask != std_frac_second0 && next & std_mask != std_frac_second9 {
						mut n := 2
						for n < value.len && layout_is_digit(value, n) {
							n++
						}
						ns, in_range := parse_nanoseconds(value, n)?
						if !in_range {
							return none
						}
						nsec = ns
						value = value[n..]
					}
				}
			}
			std_pm_upper, std_pm_lower {
				if value.len < 2 {
					return none
				}
				p := value[..2]
				value = value[2..]
				pm := if std == std_pm_upper { 'PM' } else { 'pm' }
				am := if std == std_pm_upper { 'AM' } else { 'am' }
				if p == pm {
					pm_set = true
				} else if p == am {
					am_set = true
				} else {
					return none
				}
			}
			std_iso8601_tz, std_iso8601_short_tz, std_iso8601_colon_tz, std_iso8601_seconds_tz,
			std_iso8601_colon_seconds_tz, std_num_tz, std_num_short_tz, std_num_colon_tz,
			std_num_seconds_tz, std_num_colon_seconds_tz {
				iso := std == std_iso8601_tz || std == std_iso8601_short_tz
					|| std == std_iso8601_colon_tz || std == std_iso8601_seconds_tz
					|| std == std_iso8601_colon_seconds_tz
				if iso && value.len >= 1 && value[0] == `Z` {
					value = value[1..]
					utc = true
				} else {
					z := parse_offset(value, std)?
					zone_offset = z.offset
					value = z.rest
				}
			}
			std_tz {
				if value.len >= 3 && value[..3] == 'UTC' {
					utc = true
					value = value[3..]
				} else {
					n := parse_time_zone(value)?
					zone_name = value[..n]
					value = value[n..]
				}
			}
			std_frac_second0 {
				ndigit := 1 + digits_len(std)
				if value.len < ndigit {
					return none
				}
				ns, in_range := parse_nanoseconds(value, ndigit)?
				if !in_range {
					return none
				}
				nsec = ns
				value = value[ndigit..]
			}
			std_frac_second9 {
				if value.len >= 2 && comma_or_period(value[0]) && value[1] >= `0` && value[1] <= `9` {
					mut i := 0
					for i + 1 < value.len && value[i + 1] >= `0` && value[i + 1] <= `9` {
						i++
					}
					ns, in_range := parse_nanoseconds(value, 1 + i)?
					if !in_range {
						return none
					}
					nsec = ns
					value = value[1 + i..]
				}
			}
			else {}
		}
	}
	if pm_set && hour < 12 {
		hour += 12
	} else if am_set && hour == 12 {
		hour = 0
	}
	if yday >= 0 {
		mut d := 0
		mut m := 0
		if is_leap_year(year) {
			if yday == 31 + 29 {
				m = 2
				d = 29
			} else if yday > 31 + 29 {
				yday--
			}
		}
		if yday < 1 || yday > 365 {
			return none
		}
		if m == 0 {
			m = (yday - 1) / 31 + 1
			if days_before(m + 1) < yday {
				m++
			}
			d = yday - days_before(m)
		}
		if month >= 0 && month != m {
			return none
		}
		month = m
		if day >= 0 && day != d {
			return none
		}
		day = d
	} else {
		if month < 0 {
			month = 1
		}
		if day < 0 {
			day = 1
		}
	}
	if day < 1 || day > days_in_month(month, year) {
		return none
	}
	mut t := LayoutTime{
		year:  year
		month: month
		day:   day
		hour:  hour
		min:   minute
		sec:   sec
		nsec:  nsec
		zone:  'UTC'
	}
	if utc {
		return t
	}
	if zone_offset != -1 {
		// The local zone, UTC, has offset 0 and the name UTC.
		if zone_offset == 0 && (zone_name == '' || zone_name == 'UTC') {
			return t
		}
		return LayoutTime{
			...t
			offset: zone_offset
			zone:   zone_name
		}
	}
	if zone_name != '' {
		// UTC knows no zone names but its own, so Go makes a zone of the
		// name, with the offset a GMT name gives or none. Go keeps the
		// instant the text names in UTC, so a GMT offset moves the clock.
		mut offset := 0
		if zone_name.len > 3 && zone_name[..3] == 'GMT' {
			offset = (go_time_atoi(zone_name[3..]) or { 0 }) * 3600
		}
		return LayoutTime{
			...t.add_seconds(offset)
			offset: offset
			zone:   zone_name
		}
	}
	return t
}

// parse_rfc3339 is Go's fast path for the RFC 3339 layouts.
fn parse_rfc3339(s_in string) ?LayoutTime {
	mut s := s_in
	if s.len < 19 {
		return none
	}
	year := parse_bounded(s[0..4], 0, 9999)?
	month := parse_bounded(s[5..7], 1, 12)?
	day := parse_bounded(s[8..10], 1, days_in_month(month, year))?
	hour := parse_bounded(s[11..13], 0, 23)?
	minute := parse_bounded(s[14..16], 0, 59)?
	sec := parse_bounded(s[17..19], 0, 59)?
	if !(s[4] == `-` && s[7] == `-` && s[10] == `T` && s[13] == `:` && s[16] == `:`) {
		return none
	}
	s = s[19..]
	mut nsec := 0
	if s.len >= 2 && s[0] == `.` && layout_is_digit(s, 1) {
		mut n := 2
		for n < s.len && layout_is_digit(s, n) {
			n++
		}
		ns, _ := parse_nanoseconds(s, n) or { 0, true }
		nsec = ns
		s = s[n..]
	}
	t := LayoutTime{
		year:  year
		month: month
		day:   day
		hour:  hour
		min:   minute
		sec:   sec
		nsec:  nsec
		zone:  'UTC'
	}
	if s.len == 1 && s[0] == `Z` {
		return t
	}
	if s.len != 6 {
		return none
	}
	hr := parse_bounded(s[1..3], 0, 23)?
	mm := parse_bounded(s[4..6], 0, 59)?
	if !((s[0] == `-` || s[0] == `+`) && s[3] == `:`) {
		return none
	}
	mut offset := (hr * 60 + mm) * 60
	if s[0] == `-` {
		offset = -offset
	}
	if offset == 0 {
		return t
	}
	return LayoutTime{
		...t
		offset: offset
		zone:   ''
	}
}

fn parse_bounded(s string, lo int, hi int) ?int {
	mut x := 0
	for c in s {
		if c < `0` || c > `9` {
			return none
		}
		x = x * 10 + int(c - `0`)
	}
	if x < lo || hi < x {
		return none
	}
	return x
}
