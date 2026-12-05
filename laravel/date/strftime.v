module date

import strings
import time

const weekday_names = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday']
const month_names = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August',
	'September', 'October', 'November', 'December']

// Zoned is an instant with its wall clock in a time zone, for strftime.
pub struct Zoned {
pub:
	wall time.Time // the wall clock's fields
	unix i64
	zone time.Zone
	// zone_name is the zone's IANA name, which %Q prints; none prints the
	// offset.
	zone_name ?string
}

// zoned is an instant in a location.
pub fn zoned(t time.Time, loc &time.Location) Zoned {
	unix := t.unix()
	zone := zone_at(loc, unix)
	return Zoned{
		wall:      time.unix_nanosecond(unix + zone.offset, t.nanosecond)
		unix:      unix
		zone:      zone
		zone_name: if loc.name in ['UTC', 'Etc/UTC'] { none } else { loc.name }
	}
}

// strftime formats an instant with strftime's directives, as the Rust
// port's Jiff does: `strftime(z, '%B %-d, %Y')` is October 5, 2026. Flags
// after the % change padding (`-` none, `_` spaces, `0` zeros) and case
// (`^` upper, `#` swapped), and a width pads to that many characters.
pub fn strftime(z Zoned, format string) !string {
	mut out := strings.new_builder(format.len + 16)
	bytes := format.bytes()
	mut i := 0
	for i < bytes.len {
		c := bytes[i]
		if c != `%` {
			out.write_u8(c)
			i++
			continue
		}
		i++
		mut flag := u8(0)
		for i < bytes.len && bytes[i] in [`-`, `_`, `0`, `^`, `#`] {
			flag = bytes[i]
			i++
		}
		mut width := -1
		for i < bytes.len && bytes[i].is_digit() {
			width = (if width < 0 { 0 } else { width }) * 10 + int(bytes[i] - `0`)
			i++
		}
		mut colons := 0
		for i < bytes.len && bytes[i] == `:` {
			colons++
			i++
		}
		mut dot := false
		if i < bytes.len && bytes[i] == `.` {
			dot = true
			i++
			for i < bytes.len && bytes[i].is_digit() {
				width = (if width < 0 { 0 } else { width }) * 10 + int(bytes[i] - `0`)
				i++
			}
		}
		if i >= bytes.len {
			return error('invalid format string, it ends with a %')
		}
		directive := bytes[i]
		i++
		item := format_directive(z, directive, flag, width, colons, dot)!
		out.write_string(item)
	}
	return out.str()
}

// Field is a directive's text and how it pads by default.
struct Field {
	text    string
	numeric bool
	pad     u8 // the default padding: `0`, ` `, or 0 for none
	width   int
}

fn format_directive(z Zoned, directive u8, flag u8, width int, colons int, dot bool) !string {
	w := z.wall
	if dot && directive != `f` {
		return error('invalid format string, %. must be followed by f')
	}
	if colons > 0 && directive !in [`z`, `Q`] {
		return error('invalid format string, : must be followed by z or Q')
	}
	field := match directive {
		`%` {
			Field{
				text: '%'
			}
		}
		`A` {
			Field{
				text: weekday_names[weekday_of(w)]
			}
		}
		`a` {
			Field{
				text: weekday_names[weekday_of(w)][..3]
			}
		}
		`B` {
			Field{
				text: month_names[w.month - 1]
			}
		}
		`b`, `h` {
			Field{
				text: month_names[w.month - 1][..3]
			}
		}
		`C` {
			Field{
				text:    (w.year / 100).str()
				numeric: true
				pad:     `0`
				width:   2
			}
		}
		`c` {
			Field{
				text: strftime(z, '%Y M%m %d, %a %H:%M:%S')!
			}
		}
		`D` {
			Field{
				text: strftime(z, '%m/%d/%y')!
			}
		}
		`d` {
			num(w.day, `0`, 2)
		}
		`e` {
			num(w.day, ` `, 2)
		}
		`F` {
			Field{
				text: strftime(z, '%Y-%m-%d')!
			}
		}
		`f` {
			Field{
				text: fraction(w.nanosecond, width, dot)
			}
		}
		`N` {
			Field{
				text: fraction(w.nanosecond, if width < 0 { 9 } else { width }, false)
			}
		}
		`G` {
			year, _ := iso_week(w)
			num(year, `0`, 4)
		}
		`g` {
			year, _ := iso_week(w)
			num(year % 100, `0`, 2)
		}
		`H` {
			num(w.hour, `0`, 2)
		}
		`I` {
			num(hour12(w.hour), `0`, 2)
		}
		`j` {
			num(day_of_year(w), `0`, 3)
		}
		`k` {
			num(w.hour, ` `, 2)
		}
		`l` {
			num(hour12(w.hour), ` `, 2)
		}
		`M` {
			num(w.minute, `0`, 2)
		}
		`m` {
			num(w.month, `0`, 2)
		}
		`n` {
			Field{
				text: '\n'
			}
		}
		`P` {
			Field{
				text: if w.hour < 12 { 'am' } else { 'pm' }
			}
		}
		`p` {
			Field{
				text: if w.hour < 12 { 'AM' } else { 'PM' }
			}
		}
		`Q` {
			Field{
				text: z.zone_name or { offset_text(z.zone.offset, if colons > 0 { 1 } else { 0 }) }
			}
		}
		`q` {
			num((w.month - 1) / 3 + 1, `0`, 1)
		}
		`R` {
			Field{
				text: strftime(z, '%H:%M')!
			}
		}
		`r` {
			Field{
				text: strftime(z, '%-I:%M:%S %p')!
			}
		}
		`S` {
			num(w.second, `0`, 2)
		}
		`s` {
			Field{
				text:    z.unix.str()
				numeric: true
			}
		}
		`T`, `X` {
			Field{
				text: strftime(z, '%H:%M:%S')!
			}
		}
		`t` {
			Field{
				text: '\t'
			}
		}
		`U` {
			num((day_of_year(w) + 6 - weekday_of(w)) / 7, `0`, 2)
		}
		`u` {
			wd := weekday_of(w)
			num(if wd == 0 { 7 } else { wd }, `0`, 1)
		}
		`V` {
			_, week := iso_week(w)
			num(week, `0`, 2)
		}
		`W` {
			num((day_of_year(w) + 6 - (weekday_of(w) + 6) % 7) / 7, `0`, 2)
		}
		`w` {
			num(weekday_of(w), `0`, 1)
		}
		`x` {
			Field{
				text: strftime(z, '%Y M%m %d')!
			}
		}
		`Y` {
			num(w.year, `0`, 4)
		}
		`y` {
			num(w.year % 100, `0`, 2)
		}
		`Z` {
			Field{
				text: z.zone.name
			}
		}
		`z` {
			Field{
				text: offset_text(z.zone.offset, colons)
			}
		}
		else {
			return error('unrecognized directive `%${rune(directive)}`')
		}
	}
	return apply_flags(field, flag, if directive in [`f`, `N`] { -1 } else { width })
}

