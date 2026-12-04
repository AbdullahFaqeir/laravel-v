module pagination

// These are the Go port's pagination tests, written again in V.
import encoding.base64
import json2
import time

struct User {
	id   int
	name string
}

fn page(number int, size int, url string) Page {
	return Page{
		number: number
		size:   size
		url:    url
	}
}

fn test_a_paginator_encodes_in_laravels_shape() {
	users := new([User{16, 'Taylor'}], 45, page(2, 15, 'https://example.com/users?sort=name'))
	assert json2.encode(users) == '{"current_page":2,"data":[{"id":16,"name":"Taylor"}],"first_page_url":"https://example.com/users?page=1","from":16,"last_page":3,"last_page_url":"https://example.com/users?page=3","links":[{"url":"https://example.com/users?page=1","label":"&laquo; Previous","page":1,"active":false},{"url":"https://example.com/users?page=1","label":"1","page":1,"active":false},{"url":"https://example.com/users?page=2","label":"2","page":2,"active":true},{"url":"https://example.com/users?page=3","label":"3","page":3,"active":false},{"url":"https://example.com/users?page=3","label":"Next &raquo;","page":3,"active":false}],"next_page_url":"https://example.com/users?page=3","path":"https://example.com/users","per_page":15,"prev_page_url":"https://example.com/users?page=1","to":16,"total":45}'
}

fn test_an_empty_page_has_no_range_and_no_neighbors() {
	got := json2.encode(new([]string{}, 0, Page{
		size: 15
	}))
	assert got == '{"current_page":1,"data":[],"first_page_url":"/?page=1","from":null,"last_page":1,"last_page_url":"/?page=1","links":[{"url":null,"label":"&laquo; Previous","page":null,"active":false},{"url":"/?page=1","label":"1","page":1,"active":true},{"url":null,"label":"Next &raquo;","page":null,"active":false}],"next_page_url":null,"path":"/","per_page":15,"prev_page_url":null,"to":null,"total":0}'
}

// labels returns the labels of the page links, without previous and next.
fn labels(links []Link) string {
	return links[1..links.len - 1].map(it.label).join(' ')
}

fn test_links_show_a_window_around_the_current_page() {
	items := []int{len: 10}
	windows := {
		'1,3':  '1 2 3 4 5 6 7 8 9 10 ... 19 20'
		'10,3': '1 2 ... 7 8 9 10 11 12 13 ... 19 20'
		'10,1': '1 2 ... 9 10 11 ... 19 20'
		'17,3': '1 2 ... 11 12 13 14 15 16 17 18 19 20'
	}
	for key, want in windows {
		current := key.all_before(',').int()
		side := key.all_after(',').int()
		p := new(items, 200, Page{
			number: current
			size:   10
		}).on_each_side(side)
		assert labels(p.links()) == want, 'page ${current}, ${side} on each side'
	}

	// Views display the labels as text, which JSON writes as Laravel does.
	links := new(items, 200, Page{
		number: 10
		size:   10
	}).links()
	assert links[0].label == '« Previous' && links[links.len - 1].label == 'Next »'
	assert json2.encode(links[3]) == '{"url":null,"label":"...","active":false}'
	assert json2.encode(links[0]) == '{"url":"/?page=9","label":"&laquo; Previous","page":9,"active":false}'
}

fn test_page_urls_keep_the_query_string_or_appended_values() {
	p := page(1, 15, 'https://example.com/users?search=tay+lor&page=1&sort=name')
	users := new(['Taylor'], 30, p)

	assert users.next_page_url() == 'https://example.com/users?page=2'
	assert users.with_query_string().next_page_url() == 'https://example.com/users?search=tay+lor&sort=name&page=2'
	// The links keep the request's order, which isn't alphabetical.
	searched := new(['Taylor'], 30, page(1, 15, 'https://example.com/posts?q=digest&category=digest&sort=newest&q=more'))
	assert searched.with_query_string().appends({
		'view': ['grid']
	}).next_page_url() == 'https://example.com/posts?q=digest&q=more&category=digest&sort=newest&view=grid&page=2'
	appended := users.appends({
		'view': ['grid']
		'page': ['9']
	}).appends({
		'view': ['list']
	})
	assert appended.next_page_url() == 'https://example.com/users?view=list&page=2'
	// A filter the request didn't send, read as '', stays out of the URLs,
	// as a null does in Laravel's appends.
	filtered := users.appends({
		'search': ['tay']
		'tag':    ['go']
	}).appends({
		'search': ['']
		'tag':    ['go']
		'sort':   ['']
	})
	assert filtered.next_page_url() == 'https://example.com/users?tag=go&page=2'
	assert users.with_path('/admin/users?team=1').url(3) == '/admin/users?team=1&page=3'
	assert users.next_page_url() == 'https://example.com/users?page=2', 'the options changed the original paginator'

	named := new(['Taylor'], 30, Page{
		name: 'users'
		size: 15
	})
	assert named.next_page_url() == '/?users=2'
}

