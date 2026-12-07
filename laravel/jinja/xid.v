module jinja

const xid_chunk = 64

// is_xid_start reports whether r may start an identifier (Unicode's
// XID_Start), as unicode-ident's is_xid_start.
fn is_xid_start(r rune) bool {
	if r < 0x80 {
		return (r >= `a` && r <= `z`) || (r >= `A` && r <= `Z`)
	}
	return xid_lookup(xid_trie_start, r)
}

// is_xid_continue reports whether r may continue an identifier (Unicode's
// XID_Continue), as unicode-ident's is_xid_continue.
fn is_xid_continue(r rune) bool {
	if r < 0x80 {
		return (r >= `a` && r <= `z`) || (r >= `A` && r <= `Z`) || (r >= `0` && r <= `9`) || r == `_`
	}
	return xid_lookup(xid_trie_continue, r)
}

fn xid_lookup(trie []u8, r rune) bool {
	cp := int(u32(r))
	at := cp / 8 / xid_chunk
	chunk := if at < trie.len { int(trie[at]) } else { 0 }
	offset := chunk * xid_chunk / 2 + cp / 8 % xid_chunk
	return (xid_leaf[offset] >> u8(cp % 8)) & 1 != 0
}

// lex_identifier_unicode is the length in bytes of the identifier at the
// start of s under MiniJinja's unicode feature: XID_Start then
// XID_Continue, and _ anywhere.
fn lex_identifier_unicode(s string) int {
	mut n := 0
	mut idx := 0
	for n < s.len {
		r, size := decode_rune(s, n)
		ok := if r == `_` {
			true
		} else if idx == 0 {
			is_xid_start(r)
		} else {
			is_xid_continue(r)
		}
		if !ok {
			break
		}
		n += size
		idx++
	}
	return n
}

// fold_case is s with Unicode's full case folding, as unicase's.
fn fold_case(s string) []rune {
	mut out := []rune{cap: s.len}
	for r in s.runes() {
		if folded := case_folds[r] {
			out << folded
		} else {
			out << r
		}
	}
	return out
}

// compare_folded compares two strings with case ignored, as unicase's
// UniCase: ASCII by its lower case, and the rest by full case folding.
fn compare_folded(a string, b string) int {
	x := fold_case(a)
	y := fold_case(b)
	for i in 0 .. if x.len < y.len { x.len } else { y.len } {
		if x[i] != y[i] {
			return if x[i] < y[i] { -1 } else { 1 }
		}
	}
	return if x.len < y.len {
		-1
	} else if x.len > y.len {
		1
	} else {
		0
	}
}
