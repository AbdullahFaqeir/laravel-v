// Module unicode classifies characters and changes their case as the
// unicode package of Go 1.27 does (Unicode 17), whose tables tables.v
// holds, so the framework reads text the way the Go port does.
module unicode

struct CaseRange {
	lo    u32
	hi    u32
	upper int
	lower int
	title int
}

const upper_lower = 0x10FFFF + 1

fn in_ranges(r rune, ranges []u32) bool {
	c := u32(r)
	mut lo := 0
	mut hi := ranges.len / 2
	for lo < hi {
		m := (lo + hi) / 2
		if c < ranges[2 * m] {
			hi = m
		} else if c > ranges[2 * m + 1] {
			lo = m + 1
		} else {
			return true
		}
	}
	return false
}

// is_letter reports whether r is a letter, Unicode category L.
pub fn is_letter(r rune) bool {
	if r < 0x80 {
		return (r >= `a` && r <= `z`) || (r >= `A` && r <= `Z`)
	}
	return in_ranges(r, letter_ranges[..])
}

// is_mark reports whether r is a mark, Unicode category M.
pub fn is_mark(r rune) bool {
	return in_ranges(r, mark_ranges[..])
}

// is_number reports whether r is a number, Unicode category N.
pub fn is_number(r rune) bool {
	return in_ranges(r, number_ranges[..])
}

// is_digit reports whether r is a decimal digit, Unicode category Nd.
pub fn is_digit(r rune) bool {
	if r < 0x80 {
		return r >= `0` && r <= `9`
	}
	return in_ranges(r, digit_ranges[..])
}

// is_upper reports whether r is an upper case letter.
pub fn is_upper(r rune) bool {
	if r < 0x80 {
		return r >= `A` && r <= `Z`
	}
	return in_ranges(r, upper_ranges[..])
}

// is_lower reports whether r is a lower case letter.
pub fn is_lower(r rune) bool {
	if r < 0x80 {
		return r >= `a` && r <= `z`
	}
	return in_ranges(r, lower_ranges[..])
}

// is_title reports whether r is a title case letter.
pub fn is_title(r rune) bool {
	return in_ranges(r, title_ranges[..])
}

// is_punct reports whether r is punctuation, Unicode category P.
pub fn is_punct(r rune) bool {
	return in_ranges(r, punct_ranges[..])
}

// is_symbol reports whether r is a symbol, Unicode category S.
pub fn is_symbol(r rune) bool {
	return in_ranges(r, symbol_ranges[..])
}

// is_separator reports whether r is a separator, Unicode category Z.
pub fn is_separator(r rune) bool {
	return in_ranges(r, separator_ranges[..])
}

// is_graphic reports whether r is graphic: a letter, mark, number,
// punctuation, symbol or space.
pub fn is_graphic(r rune) bool {
	return in_ranges(r, graphic_ranges[..])
}

// is_print reports whether r is printable, as Go's unicode.IsPrint has it.
pub fn is_print(r rune) bool {
	return in_ranges(r, print_ranges[..])
}

// is_control reports whether r is a control character. As in Go, only
// those up to U+00FF count.
pub fn is_control(r rune) bool {
	return in_ranges(r, control_ranges[..])
}

fn to_case(which int, r rune) rune {
	if r < 0 || r > 0x10FFFF {
		return r
	}
	c := u32(r)
	mut lo := 0
	mut hi := case_ranges.len
	for lo < hi {
		m := (lo + hi) / 2
		cr := case_ranges[m]
		if cr.lo <= c && c <= cr.hi {
			delta := match which {
				0 { cr.upper }
				1 { cr.lower }
				else { cr.title }
			}
			if delta > 0x10FFFF {
				// In a range of alternating letters, upper case ones sit
				// at even offsets and lower case ones at odd offsets.
				return rune(cr.lo + (((c - cr.lo) & ~u32(1)) | u32(which & 1)))
			}
			return rune(int(c) + delta)
		}
		if c < cr.lo {
			hi = m
		} else {
			lo = m + 1
		}
	}
	return r
}

// to_upper maps r to upper case, as Go's unicode.ToUpper does.
pub fn to_upper(r rune) rune {
	if r < 0x80 {
		if r >= `a` && r <= `z` {
			return r - 32
		}
		return r
	}
	return to_case(0, r)
}

// to_lower maps r to lower case, as Go's unicode.ToLower does.
pub fn to_lower(r rune) rune {
	if r < 0x80 {
		if r >= `A` && r <= `Z` {
			return r + 32
		}
		return r
	}
	return to_case(1, r)
}
