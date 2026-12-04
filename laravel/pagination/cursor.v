module pagination

import encoding.base64
import json2
import strconv
import time

// CursorValue is a value of a column that a cursor holds.
pub type CursorValue = []u8 | bool | f64 | i64 | string | time.Time | u64

// Cursor marks a place among ordered rows: the values of the ordered
// columns in the row a page starts after, or ends before.
pub struct Cursor {
pub mut:
	// values holds the row's value of each ordered column, by the
	// column's name as the query orders by it.
	values map[string]CursorValue
	// before is true when the page ends before the row, as the previous
	// page's cursor does, and false when it starts after it.
	before bool
}

// is_zero reports whether the cursor marks no place, as the cursor of
// the first page does.
pub fn (c Cursor) is_zero() bool {
	return c.values.len == 0
}

const not_a_cursor = "pagination: the text isn't a cursor"

// parse_cursor reads a cursor from its text, as a paginator writes one
// into a URL. Laravel's own cursors, with or without padding, read too.
pub fn parse_cursor(text string) !Cursor {
	decoded := base64.url_decode_str(text.trim_right('='))
	fields := json_object(decoded) or { return error(not_a_cursor) }
	next := fields['_pointsToNextItems'] or { return error(not_a_cursor) }
	if next !in ['true', 'false'] || fields.len < 2 {
		return error(not_a_cursor)
	}
	mut c := Cursor{
		before: next == 'false'
	}
	for column, field in fields {
		if column != '_pointsToNextItems' {
			c.values[column] = decode_value(field) or { return error(not_a_cursor) }
		}
	}
	return c
}

// json_object splits the text of a JSON object into its members' names
// and the text of their values. A cursor's numbers must be read as text:
// a JSON decoder would round a large id to a float.
fn json_object(text string) ?map[string]string {
	src := text.trim_space()
	if src.len < 2 || src[0] != `{` || src[src.len - 1] != `}` {
		return none
	}
	mut fields := map[string]string{}
	mut i := 1
	for {
		i = skip_space(src, i)
		if i >= src.len {
			return none
		}
		if src[i] == `}` {
			return if i == src.len - 1 && fields.len == 0 { fields } else { none }
		}
		key_end := value_end(src, i)?
		if src[i] != `"` {
			return none
		}
		key := json2.decode[string](src[i..key_end]) or { return none }
		i = skip_space(src, key_end)
		if i >= src.len || src[i] != `:` {
			return none
		}
		i = skip_space(src, i + 1)
		end := value_end(src, i)?
		fields[key] = src[i..end]
		i = skip_space(src, end)
		if i >= src.len {
			return none
		}
		if src[i] == `}` {
			return if i == src.len - 1 { fields } else { none }
		}
		if src[i] != `,` {
			return none
		}
		i++
	}
	return none
}

fn skip_space(src string, from int) int {
	mut i := from
	for i < src.len && src[i] in [` `, `\t`, `\n`, `\r`] {
		i++
	}
	return i
}

// value_end returns where the JSON value that starts at an index ends.
fn value_end(src string, from int) ?int {
	if from >= src.len {
		return none
	}
	if src[from] == `"` {
		mut i := from + 1
		for i < src.len {
			if src[i] == `\\` {
				i += 2
				continue
			}
			if src[i] == `"` {
				return i + 1
			}
			i++
		}
		return none
	}
	if src[from] in [`{`, `[`] {
		mut depth := 0
		mut i := from
		for i < src.len {
			if src[i] == `"` {
				i = value_end(src, i)?
				continue
			}
			if src[i] in [`{`, `[`] {
				depth++
			} else if src[i] in [`}`, `]`] {
				depth--
				if depth == 0 {
					return i + 1
				}
			}
			i++
		}
		return none
	}
	mut i := from
	for i < src.len && src[i] !in [`,`, `}`, `]`, ` `, `\t`, `\n`, `\r`] {
		i++
	}
	return if i > from { ?int(i) } else { none }
}

