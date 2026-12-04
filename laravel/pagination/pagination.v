// Module pagination splits a query's rows into pages, with the totals and
// the URLs a page needs to link to its neighbors. A paginator encodes to
// the JSON shape Laravel applications expect: return it with web.json.
module pagination

import json2
import net.urllib

// Page says which page to read. In a handler, r.page(15) builds one from
// the request; a command or a test builds its own.
pub struct Page {
pub mut:
	// number is the page to read, counting from 1. A number below 1 is
	// page 1.
	number int
	// size is how many items a page holds. A size below 1 is 1.
	size int
	// cursor marks where a cursor page starts. The zero cursor reads the
	// first page. Pages by number ignore it.
	cursor Cursor
	// name is the query parameter the page's links carry: `page` for a
	// page by number and `cursor` for a cursor page, unless you name one.
	name string
	// url is the URL the links are built from, which is the request's.
	// Its query parameters are kept only when you ask for them, with
	// with_query_string. Without a URL, links start at /.
	url string
}

// current returns the page number, at least 1.
fn (p Page) current() int {
	return if p.number < 1 { 1 } else { p.number }
}

// length returns the page size, at least 1.
fn (p Page) length() int {
	return if p.size < 1 { 1 } else { p.size }
}

// offset returns how many items come before the page, for a query written
// by hand: `... limit ? offset ?`, page.size, page.offset().
pub fn (p Page) offset() i64 {
	return i64(p.current() - 1) * i64(p.length())
}

// Links builds the URLs of a paginator's pages: its query parameter, set
// to a page number or a cursor, added to a path.
struct Links {
mut:
	name string
	path string
	// query holds the other parameters every link keeps, and keys their
	// order.
	query map[string][]string
	keys  []string
	// request holds the parameters of the request's own query string,
	// which with_query_string keeps, and request_keys their order.
	request      map[string][]string
	request_keys []string
}

fn new_links(page Page, name string) Links {
	mut l := Links{
		name: name
		path: '/'
	}
	if page.url == '' {
		return l
	}
	without_fragment := page.url.all_before('#')
	l.path = without_fragment.all_before('?')
	if !without_fragment.contains('?') {
		return l
	}
	for pair in without_fragment.all_after_first('?').split('&') {
		if pair == '' {
			continue
		}
		key := urllib.query_unescape(pair.all_before('=')) or { continue }
		value := urllib.query_unescape(if pair.contains('=') { pair.all_after_first('=') } else { '' }) or {
			continue
		}
		l.request[key] << value
		if key !in l.request_keys {
			l.request_keys << key
		}
	}
	return l
}

// url returns the URL whose page parameter holds a value.
fn (l Links) url(value string) string {
	mut pairs := []string{}
	for key in l.keys {
		for v in l.query[key] {
			pairs << urllib.query_escape(key) + '=' + urllib.query_escape(v)
		}
	}
	pairs << urllib.query_escape(l.name) + '=' + urllib.query_escape(value)
	return l.path + if l.path.contains('?') { '&' } else { '?' } + pairs.join('&')
}

// with returns the links with more query parameters. An empty value
// removes its parameter, and the page's own parameter is left alone.
fn (l Links) with(values map[string][]string) Links {
	mut out := Links{
		name:         l.name
		path:         l.path
		query:        l.query.clone()
		keys:         l.keys.clone()
		request:      l.request
		request_keys: l.request_keys
	}
	for key, value in values {
		if key == l.name {
			continue
		}
		kept := value.filter(it != '')
		if kept.len == 0 {
			out.query.delete(key)
		} else {
			out.query[key] = kept
		}
	}
	mut keys := out.keys.filter(it in out.query)
	mut added := []string{}
	for key, _ in out.query {
		if key !in keys {
			added << key
		}
	}
	// New parameters keep the order the request sent them in, then the
	// alphabet's.
	request_keys := l.request_keys
	added.sort_with_compare(fn [request_keys] (a &string, b &string) int {
		at := request_keys.index(*a)
		bt := request_keys.index(*b)
		if at >= 0 && bt >= 0 {
			return at - bt
		}
		if at >= 0 || bt >= 0 {
			return bt - at
		}
		return compare_strings(a, b)
	})
	keys << added
	out.keys = keys
	return out
}

