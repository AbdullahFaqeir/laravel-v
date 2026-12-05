module mimetype

// The JSON parser of mimetype's internal/json package: it checks that
// input is JSON, or the start of JSON, without building values, and
// looks for keys that some JSON formats have.

const query_none = 'json'
const query_geo = 'geo'
const query_har = 'har'
const query_gltf = 'gltf'
const query_cdx = 'cdx'
const json_max_recursion = 4096

const tok_invalid = 0
const tok_null = 1 << 1
const tok_true = 1 << 2
const tok_false = 1 << 3
const tok_number = 1 << 4
const tok_string = 1 << 5
const tok_array = 1 << 6
const tok_object = 1 << 7

// JsonQuery is a path of keys inside JSON, and the values one of which it
// must hold, or any value when there is none.
struct JsonQuery {
	search_path [][]u8
	search_vals [][]u8
}

fn json_queries(kind string) []JsonQuery {
	return match kind {
		query_geo {
			[
				JsonQuery{
					search_path: [bs('type')]
					search_vals: [bs('"Feature"'), bs('"FeatureCollection"'), bs('"Point"'),
						bs('"LineString"'), bs('"Polygon"'), bs('"MultiPoint"'),
						bs('"MultiLineString"'), bs('"MultiPolygon"'),
						bs('"GeometryCollection"')]
				},
			]
		}
		query_har {
			[
				JsonQuery{
					search_path: [bs('log'), bs('version')]
				},
				JsonQuery{
					search_path: [bs('log'), bs('creator')]
				},
				JsonQuery{
					search_path: [bs('log'), bs('entries')]
				},
			]
		}
		query_gltf {
			[
				JsonQuery{
					search_path: [bs('asset'), bs('version')]
					search_vals: [bs('"1.0"'), bs('"2.0"')]
				},
			]
		}
		query_cdx {
			[
				JsonQuery{
					search_path: [bs('bomFormat')]
					search_vals: [bs('"CycloneDX"')]
				},
			]
		}
		else {
			[]JsonQuery{}
		}
	}
}

fn bs(s string) []u8 {
	return s.bytes()
}

// JsonState is the state of one parse: how many bytes it inspected, the
// keys of the object it is in, the first token, and whether a query
// matched.
struct JsonState {
mut:
	ib              int
	max_recursion   int = json_max_recursion
	curr_path       [][]u8
	first_token     int
	query_satisfied bool
}

struct JsonResult {
	parsed          int
	inspected       int
	first_token     int
	query_satisfied bool
}

fn path_eq(path1 [][]u8, path2 [][]u8) bool {
	if path1.len != path2.len {
		return false
	}
	for i in 0 .. path1.len {
		if !eq_bytes(path1[i], path2[i]) {
			return false
		}
	}
	return true
}

// json_parse parses raw as JSON, with the queries of a kind.
fn json_parse(kind string, raw []u8) JsonResult {
	mut p := JsonState{
		first_token: tok_invalid
	}
	qs := json_queries(kind)
	got := p.consume_any(raw, qs, 0)
	return JsonResult{
		parsed:          got
		inspected:       p.ib
		first_token:     p.first_token
		query_satisfied: p.query_satisfied
	}
}

fn (mut p JsonState) consume_space(given []u8) int {
	mut b := unsafe { given }
	mut n := 0
	for b.len > 0 && json_is_space(b[0]) {
		b = b[1..]
		n++
		p.ib++
	}
	return n
}

fn (mut p JsonState) consume_const(b []u8, cnst string) int {
	for i, c in cnst {
		if b.len > i && b[i] == c {
			p.ib++
		} else {
			return 0
		}
	}
	return cnst.len
}

fn (mut p JsonState) consume_string(b []u8) int {
	mut n := 0
	for b.len - n > 0 {
		c := b[n]
		n++
		p.ib++
		match c {
			`\\` {
				if b.len - n == 0 {
					return 0
				}
				match b[n] {
					`"`, `\\`, `/`, `b`, `f`, `n`, `r`, `t` {
						n++
						p.ib++
						continue
					}
					`u` {
						n++
						p.ib++
						for j := 0; j < 4 && b.len - n > 0; j++ {
							if !is_xdigit(b[n]) {
								return 0
							}
							n++
							p.ib++
						}
						continue
					}
					else {
						return 0
					}
				}
			}
			`"` {
				return n
			}
			else {
				continue
			}
		}
	}
	return 0
}

fn (mut p JsonState) consume_number(given []u8) int {
	mut b := unsafe { given }
	mut got := false
	mut i := 0
	if b.len == 0 {
		return 0
	}
	if b[0] == `-` {
		b = b[1..]
		i++
		p.ib++
	}
	for b.len > 0 {
		if !is_digit(b[0]) {
			break
		}
		got = true
		b = b[1..]
		i++
		p.ib++
	}
	if b.len == 0 {
		return if got { i } else { 0 }
	}
	if b[0] == `.` {
		b = b[1..]
		i++
		p.ib++
	}
	for b.len > 0 {
		if !is_digit(b[0]) {
			break
		}
		got = true
		b = b[1..]
		i++
		p.ib++
	}
	if b.len == 0 {
		return if got { i } else { 0 }
	}
	if got && (b[0] == `e` || b[0] == `E`) {
		b = b[1..]
		i++
		p.ib++
		got = false
		if b.len == 0 {
			return 0
		}
		if b[0] == `+` || b[0] == `-` {
			b = b[1..]
			i++
			p.ib++
		}
		for b.len > 0 {
			if !is_digit(b[0]) {
				break
			}
			got = true
			b = b[1..]
			i++
			p.ib++
		}
	}
	return if got { i } else { 0 }
}

