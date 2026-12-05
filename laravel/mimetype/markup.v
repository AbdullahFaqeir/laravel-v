module mimetype

// The HTML and XML helpers of mimetype's internal/markup package.

struct Attribute {
	name     []u8
	val      []u8
	has_more bool
}

// get_an_attribute reads the first attribute of a tag that s is inside,
// and its value.
fn get_an_attribute(mut s []u8) Attribute {
	for byte_is_ws(peek(s)) || peek(s) == `/` {
		advance(mut s, 1)
	}
	if peek(s) == `>` {
		return Attribute{}
	}
	orig := s
	mut end := 0
	for {
		bap := pop(mut s)
		if bap == 0 {
			return Attribute{}
		}
		if bap == `=` && end > 0 {
			val, has_more := get_a_value(mut s)
			return Attribute{orig[..end], val, has_more}
		} else if byte_is_ws(bap) {
			for byte_is_ws(peek(s)) {
				advance(mut s, 1)
			}
			if peek(s) != `=` {
				return Attribute{orig[..end], []u8{}, true}
			}
			advance(mut s, 1)
			for byte_is_ws(peek(s)) {
				advance(mut s, 1)
			}
			val, has_more := get_a_value(mut s)
			return Attribute{orig[..end], val, has_more}
		} else if bap == `/` || bap == `>` {
			return Attribute{orig[..end], []u8{}, false}
		} else {
			end++
		}
	}
	return Attribute{}
}

fn get_a_value(mut s []u8) ([]u8, bool) {
	for byte_is_ws(peek(s)) {
		advance(mut s, 1)
	}
	orig := s
	mut end := 0
	mut bap := pop(mut s)
	if bap == 0 {
		return []u8{}, false
	}
	end++
	if bap == `"` || bap == `'` {
		val := pop_until(mut s, [bap])
		if pop(mut s) != bap {
			return []u8{}, false
		}
		return val, peek(s) != 0 && peek(s) != `>`
	}
	if bap == `>` {
		return []u8{}, false
	}
	for {
		bap = pop(mut s)
		if bap == 0 {
			return []u8{}, false
		}
		if byte_is_ws(bap) {
			return orig[..end], true
		} else if bap == `>` {
			return orig[..end], false
		} else {
			end++
		}
	}
	return []u8{}, false
}

// skip_a_comment moves s past an HTML comment that it starts with.
fn skip_a_comment(mut s []u8) bool {
	if has_prefix(s, '<!--'.bytes()) {
		// The starting and ending -- can be the same, so this looks from
		// after <!.
		i := index(s[2..], '-->'.bytes())
		if i != -1 {
			advance(mut s, i + 2 + 3)
			return true
		}
	}
	return false
}