fn decode_value(field string) ?CursorValue {
	if field == 'true' {
		return CursorValue(true)
	}
	if field == 'false' {
		return CursorValue(false)
	}
	if field.starts_with('"') {
		text := json2.decode[string](field) or { return none }
		return CursorValue(text)
	}
	if field.starts_with('{') {
		tagged := json_object(field)?
		if tagged.len != 1 {
			return none
		}
		if raw := tagged['time'] {
			text := json2.decode[string](raw) or { return none }
			parsed := time.parse_rfc3339(text) or { return none }
			// The fields of a parsed time are its own zone's; a cursor
			// holds the instant, in UTC.
			return CursorValue(time.unix_nanosecond(parsed.unix(), parsed.nanosecond))
		}
		if raw := tagged['bytes'] {
			text := json2.decode[string](raw) or { return none }
			bytes := base64.decode(text)
			if bytes.len == 0 && text != '' {
				return none
			}
			return CursorValue(bytes)
		}
		return none
	}
	if field == '' || !(field[0].is_digit() || field[0] == `-`) {
		return none
	}
	if !field.contains_any('.eE') {
		if n := strconv.parse_int(field, 10, 64) {
			return CursorValue(n)
		}
		if n := strconv.parse_uint(field, 10, 64) {
			return CursorValue(n)
		}
	}
	number := strconv.atof64(field) or { return none }
	return CursorValue(number)
}

// str returns the cursor's text, for a URL: URL-safe base64 of a JSON
// object, as Laravel writes one. The zero cursor's text is ''.
pub fn (c Cursor) str() string {
	if c.is_zero() {
		return ''
	}
	mut fields := map[string]string{}
	for column, value in c.values {
		fields[column] = encode_value(value)
	}
	fields['_pointsToNextItems'] = if c.before { 'false' } else { 'true' }
	mut columns := fields.keys()
	columns.sort()
	mut members := []string{cap: columns.len}
	for column in columns {
		members << json2.encode[string](column) + ':' + fields[column]
	}
	return base64.url_encode_str('{' + members.join(',') + '}')
}

fn encode_value(value CursorValue) string {
	match value {
		bool {
			return if value { 'true' } else { 'false' }
		}
		i64 {
			return value.str()
		}
		u64 {
			return value.str()
		}
		f64 {
			return value.str()
		}
		string {
			return json2.encode[string](value)
		}
		time.Time {
			return '{"time":${json2.encode[string](instant(value))}}'
		}
		[]u8 {
			return '{"bytes":${json2.encode[string](base64.encode(value))}}'
		}
	}
}

// instant writes a time in UTC with every digit of its fraction that
// isn't a trailing zero: 2026-11-04T08:41:00.0000005Z.
fn instant(t time.Time) string {
	utc := t.local_to_utc()
	mut text := '${utc.year:04}-${utc.month:02}-${utc.day:02}T${utc.hour:02}:${utc.minute:02}:${utc.second:02}'
	if utc.nanosecond > 0 {
		text += '.' + '${utc.nanosecond:09}'.trim_right('0')
	}
	return text + 'Z'
}

// CursorPaginator is one page of items read after a cursor, with the
// cursors of the pages before and after. Build one from a query with
// cursor_paginate, or from your own items with new_cursor.
pub struct CursorPaginator[T] {
mut:
	rows  []T
	size  int
	at    Cursor
	back  Cursor
	ahead Cursor
	links Links
}

// new_cursor builds a cursor paginator from one page of items and the
// cursors of the pages before and after it, each of which is the zero
// cursor when there is no such page.
pub fn new_cursor[T](items []T, page Page, previous Cursor, next Cursor) CursorPaginator[T] {
	return CursorPaginator[T]{
		rows:  items
		size:  page.length()
		at:    page.cursor
		back:  previous
		ahead: next
		links: new_links(page, if page.name == '' { 'cursor' } else { page.name })
	}
}

