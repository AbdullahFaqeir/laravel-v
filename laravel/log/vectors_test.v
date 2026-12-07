module log

import compress.gzip
import context
import encoding.hex
import math
import os
import strconv
import time
import x.json2

// The cases are made by tools/slog/cases.py and run through Go's log/slog
// by tools/slog/slogvec.go, which wrote what each handler printed: text
// and JSON handlers, levels, ReplaceAttr functions, attributes of every
// kind, groups and records.

@[heap]
struct Written {
mut:
	items []string
}

fn unhex(s string) string {
	return (hex.decode(s) or { panic(err) }).bytestr()
}

fn read_gz(name string) string {
	raw := os.read_bytes(os.join_path(@DIR, 'testdata', name)) or { panic(err) }
	return (gzip.decompress(raw) or { panic(err) }).bytestr()
}

fn spec_attr(a map[string]json2.Any) Attr {
	k := unhex(a['k'] or { json2.Any('') }.str())
	v := a['v'] or { json2.Any(json2.null) }
	return match a['t'] or { json2.Any('') }.str() {
		's' { string_attr(k, unhex(v.str())) }
		'e' { Attr{k, Error{
			msg: unhex(v.str())
		}} }
		'x' { Attr{k, Bytes{unhex(v.str()).bytes()}} }
		'i' { int_attr(k, strconv.parse_int(v.str(), 10, 64) or { panic(err) }) }
		'u' { uint_attr(k, strconv.parse_uint(v.str(), 10, 64) or { panic(err) }) }
		'f' { float_attr(k, math.f64_from_bits(strconv.parse_uint(v.str(), 16, 64) or { panic(err) })) }
		'b' { bool_attr(k, v.bool()) }
		'd' { duration(k, time.Duration(strconv.parse_int(v.str(), 10, 64) or { panic(err) })) }
		't' { time_attr(k, unix_nanos(strconv.parse_int(v.str(), 10, 64) or { panic(err) })) }
		'n' { Attr{k, Null{}} }
		'g' { group(k, ...v.as_array().map(spec_attr(it.as_map()))) }
		else { panic('kind') }
	}
}

// valid_utf8 puts U+FFFD for each byte that isn't UTF-8, as Go's
// strings.ToUpper does on its way.
fn valid_utf8(s string) string {
	mut out := []u8{}
	mut i := 0
	for i < s.len {
		r, n := decode_rune(s, i)
		if r == 0xfffd && n == 1 {
			out << '\ufffd'.bytes()
		} else {
			out << s[i..i + n].bytes()
		}
		i += n
	}
	return out.bytestr()
}

fn unix_nanos(n i64) time.Time {
	mut secs := n / 1_000_000_000
	mut ns := n % 1_000_000_000
	if ns < 0 {
		ns += 1_000_000_000
		secs--
	}
	return time.unix_nanosecond(secs, int(ns))
}

fn replacer(name string) ?ReplaceAttr {
	return match name {
		'laravel' {
			fn (groups []string, a Attr) Attr {
				if groups.len > 0 {
					return a
				}
				match a.key {
					time_key {
						if a.value is time.Time {
							return time_attr(time_key, utc(a.value))
						}
					}
					level_key {
						if a.value is LevelValue {
							l := a.value.level
							name := if l < level_info {
								'debug'
							} else if l < level_warn {
								'info'
							} else if l < level_error {
								'warning'
							} else {
								'error'
							}
							return string_attr(level_key, name)
						}
					}
					message_key {
						return Attr{'message', a.value}
					}
					else {}
				}
				return a
			}
		}
		'upper' {
			fn (groups []string, a Attr) Attr {
				return Attr{groups.join('>') + ':' + valid_utf8(a.key).to_upper(), a.value}
			}
		}
		'drop' {
			fn (groups []string, a Attr) Attr {
				if a.key == 'drop' || a.key == time_key {
					return Attr{}
				}
				return a
			}
		}
		else {
			none
		}
	}
}

fn test_handlers_write_what_gos_slog_writes() {
	cases := (json2.decode[json2.Any](read_gz('cases.json.gz')) or { panic(err) }).as_array()
	expected := read_gz('expected.txt.gz').split_into_lines()
	assert cases.len == expected.len
	mut failures := 0
	for i, c in cases {
		m := c.as_map()
		mut lines := &Written{}
		level := m['level'] or { json2.Any(json2.null) }
		opts := HandlerOptions{
			level:        if level is json2.Null { none } else { Level(level.int()) }
			replace_attr: replacer((m['replace'] or { json2.Any('') }).str())
		}
		mut h := if (m['json'] or { json2.Any(false) }).bool() {
			Handler(new_json_handler(line_writer(fn [mut lines] (line string) {
				lines.items << line
			}), opts))
		} else {
			Handler(new_text_handler(line_writer(fn [mut lines] (line string) {
				lines.items << line
			}), opts))
		}
		for o in (m['ops'] or { json2.Any([]json2.Any{}) }).as_array() {
			om := o.as_map()
			match (om['op'] or { json2.Any('') }).str() {
				'attrs' {
					h = h.with_attrs((om['attrs'] or { json2.Any([]json2.Any{}) }).as_array().map(spec_attr(it.as_map())))
				}
				'group' {
					h = h.with_group(unhex((om['name'] or { json2.Any('') }).str()))
				}
				else {
					lv := Level((om['level'] or { json2.Any(0) }).int())
					if !h.enabled(context.background(), lv) {
						lines.items << '<disabled>\n'
						continue
					}
					tv := om['time'] or { json2.Any(json2.null) }
					mut t := time.Time{}
					if tv !is json2.Null {
						n := strconv.parse_int(tv.str(), 10, 64) or { panic(err) }
						if n != 0 {
							t = unix_nanos(n)
						}
					}
					mut r := new_record(t, lv, unhex((om['msg'] or { json2.Any('') }).str()))
					r.add_attrs(...(om['attrs'] or { json2.Any([]json2.Any{}) }).as_array().map(spec_attr(it.as_map())))
					h.handle(context.background(), r) or { lines.items << '<error ${err}>\n' }
				}
			}
		}
		got := lines.items.join('').bytes().hex()
		if got != expected[i] {
			failures++
			if failures <= 8 {
				eprintln('case ${i}: ${c.json_str()}')
				eprintln('  got:  ${unhex(got)}')
				eprintln('  want: ${unhex(expected[i])}')
			}
		}
	}
	assert failures == 0, '${failures} of ${cases.len} cases differ'
}
