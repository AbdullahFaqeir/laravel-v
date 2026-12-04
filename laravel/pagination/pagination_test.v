module pagination

import json2

struct User {
	id   int
	name string
}

fn page(number int) Page {
	return Page{
		number: number
		size:   15
		path:   'https://example.com/users'
	}
}

fn test_json_shape_matches_laravel() {
	p := new([User{16, 'Taylor'}], 45, page(2))
	assert json2.encode(p) == '{"current_page":2,"data":[{"id":16,"name":"Taylor"}],"first_page_url":"https://example.com/users?page=1","from":16,"last_page":3,"last_page_url":"https://example.com/users?page=3","links":[{"url":"https://example.com/users?page=1","label":"&laquo; Previous","page":1,"active":false},{"url":"https://example.com/users?page=1","label":"1","page":1,"active":false},{"url":"https://example.com/users?page=2","label":"2","page":2,"active":true},{"url":"https://example.com/users?page=3","label":"3","page":3,"active":false},{"url":"https://example.com/users?page=3","label":"Next &raquo;","page":3,"active":false}],"next_page_url":"https://example.com/users?page=3","path":"https://example.com/users","per_page":15,"prev_page_url":"https://example.com/users?page=1","to":16,"total":45}'
	assert p.has_more_pages() && p.items().len == 1
}

fn labels(links []Link) []string {
	return links.map(it.label)
}

fn test_links_leave_gaps_between_distant_pages() {
	many := with_links([]User{}, 300, page(10), 1)
	assert many.last_page == 20
	assert labels(many.links) == ['&laquo; Previous', '1', '2', '...', '9', '10', '11', '...',
		'19', '20', 'Next &raquo;']
	gap := many.links[3]
	assert json2.encode(gap) == '{"url":null,"label":"...","active":false}'
	assert labels(new([]User{}, 300, page(10)).links).len == 15
}

fn test_edges_and_empty_results() {
	first := new([User{1, 'a'}], 16, page(1))
	assert first.prev_page_url == none
	assert first.next_page_url or { '' } == 'https://example.com/users?page=2'
	empty := new([]User{}, 0, page(1))
	assert empty.last_page == 1 && empty.from == none && empty.to == none
	assert !empty.has_more_pages()
	assert json2.encode(empty).contains('"from":null') && json2.encode(empty).contains('"next_page_url":null')
}

fn test_links_keep_the_other_query_parameters() {
	p := Page{
		number: 2
		size:   10
		name:   'p'
		path:   '/posts'
		query:  {
			'sort': 'new est'
			'p':    '2'
		}
	}
	assert p.url(3) == '/posts?sort=new+est&p=3'
}

fn test_simple_paginator_needs_no_total() {
	mut rows := []User{}
	for i in 0 .. 16 {
		rows << User{i, 'u${i}'}
	}
	s := simple(rows, page(1))
	assert s.data.len == 15 && s.has_more_pages()
	assert s.to or { 0 } == 15
	last := simple(rows[..3], page(2))
	assert !last.has_more_pages() && last.from or { 0 } == 16
	encoded := json2.encode(last)
	assert !encoded.contains('"total"') && !encoded.contains('"links"')
	assert encoded.contains('"current_page_url":"https://example.com/users?page=2"')
}