fn test_pages_stay_within_range() {
	assert Page{
		number: 0
		size:   15
	}.offset() == 0
	assert Page{
		number: -4
		size:   0
	}.offset() == 0
	assert Page{
		number: 3
		size:   15
	}.offset() == 30
	// The largest page of the largest size is past any table's end, and
	// still a number a database takes.
	assert Page{
		number: max_int
		size:   max_int
	}.offset() == i64(max_int - 1) * i64(max_int)
	assert new([]int{}, 10, Page{
		number: 0
		size:   0
	}).current_page() == 1
}

fn test_a_simple_paginator_knows_only_whether_more_follow() {
	more := simple([4, 5, 6], Page{
		number: 2
		size:   2
	})
	assert more.items() == [4, 5] && more.has_more_pages()
	assert json2.encode(more) == '{"current_page":2,"current_page_url":"/?page=2","data":[4,5],"first_page_url":"/?page=1","from":3,"next_page_url":"/?page=3","path":"/","per_page":2,"prev_page_url":"/?page=1","to":4}'

	last := simple([7, 8], Page{
		number: 3
		size:   2
	})
	assert !last.has_more_pages() && last.next_page_url() == ''
}

fn test_a_cursor_keeps_the_type_of_each_value() {
	// 2026-11-04 02:41:00.0000005 at six hours behind UTC.
	at := time.unix_nanosecond(1793781660, 500)
	cursor := Cursor{
		values: {
			'created_at': CursorValue(at)
			'id':         CursorValue(i64(42))
			'slug':       CursorValue('a/b c')
			'score':      CursorValue(2.5)
			'pinned':     CursorValue(true)
			'key':        CursorValue([u8(0xff), 0])
		}
		before: true
	}

	text := cursor.str()
	assert !text.contains_any('+/='), '${text} isn\'t URL-safe base64 without padding'
	// V's times carry no zone, so a cursor holds the instant in UTC,
	// where the Go port keeps the zone the time was given in.
	assert base64.url_decode_str(text) == '{"_pointsToNextItems":false,"created_at":{"time":"2026-11-04T08:41:00.0000005Z"},"id":42,"key":{"bytes":"/wA="},"pinned":true,"score":2.5,"slug":"a/b c"}'

	parsed := parse_cursor(text)!
	assert parsed.before
	assert parsed.values.len == 6
	created := parsed.values['created_at'] or { CursorValue(false) }
	if created is time.Time {
		assert created.unix() == at.unix() && created.nanosecond == 500
	} else {
		assert false, 'created_at parsed as ${created}'
	}
	assert parsed.values['id'] or { CursorValue(false) } == CursorValue(i64(42))
	assert parsed.values['slug'] or { CursorValue(false) } == CursorValue('a/b c')
	assert parsed.values['score'] or { CursorValue(false) } == CursorValue(2.5)
	assert parsed.values['pinned'] or { CursorValue(false) } == CursorValue(true)
	assert parsed.values['key'] or { CursorValue(false) } == CursorValue([u8(0xff), 0])

	// A time written with a zone, as the Go port writes one, reads as the
	// same instant.
	zoned := parse_cursor(base64.url_encode_str('{"created_at":{"time":"2026-11-04T02:41:00.0000005-06:00"},"_pointsToNextItems":true}'))!
	there := zoned.values['created_at'] or { CursorValue(false) }
	if there is time.Time {
		assert there.unix() == at.unix() && there.nanosecond == 500 && there.hour == 8
	} else {
		assert false
	}
	// An id larger than a float holds exactly keeps every digit.
	large := parse_cursor(base64.url_encode_str('{"id":9007199254740993,"_pointsToNextItems":true}'))!
	assert large.values['id'] or { CursorValue(false) } == CursorValue(i64(9007199254740993))
}

fn test_a_cursor_reads_laravels_padded_or_unpadded_base64() {
	for text in ['eyJpZCI6MTUsIl9wb2ludHNUb05leHRJdGVtcyI6dHJ1ZX0',
		'eyJpZCI6MTUsIl9wb2ludHNUb05leHRJdGVtcyI6dHJ1ZX0='] {
		cursor := parse_cursor(text)!
		assert !cursor.before && cursor.values.len == 1
		assert cursor.values['id'] or { CursorValue(false) } == CursorValue(i64(15))
	}
}

