module idna

// The Bidi Rule of RFC 5893, as golang.org/x/text/secure/bidirule checks
// it, with the bidi classes of golang.org/x/text/unicode/bidi.

const bidi_l = 0
const bidi_r = 1
const bidi_en = 2
const bidi_es = 3
const bidi_et = 4
const bidi_an = 5
const bidi_cs = 6
const bidi_on = 10
const bidi_bn = 11
const bidi_nsm = 12
const bidi_al = 13

fn bidi_class(r rune) int {
	return int(lookup_range(bidi_classes[..], r))
}

// direction_is_rtl reports whether s holds a right-to-left character, as
// bidirule.DirectionString does.
fn direction_is_rtl(s string) bool {
	mut i := 0
	for i < s.len {
		r, size := decode_rune(s, i)
		if r == 0xFFFD && size == 1 {
			i++
			continue
		}
		c := bidi_class(r)
		if c == bidi_r || c == bidi_al || c == bidi_an {
			return true
		}
		i += size
	}
	return false
}

const rule_initial = 0
const rule_ltr = 1
const rule_ltr_final = 2
const rule_rtl = 3
const rule_rtl_final = 4
const rule_invalid = 5

fn bit(c int) u16 {
	return u16((u32(1) << u32(c)) & 0xFFFF)
}

struct Transition {
	next int
	mask u16
}

fn transitions(state int) [2]Transition {
	neutral := bit(bidi_es) | bit(bidi_cs) | bit(bidi_et) | bit(bidi_on) | bit(bidi_bn)
	return match state {
		rule_initial {
			[Transition{rule_ltr_final, bit(bidi_l)},
				Transition{rule_rtl_final, bit(bidi_r) | bit(bidi_al)}]!
		}
		rule_rtl {
			[Transition{rule_rtl_final, bit(bidi_r) | bit(bidi_al) | bit(bidi_en) | bit(bidi_an)},
				Transition{rule_rtl, neutral | bit(bidi_nsm)}]!
		}
		rule_rtl_final {
			[
				Transition{rule_rtl_final, bit(bidi_r) | bit(bidi_al) | bit(bidi_en) | bit(bidi_an) | bit(bidi_nsm)},
				Transition{rule_rtl, neutral},
			]!
		}
		rule_ltr {
			[Transition{rule_ltr_final, bit(bidi_l) | bit(bidi_en)},
				Transition{rule_ltr, neutral | bit(bidi_nsm)}]!
		}
		rule_ltr_final {
			[Transition{rule_ltr_final, bit(bidi_l) | bit(bidi_en) | bit(bidi_nsm)},
				Transition{rule_ltr, neutral}]!
		}
		else {
			[Transition{rule_invalid, 0}, Transition{rule_invalid, 0}]!
		}
	}
}

// valid_bidi reports whether s keeps the Bidi Rule, as
// bidirule.ValidString does.
fn valid_bidi(s string) bool {
	exclusive_rtl := bit(bidi_en) | bit(bidi_an)
	is_rtl := bit(bidi_r) | bit(bidi_al) | bit(bidi_an)
	mut state := rule_initial
	mut seen := u16(0)
	mut n := 0
	for n < s.len {
		r, size := decode_rune(s, n)
		if r == 0xFFFD && size == 1 && s[n] >= 0x80 {
			return false
		}
		c := bit(bidi_class(r))
		seen |= c
		if seen & exclusive_rtl == exclusive_rtl {
			return false
		}
		tr := transitions(state)
		if tr[0].mask & c != 0 {
			state = tr[0].next
		} else if tr[1].mask & c != 0 {
			state = tr[1].next
		} else {
			state = rule_invalid
			if seen & is_rtl != 0 {
				return false
			}
		}
		n += size
	}
	return state == rule_ltr_final || state == rule_rtl_final || state == rule_initial
}