// Pages is the place of a page among the pages by number.
struct Pages {
mut:
	current int
	size    int
	links   Links
}

fn new_pages(page Page) Pages {
	return Pages{
		current: page.current()
		size:    page.length()
		links:   new_links(page, if page.name == '' { 'page' } else { page.name })
	}
}

fn (p Pages) url(page int) string {
	return p.links.url(if page < 1 { '1' } else { page.str() })
}

// range_of returns the positions of the page's first and last items
// among all of them, or none for an empty page.
fn (p Pages) range_of(count int) (?int, ?int) {
	if count == 0 {
		return none, none
	}
	first := (p.current - 1) * p.size + 1
	return first, first + count - 1
}

fn (p Pages) previous_url() ?string {
	if p.current > 1 {
		return p.url(p.current - 1)
	}
	return none
}

fn (p Pages) next_url(has_more bool) ?string {
	if has_more {
		return p.url(p.current + 1)
	}
	return none
}

fn (p Pages) scroll_metadata(previous int, has_more bool) ScrollMetadata {
	mut metadata := ScrollMetadata{
		page_name:    p.links.name
		current_page: PageRef(p.current)
	}
	if p.current > 1 {
		metadata.previous_page = PageRef(previous)
	}
	if has_more {
		metadata.next_page = PageRef(p.current + 1)
	}
	return metadata
}

// PageRef names a page: by its number, or by its cursor's text.
pub type PageRef = int | string

// ScrollMetadata names a page's neighbors, for an interface that loads
// the next page as the reader scrolls.
pub struct ScrollMetadata {
pub mut:
	// page_name is the query parameter that carries the page.
	page_name string
	// previous_page is the page before, or none on the first page.
	previous_page ?PageRef
	// current_page is the page shown.
	current_page PageRef
	// next_page is the page after, or none on the last page.
	next_page ?PageRef
}

fn nullable(text ?string) string {
	if value := text {
		return json2.encode[string](value)
	}
	return 'null'
}

fn nullable_int(number ?int) string {
	if value := number {
		return value.str()
	}
	return 'null'
}

// Paginator is one page of items, with the total number of items. Build
// one from a query with paginate, or from your own items with new.
pub struct Paginator[T] {
mut:
	rows  []T
	count i64
	pages Pages
	side  int = 3
}

// new builds a paginator from one page of items and the total number of
// items there are.
pub fn new[T](items []T, total i64, page Page) Paginator[T] {
	return Paginator[T]{
		rows:  items
		count: if total < 0 { 0 } else { total }
		pages: new_pages(page)
	}
}

// items returns the items on the page.
pub fn (p Paginator[T]) items() []T {
	return p.rows
}

// current_page returns the page's number, counting from 1.
pub fn (p Paginator[T]) current_page() int {
	return p.pages.current
}

// last_page returns the number of the last page.
pub fn (p Paginator[T]) last_page() int {
	last := (p.count + i64(p.pages.size) - 1) / i64(p.pages.size)
	return if last < 1 { 1 } else { int(last) }
}

// per_page returns how many items a page holds.
pub fn (p Paginator[T]) per_page() int {
	return p.pages.size
}

// page_name returns the query parameter that carries the page number.
pub fn (p Paginator[T]) page_name() string {
	return p.pages.links.name
}

// total returns how many items there are on all the pages.
pub fn (p Paginator[T]) total() i64 {
	return p.count
}

// has_more_pages reports whether another page follows this one.
pub fn (p Paginator[T]) has_more_pages() bool {
	return p.current_page() < p.last_page()
}

// url returns the URL of a page.
pub fn (p Paginator[T]) url(page int) string {
	return p.pages.url(page)
}

// previous_page_url returns the URL of the page before, or '' on the
// first page.
pub fn (p Paginator[T]) previous_page_url() string {
	return p.pages.previous_url() or { '' }
}

// next_page_url returns the URL of the page after, or '' on the last page.
pub fn (p Paginator[T]) next_page_url() string {
	return p.pages.next_url(p.has_more_pages()) or { '' }
}

// with_query_string returns the paginator with the request's query
// parameters kept in every page URL, so a search or a sort order survives
// from page to page.
pub fn (p Paginator[T]) with_query_string() Paginator[T] {
	mut c := p
	c.pages.links = p.pages.links.with(p.pages.links.request)
	return c
}