fn test_text_that_isnt_a_cursor_is_an_error() {
	for text in [
		'',
		'not a cursor!',
		base64.url_encode_str('[]'),
		base64.url_encode_str('{"id":1}'),
		base64.url_encode_str('{"_pointsToNextItems":true}'),
		base64.url_encode_str('{"id":1,"_pointsToNextItems":"yes"}'),
		base64.url_encode_str('{"id":null,"_pointsToNextItems":true}'),
		base64.url_encode_str('{"id":[1],"_pointsToNextItems":true}'),
		base64.url_encode_str('{"at":{"time":"yesterday"},"_pointsToNextItems":true}'),
		base64.url_encode_str('{"at":{"date":"2026-11-10"},"_pointsToNextItems":true}'),
	] {
		if cursor := parse_cursor(text) {
			assert false, '"${text}" parsed as ${cursor}'
		} else {
			assert err.msg() == "pagination: the text isn't a cursor"
		}
	}
}

fn test_a_cursor_paginator_links_by_cursor() {
	previous := Cursor{
		values: {
			'id': CursorValue(i64(16))
		}
		before: true
	}
	next := Cursor{
		values: {
			'id': CursorValue(i64(30))
		}
	}
	posts := new_cursor([16, 30], page(0, 2, 'https://example.com/posts?cursor=abc'),
		previous, next)
	assert json2.encode(posts) == '{"data":[16,30],"path":"https://example.com/posts","per_page":2,"next_cursor":"${next.str()}","next_page_url":"https://example.com/posts?cursor=${next.str()}","prev_cursor":"${previous.str()}","prev_page_url":"https://example.com/posts?cursor=${previous.str()}"}'

	first := new_cursor([1], Page{
		size: 2
	}, Cursor{}, Cursor{})
	assert json2.encode(first) == '{"data":[1],"path":"/","per_page":2,"next_cursor":null,"next_page_url":null,"prev_cursor":null,"prev_page_url":null}'
	assert first.on_first_page() && !first.has_more_pages()
}

fn same_ref(got ?PageRef, want ?PageRef) bool {
	if g := got {
		if w := want {
			return g == w
		}
		return false
	}
	return want == none
}

fn same_metadata(got ScrollMetadata, want ScrollMetadata) bool {
	return got.page_name == want.page_name && got.current_page == want.current_page
		&& same_ref(got.previous_page, want.previous_page)
		&& same_ref(got.next_page, want.next_page)
}

fn test_scroll_metadata_names_the_neighboring_pages() {
	items := [1]
	cursor := Cursor{
		values: {
			'id': CursorValue(i64(3))
		}
	}
	previous := Cursor{
		values: {
			'id': CursorValue(i64(4))
		}
		before: true
	}
	assert same_metadata(new(items, 30, Page{
		size: 10
	}).scroll_metadata(), ScrollMetadata{
		page_name:    'page'
		current_page: PageRef(1)
		next_page:    PageRef(2)
	}), 'first page'
	assert same_metadata(new(items, 30, Page{
		number: 7
		size:   10
		name:   'users'
	}).scroll_metadata(), ScrollMetadata{
		page_name:     'users'
		previous_page: PageRef(3)
		current_page:  PageRef(7)
	}), 'past the last page'
	assert same_metadata(simple([1, 2], Page{
		number: 2
		size:   1
	}).scroll_metadata(), ScrollMetadata{
		page_name:     'page'
		previous_page: PageRef(1)
		current_page:  PageRef(2)
		next_page:     PageRef(3)
	}), 'simple'
	assert same_metadata(new_cursor(items, Page{
		size: 1
	}, Cursor{}, cursor).scroll_metadata(), ScrollMetadata{
		page_name:    'cursor'
		current_page: PageRef(1)
		next_page:    PageRef(cursor.str())
	}), 'first cursor page'
	assert same_metadata(new_cursor(items, Page{
		size:   1
		cursor: cursor
	}, previous, Cursor{}).scroll_metadata(), ScrollMetadata{
		page_name:     'cursor'
		previous_page: PageRef(previous.str())
		current_page:  PageRef(cursor.str())
	}), 'later cursor page'
}

fn test_transform_keeps_the_pages() {
	posts := transform(new([1, 2], 5, Page{
		number: 2
		size:   2
	}), fn (id int) string {
		return 'post ${id}'
	})
	assert posts.items() == ['post 1', 'post 2'] && posts.current_page() == 2
		&& posts.last_page() == 3
}