fn (mut p JsonState) consume_array(b []u8, qs []JsonQuery, lvl int) int {
	p.append_path([u8(`[`)], qs)
	if b.len == 0 {
		return 0
	}
	mut n := 0
	for n < b.len {
		n += p.consume_space(b[n..])
		if b.len - n == 0 {
			return 0
		}
		if b[n] == `]` {
			p.ib++
			p.pop_last_path(qs)
			return n + 1
		}
		inner := p.consume_any(b[n..], qs, lvl)
		if inner == 0 {
			return 0
		}
		n += inner
		if b.len - n == 0 {
			return 0
		}
		match b[n] {
			`,` {
				n++
				p.ib++
				continue
			}
			`]` {
				p.ib++
				return n + 1
			}
			else {
				return 0
			}
		}
	}
	return 0
}

fn query_path_match(qs []JsonQuery, path [][]u8) int {
	for i, q in qs {
		if path_eq(q.search_path, path) {
			return i
		}
	}
	return -1
}

fn (mut p JsonState) append_path(path []u8, qs []JsonQuery) {
	if qs.len != 0 {
		p.curr_path << path
	}
}

fn (mut p JsonState) pop_last_path(qs []JsonQuery) {
	if qs.len != 0 {
		p.curr_path = p.curr_path[..p.curr_path.len - 1]
	}
}

fn (mut p JsonState) consume_object(b []u8, qs []JsonQuery, lvl int) int {
	mut n := 0
	for n < b.len {
		n += p.consume_space(b[n..])
		if b.len - n == 0 {
			return 0
		}
		if b[n] == `}` {
			p.ib++
			return n + 1
		}
		if b[n] != `"` {
			return 0
		}
		n++
		p.ib++
		mut query_matched := -1
		key_len := p.consume_string(b[n..])
		if key_len == 0 {
			return 0
		}
		p.append_path(b[n..n + key_len - 1], qs)
		if !p.query_satisfied {
			query_matched = query_path_match(qs, p.curr_path)
		}
		n += key_len
		n += p.consume_space(b[n..])
		if b.len - n == 0 {
			return 0
		}
		if b[n] != `:` {
			return 0
		}
		n++
		p.ib++
		n += p.consume_space(b[n..])
		if b.len - n == 0 {
			return 0
		}
		val_len := p.consume_any(b[n..], qs, lvl)
		if val_len == 0 {
			return 0
		}
		if query_matched != -1 {
			q := qs[query_matched]
			if q.search_vals.len == 0 {
				p.query_satisfied = true
			}
			for val in q.search_vals {
				if eq_bytes(val, trim_space(b[n..n + val_len])) {
					p.query_satisfied = true
				}
			}
		}
		n += val_len
		if b.len - n == 0 {
			return 0
		}
		match b[n] {
			`,` {
				p.pop_last_path(qs)
				n++
				p.ib++
				continue
			}
			`}` {
				p.pop_last_path(qs)
				p.ib++
				return n + 1
			}
			else {
				return 0
			}
		}
	}
	return 0
}

fn (mut p JsonState) consume_any(b []u8, qs []JsonQuery, lvl int) int {
	if p.max_recursion != 0 && lvl > p.max_recursion {
		return 0
	}
	if qs.len == 0 {
		p.query_satisfied = true
	}
	mut n := p.consume_space(b)
	if b.len - n == 0 {
		return 0
	}
	mut t := 0
	mut rv := 0
	match b[n] {
		`"` {
			n++
			p.ib++
			rv = p.consume_string(b[n..])
			t = tok_string
		}
		`[` {
			n++
			p.ib++
			rv = p.consume_array(b[n..], qs, lvl + 1)
			t = tok_array
		}
		`{` {
			n++
			p.ib++
			rv = p.consume_object(b[n..], qs, lvl + 1)
			t = tok_object
		}
		`t` {
			rv = p.consume_const(b[n..], 'true')
			t = tok_true
		}
		`f` {
			rv = p.consume_const(b[n..], 'false')
			t = tok_false
		}
		`n` {
			rv = p.consume_const(b[n..], 'null')
			t = tok_null
		}
		else {
			rv = p.consume_number(b[n..])
			t = tok_number
		}
	}
	if lvl == 0 {
		p.first_token = t
	}
	if rv <= 0 {
		return n
	}
	n += rv
	n += p.consume_space(b[n..])
	return n
}

fn json_is_space(c u8) bool {
	return c == ` ` || c == `\t` || c == `\r` || c == `\n`
}

fn is_digit(c u8) bool {
	return c >= `0` && c <= `9`
}

fn is_xdigit(c u8) bool {
	return is_digit(c) || (c >= `a` && c <= `f`) || (c >= `A` && c <= `F`)
}
