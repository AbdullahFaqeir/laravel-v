module broadcast

import laravel.jinja

// quote writes s as a JSON string.
fn quote(s string) string {
	return jinja.marshal(jinja.from_str(s)) or { '""' }
}

// RawMember is one member of a JSON object, with its value's JSON text as
// it was written.
struct RawMember {
	key   string
	value string
}

// object_members returns the members of the JSON object text, in order,
// each value's text as written, so a payload decodes and encodes again to
// the same bytes. It fails when text isn't one JSON object.
fn object_members(text string) ![]RawMember {
	jinja.from_json(text) or { return error('it isn\'t JSON: ${err.msg()}') }
	mut s := Scanner{
		s: text
	}
	s.space()
	if !s.eat(`{`) {
		return error("it isn't a JSON object")
	}
	mut members := []RawMember{}
	s.space()
	if s.eat(`}`) {
		return members
	}
	for {
		s.space()
		key_start := s.i
		s.skip_value()
		key := jinja.from_json(text[key_start..s.i])!.as_str() or { '' }
		s.space()
		s.eat(`:`)
		s.space()
		value_start := s.i
		s.skip_value()
		members << RawMember{
			key:   key
			value: text[value_start..s.i]
		}
		s.space()
		if s.eat(`,`) {
			continue
		}
		s.eat(`}`)
		break
	}
	s.space()
	if s.i != text.len {
		return error("it isn't one JSON object")
	}
	return members
}

// Scanner skips over JSON that jinja.from_json has checked already.
struct Scanner {
	s string
mut:
	i int
}

fn (mut s Scanner) space() {
	for s.i < s.s.len && s.s[s.i] in [` `, `\t`, `\n`, `\r`] {
		s.i++
	}
}

fn (mut s Scanner) eat(c u8) bool {
	if s.i < s.s.len && s.s[s.i] == c {
		s.i++
		return true
	}
	return false
}

fn (mut s Scanner) skip_value() {
	if s.i >= s.s.len {
		return
	}
	c := s.s[s.i]
	if c == `"` {
		s.i++
		for s.i < s.s.len {
			if s.s[s.i] == `\\` {
				s.i += 2
				continue
			}
			if s.s[s.i] == `"` {
				s.i++
				return
			}
			s.i++
		}
		return
	}
	if c == `{` || c == `[` {
		mut depth := 0
		for s.i < s.s.len {
			b := s.s[s.i]
			if b == `"` {
				s.skip_value()
				continue
			}
			if b == `{` || b == `[` {
				depth++
			} else if b == `}` || b == `]` {
				depth--
				if depth == 0 {
					s.i++
					return
				}
			}
			s.i++
		}
		return
	}
	for s.i < s.s.len && s.s[s.i] !in [`,`, `}`, `]`, ` `, `\t`, `\n`, `\r`] {
		s.i++
	}
}