fn num(n int, pad u8, width int) Field {
	return Field{
		text:    if n < 0 { '-' + (-n).str() } else { n.str() }
		numeric: true
		pad:     pad
		width:   width
	}
}

fn apply_flags(field Field, flag u8, width int) string {
	mut text := field.text
	match flag {
		`^` {
			text = text.to_upper()
		}
		`#` {
			mut swapped := []u8{cap: text.len}
			for c in text.bytes() {
				swapped << if c.is_capital() { c + 32 } else if c >= `a` && c <= `z` { c - 32 } else { c }
			}
			text = swapped.bytestr()
		}
		else {}
	}
	mut pad := field.pad
	match flag {
		`-` { pad = 0 }
		`_` { pad = ` ` }
		`0` { pad = `0` }
		else {}
	}
	mut want := if width >= 0 { width } else { field.width }
	if pad == 0 && width < 0 {
		want = 0
	}
	if pad == 0 {
		pad = ` `
	}
	if text.len >= want {
		return text
	}
	if pad == `0` && field.numeric && text.starts_with('-') {
		return '-' + '0'.repeat(want - text.len) + text[1..]
	}
	return pad.ascii_str().repeat(want - text.len) + text
}

// fraction writes the fraction of a second: with a width, that many
// digits; without, its digits without trailing zeros (at least one), or
// for %.f nothing when it's zero.
fn fraction(nanos int, width int, dot bool) string {
	digits := '${nanos:09}'
	if width > 0 {
		text := if width <= 9 { digits[..width] } else { digits + '0'.repeat(width - 9) }
		return if dot { '.' + text } else { text }
	}
	trimmed := digits.trim_right('0')
	if dot {
		return if trimmed == '' { '' } else { '.' + trimmed }
	}
	return if trimmed == '' { '0' } else { trimmed }
}

fn offset_text(offset int, colons int) string {
	sign := if offset < 0 { '-' } else { '+' }
	a := if offset < 0 { -offset } else { offset }
	h, m, s := a / 3600, (a / 60) % 60, a % 60
	return match colons {
		0 {
			if s != 0 { '${sign}${h:02}${m:02}${s:02}' } else { '${sign}${h:02}${m:02}' }
		}
		1 {
			if s != 0 { '${sign}${h:02}:${m:02}:${s:02}' } else { '${sign}${h:02}:${m:02}' }
		}
		2 {
			'${sign}${h:02}:${m:02}:${s:02}'
		}
		else {
			if s != 0 {
				'${sign}${h:02}:${m:02}:${s:02}'
			} else if m != 0 {
				'${sign}${h:02}:${m:02}'
			} else {
				'${sign}${h:02}'
			}
		}
	}
}

fn hour12(hour int) int {
	h := hour % 12
	return if h == 0 { 12 } else { h }
}

fn weekday_of(t time.Time) int {
	return Date{t.year, t.month, t.day}.weekday()
}

fn day_of_year(t time.Time) int {
	return int(Date{t.year, t.month, t.day}.days() - Date{t.year, 1, 1}.days()) + 1
}

// iso_week is the ISO 8601 week-numbering year and week.
fn iso_week(t time.Time) (int, int) {
	d := Date{t.year, t.month, t.day}
	// The week's Thursday decides its year.
	wd := (d.weekday() + 6) % 7 // Monday is 0
	thursday := from_days(d.days() - wd + 3)
	week := int(thursday.days() - Date{thursday.year, 1, 1}.days()) / 7 + 1
	return thursday.year, week
}
