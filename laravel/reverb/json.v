module reverb

import laravel.jinja

// JSON as the Pusher protocol carries it: values kept as the text they
// were sent as, so a payload reaches subscribers byte for byte. A missing
// value is the empty string, where the Go port's is a nil jsontext.Value.

// quote returns s as a JSON string.
fn quote(s string) string {
	return jinja.marshal(jinja.from_str(s)) or { '""' }
}

// is_valid reports whether text is one JSON value. Repeated member names
// are allowed, as other Reverb servers allow them.
fn is_valid(text string) bool {
	jinja.from_json(text) or { return false }
	return true
}

// is_object reports whether text starts a JSON object.
fn is_object(text string) bool {
	trimmed := text.trim_left(' \t\r\n')
	return trimmed.len > 0 && trimmed[0] == `{`
}

// members returns the members of the JSON object text, each value's text
// as it was written, keeping the last of repeated names. It's none when
// text isn't one JSON object.
fn members(text string) ?map[string]string {
	if !is_object(text) || !is_valid(text) {
		return none
	}
	mut out := map[string]string{}
	mut s := JsonScanner{
		s: text
	}
	s.space()
	s.i++ // {
	s.space()
	if s.eat(`}`) {
		return out
	}
	for {
		s.space()
		key_start := s.i
		s.skip_value()
		key := string_value(text[key_start..s.i]) or { return none }
		s.space()
		s.eat(`:`)
		s.space()
		value_start := s.i
		s.skip_value()
		out[key] = text[value_start..s.i]
		s.space()
		if s.eat(`,`) {
			continue
		}
		break
	}
	return out
}

// elements returns the elements of the JSON array text, each as written.
// It's none when text isn't one JSON array.
fn elements(text string) ?[]string {
	trimmed := text.trim_space()
	if trimmed.len == 0 || trimmed[0] != `[` || !is_valid(trimmed) {
		return none
	}
	mut out := []string{}
	mut s := JsonScanner{
		s: trimmed
	}
	s.i++
	s.space()
	if s.eat(`]`) {
		return out
	}
	for {
		s.space()
		begin := s.i
		s.skip_value()
		out << trimmed[begin..s.i]
		s.space()
		if s.eat(`,`) {
			continue
		}
		break
	}
	return out
}

// string_value returns the string that v, a JSON value, holds. It's none
// when v is missing or isn't a string.
fn string_value(v string) ?string {
	if v.len < 2 || v[0] != `"` {
		return none
	}
	if !v.contains('\\') {
		return v[1..v.len - 1]
	}
	value := jinja.from_json(v) or { return none }
	return value.as_str()
}

// Optional is a value that may be missing or null: present tells whether
// it holds a string, and ok whether it's missing, null or a string.
struct Optional {
	value   string
	present bool
	ok      bool
}

// optional_string returns the string that v holds and whether it holds
// one. A missing or null v holds none; any other value that isn't a
// string isn't ok.
fn optional_string(v string) Optional {
	if v == '' || v[0] == `n` {
		return Optional{
			ok: true
		}
	}
	s := string_value(v) or { return Optional{} }
	return Optional{
		value:   s
		present: true
		ok:      true
	}
}

// decoded returns the JSON that the string v holds, when it holds JSON, or
// else v. It returns '' for a missing or null value.
fn decoded(v string) string {
	if v == '' || v[0] == `n` {
		return ''
	}
	if v[0] == `"` {
		s := string_value(v) or { '' }
		inner := s.trim_space()
		if inner != '' && is_valid(inner) {
			if inner[0] == `n` {
				return ''
			}
			return inner
		}
	}
	return v
}

// JsonScanner skips over JSON that has been checked already.
struct JsonScanner {
	s string
mut:
	i int
}

fn (mut s JsonScanner) space() {
	for s.i < s.s.len && s.s[s.i] in [` `, `\t`, `\n`, `\r`] {
		s.i++
	}
}

fn (mut s JsonScanner) eat(c u8) bool {
	if s.i < s.s.len && s.s[s.i] == c {
		s.i++
		return true
	}
	return false
}

fn (mut s JsonScanner) skip_value() {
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