// appends returns the paginator with these query parameters in every page
// URL. A parameter with an empty value is left out.
pub fn (p Paginator[T]) appends(values map[string][]string) Paginator[T] {
	mut c := p
	c.pages.links = p.pages.links.with(values)
	return c
}

// with_path returns the paginator with page URLs built from another path.
pub fn (p Paginator[T]) with_path(path string) Paginator[T] {
	mut c := p
	c.pages.links.path = path
	return c
}

// on_each_side returns the paginator with a number of page links on each
// side of the current page.
pub fn (p Paginator[T]) on_each_side(count int) Paginator[T] {
	mut c := p
	c.side = if count < 0 { 0 } else { count }
	return c
}

// Link is one of a paginator's page links: the previous page, a page by
// its number, a gap between distant pages, or the next page.
pub struct Link {
	gap bool
pub:
	// url is the link's URL, or '' for a gap, and for the previous or
	// next link when there is no such page.
	url string
	// label is the text to show: a page number, "...", "« Previous" or
	// "Next »".
	label string
	// page is the number of the page the link leads to, or 0 when it
	// leads nowhere.
	page int
	// active is true for the current page.
	active bool
}

// to_json writes the link as Laravel does.
pub fn (l Link) to_json() string {
	if l.gap {
		return '{"url":null,"label":${json2.encode[string](l.label)},"active":false}'
	}
	label := json2.encode[string](l.label.replace('«', '&laquo;').replace('»', '&raquo;'))
	if l.url == '' {
		return '{"url":null,"label":${label},"page":null,"active":${l.active}}'
	}
	return '{"url":${json2.encode[string](l.url)},"label":${label},"page":${l.page},"active":${l.active}}'
}

// links returns the page links to show: the previous page, the first two
// pages, the pages around the current one, the last two pages and the
// next page, with a gap wherever pages are left out.
pub fn (p Paginator[T]) links() []Link {
	current := p.current_page()
	mut links := [
		Link{
			url:   p.previous_page_url()
			label: '« Previous'
			page:  if current > 1 { current - 1 } else { 0 }
		},
	]
	for i, window in p.windows() {
		if i > 0 {
			links << Link{
				label: '...'
				gap:   true
			}
		}
		for page in window[0] .. window[1] + 1 {
			links << Link{
				url:    p.url(page)
				label:  page.str()
				page:   page
				active: page == current
			}
		}
	}
	links << Link{
		url:   p.next_page_url()
		label: 'Next »'
		page:  if p.has_more_pages() { current + 1 } else { 0 }
	}
	return links
}

// windows returns the runs of pages to link to.
fn (p Paginator[T]) windows() [][]int {
	current := p.current_page()
	last := p.last_page()
	side := p.side
	if last < side * 2 + 8 {
		return [[1, last]]
	}
	window := side + 4
	if current <= window {
		return [[1, window + side], [last - 1, last]]
	}
	if current > last - window {
		return [[1, 2], [last + 1 - (window + side), last]]
	}
	return [[1, 2], [current - side, current + side], [last - 1, last]]
}

// to_json writes the paginator in the shape Laravel applications expect.
pub fn (p Paginator[T]) to_json() string {
	from, to := p.pages.range_of(p.rows.len)
	links := p.links().map(it.to_json()).join(',')
	return '{"current_page":${p.current_page()},"data":${json2.encode(p.rows)},"first_page_url":${json2.encode[string](p.url(1))},"from":${nullable_int(from)},"last_page":${p.last_page()},"last_page_url":${json2.encode[string](p.url(p.last_page()))},"links":[${links}],"next_page_url":${nullable(p.pages.next_url(p.has_more_pages()))},"path":${json2.encode[string](p.pages.links.path)},"per_page":${p.per_page()},"prev_page_url":${nullable(p.pages.previous_url())},"to":${nullable_int(to)},"total":${p.count}}'
}

// scroll_metadata names the page's neighbors.
pub fn (p Paginator[T]) scroll_metadata() ScrollMetadata {
	before := p.current_page() - 1
	return p.pages.scroll_metadata(if before < p.last_page() { before } else { p.last_page() },
		p.has_more_pages())
}