// items returns the items on the page.
pub fn (p CursorPaginator[T]) items() []T {
	return p.rows
}

// per_page returns how many items a page holds.
pub fn (p CursorPaginator[T]) per_page() int {
	return p.size
}

// page_name returns the query parameter that carries the cursor.
pub fn (p CursorPaginator[T]) page_name() string {
	return p.links.name
}

// on_first_page reports whether no page comes before this one.
pub fn (p CursorPaginator[T]) on_first_page() bool {
	return p.back.is_zero()
}

// has_more_pages reports whether another page follows this one.
pub fn (p CursorPaginator[T]) has_more_pages() bool {
	return !p.ahead.is_zero()
}

// previous_cursor returns the cursor of the page before, or the zero
// cursor on the first page.
pub fn (p CursorPaginator[T]) previous_cursor() Cursor {
	return p.back
}

// next_cursor returns the cursor of the page after, or the zero cursor on
// the last page.
pub fn (p CursorPaginator[T]) next_cursor() Cursor {
	return p.ahead
}

// previous_page_url returns the URL of the page before, or '' on the
// first page.
pub fn (p CursorPaginator[T]) previous_page_url() string {
	return p.url(p.back) or { '' }
}

// next_page_url returns the URL of the page after, or '' on the last page.
pub fn (p CursorPaginator[T]) next_page_url() string {
	return p.url(p.ahead) or { '' }
}

fn (p CursorPaginator[T]) url(c Cursor) ?string {
	if c.is_zero() {
		return none
	}
	return p.links.url(c.str())
}

// with_query_string returns the paginator with the request's query
// parameters kept in every page URL.
pub fn (p CursorPaginator[T]) with_query_string() CursorPaginator[T] {
	mut c := p
	c.links = p.links.with(p.links.request)
	return c
}

// appends returns the paginator with these query parameters in every page
// URL. A parameter with an empty value is left out.
pub fn (p CursorPaginator[T]) appends(values map[string][]string) CursorPaginator[T] {
	mut c := p
	c.links = p.links.with(values)
	return c
}

// with_path returns the paginator with page URLs built from another path.
pub fn (p CursorPaginator[T]) with_path(path string) CursorPaginator[T] {
	mut c := p
	c.links.path = path
	return c
}

fn cursor_text(c Cursor) ?string {
	if c.is_zero() {
		return none
	}
	return c.str()
}

// to_json writes the paginator in the shape Laravel applications expect.
pub fn (p CursorPaginator[T]) to_json() string {
	return '{"data":${json2.encode(p.rows)},"path":${json2.encode[string](p.links.path)},"per_page":${p.size},"next_cursor":${nullable(cursor_text(p.ahead))},"next_page_url":${nullable(p.url(p.ahead))},"prev_cursor":${nullable(cursor_text(p.back))},"prev_page_url":${nullable(p.url(p.back))}}'
}

// scroll_metadata names the page's neighbors, by their cursors.
pub fn (p CursorPaginator[T]) scroll_metadata() ScrollMetadata {
	mut metadata := ScrollMetadata{
		page_name:    p.links.name
		current_page: PageRef(1)
	}
	if !p.on_first_page() {
		metadata.current_page = PageRef(p.at.str())
	}
	if !p.back.is_zero() {
		metadata.previous_page = PageRef(p.back.str())
	}
	if !p.ahead.is_zero() {
		metadata.next_page = PageRef(p.ahead.str())
	}
	return metadata
}

// transform_cursor returns a cursor paginator with each item replaced by
// what a function returns for it, and the same cursors.
pub fn transform_cursor[T, U](p CursorPaginator[T], change fn (item T) U) CursorPaginator[U] {
	return CursorPaginator[U]{
		rows:  p.rows.map(change(it))
		size:  p.size
		at:    p.at
		back:  p.back
		ahead: p.ahead
		links: p.links
	}
}
