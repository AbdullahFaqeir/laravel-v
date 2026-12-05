module mimetype

// The CSV parser of mimetype's internal/csv package, which only counts
// the fields of a line.
struct CsvParser {
	comma   u8
	comment u8
mut:
	s []u8
}

fn (mut r CsvParser) read_line() ([]u8, bool) {
	ln := read_slice(mut r.s, `\n`)
	n := ln.len
	if n > 0 && ln[n - 1] == `\r` {
		return ln[..n - 1], false
	}
	if n >= 2 && ln[n - 2] == `\r` && ln[n - 1] == `\n` {
		return ln[..n - 2], true
	}
	return ln, false
}

// count_fields reads one CSV line, and returns how many fields it holds
// and whether the input has more.
fn (mut r CsvParser) count_fields() (int, bool) {
	mut finished := false
	mut ln := []u8{}
	mut cut_short := false
	for {
		ln, cut_short = r.read_line()
		if finished {
			return 0, false
		}
		finished = r.s.len == 0 && ln.len == 0
		if ln.len == length_nl(ln) {
			ln = []u8{}
			continue
		}
		if ln.len > 0 && ln[0] == r.comment {
			ln = []u8{}
			continue
		}
		break
	}
	mut fields := 0
	parse: for {
		if ln.len == 0 || ln[0] != `"` {
			fields++
			i := index_byte(ln, r.comma)
			if i >= 0 {
				advance(mut ln, i + 1)
				continue parse
			}
			break parse
		} else {
			advance(mut ln, 1)
			for {
				i := index_byte(ln, `"`)
				if i >= 0 {
					advance(mut ln, i + 1)
					rn := peek(ln)
					if rn == `"` {
						advance(mut ln, 1)
					} else if rn == r.comma {
						advance(mut ln, 1)
						fields++
						continue parse
					} else if length_nl(ln) == ln.len {
						fields++
						break parse
					}
				} else if ln.len > 0 || cut_short {
					ln, cut_short = r.read_line()
				} else {
					fields++
					break parse
				}
			}
		}
	}
	return fields, fields != 0
}

fn length_nl(b []u8) int {
	if b.len > 0 && b[b.len - 1] == `\n` {
		return 1
	}
	return 0
}