// transform returns a paginator with each item replaced by what a
// function returns for it, and the same pages:
//
//	summaries := pagination.transform(posts, fn (post Post) Summary {
//		return Summary{id: post.id, title: post.title}
//	})
pub fn transform[T, U](p Paginator[T], change fn (item T) U) Paginator[U] {
	return Paginator[U]{
		rows:  p.rows.map(change(it))
		count: p.count
		pages: p.pages
		side:  p.side
	}
}

// SimplePaginator is one page of items without a total, for "Previous"
// and "Next" links on a large table. Build one from a query with
// simple_paginate, or from your own items with simple.
pub struct SimplePaginator[T] {
mut:
	rows  []T
	more  bool
	pages Pages
}

// simple builds a paginator without a total. Pass it one item more than
// the page holds, when there is one, so it knows whether another page
// follows.
pub fn simple[T](items []T, page Page) SimplePaginator[T] {
	pages := new_pages(page)
	more := items.len > pages.size
	return SimplePaginator[T]{
		rows:  if more { items[..pages.size] } else { items }
		more:  more
		pages: pages
	}
}

// items returns the items on the page.
pub fn (p SimplePaginator[T]) items() []T {
	return p.rows
}

// current_page returns the page's number, counting from 1.
pub fn (p SimplePaginator[T]) current_page() int {
	return p.pages.current
}

// per_page returns how many items a page holds.
pub fn (p SimplePaginator[T]) per_page() int {
	return p.pages.size
}

// page_name returns the query parameter that carries the page number.
pub fn (p SimplePaginator[T]) page_name() string {
	return p.pages.links.name
}

// has_more_pages reports whether another page follows this one.
pub fn (p SimplePaginator[T]) has_more_pages() bool {
	return p.more
}

// url returns the URL of a page.
pub fn (p SimplePaginator[T]) url(page int) string {
	return p.pages.url(page)
}

// previous_page_url returns the URL of the page before, or '' on the
// first page.
pub fn (p SimplePaginator[T]) previous_page_url() string {
	return p.pages.previous_url() or { '' }
}

// next_page_url returns the URL of the page after, or '' on the last page.
pub fn (p SimplePaginator[T]) next_page_url() string {
	return p.pages.next_url(p.more) or { '' }
}

// with_query_string returns the paginator with the request's query
// parameters kept in every page URL.
pub fn (p SimplePaginator[T]) with_query_string() SimplePaginator[T] {
	mut c := p
	c.pages.links = p.pages.links.with(p.pages.links.request)
	return c
}

// appends returns the paginator with these query parameters in every page
// URL. A parameter with an empty value is left out.
pub fn (p SimplePaginator[T]) appends(values map[string][]string) SimplePaginator[T] {
	mut c := p
	c.pages.links = p.pages.links.with(values)
	return c
}

// with_path returns the paginator with page URLs built from another path.
pub fn (p SimplePaginator[T]) with_path(path string) SimplePaginator[T] {
	mut c := p
	c.pages.links.path = path
	return c
}

// to_json writes the paginator in the shape Laravel applications expect.
pub fn (p SimplePaginator[T]) to_json() string {
	from, to := p.pages.range_of(p.rows.len)
	return '{"current_page":${p.current_page()},"current_page_url":${json2.encode[string](p.url(p.current_page()))},"data":${json2.encode(p.rows)},"first_page_url":${json2.encode[string](p.url(1))},"from":${nullable_int(from)},"next_page_url":${nullable(p.pages.next_url(p.more))},"path":${json2.encode[string](p.pages.links.path)},"per_page":${p.per_page()},"prev_page_url":${nullable(p.pages.previous_url())},"to":${nullable_int(to)}}'
}

// scroll_metadata names the page's neighbors.
pub fn (p SimplePaginator[T]) scroll_metadata() ScrollMetadata {
	return p.pages.scroll_metadata(p.current_page() - 1, p.more)
}

// transform_simple returns a simple paginator with each item replaced by
// what a function returns for it, and the same pages.
pub fn transform_simple[T, U](p SimplePaginator[T], change fn (item T) U) SimplePaginator[U] {
	return SimplePaginator[U]{
		rows:  p.rows.map(change(it))
		more:  p.more
		pages: p.pages
	}
}
