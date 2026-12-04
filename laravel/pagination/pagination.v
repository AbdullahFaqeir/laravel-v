// Module pagination splits a query's rows into pages, with the totals and
// the URLs a page needs to link to its neighbors. A paginator encodes to
// the JSON shape Laravel applications expect: return it with web.json.
module pagination

import net.urllib

// Page says which page to read: its number, how many rows it holds, and
// the URL its links are built from. In a handler, r.page(15) builds one
// from the request.
pub struct Page {
pub:
	number int    = 1
	size   int    = 15
	name   string = 'page' // the query parameter that holds the page number
	path   string // the URL without its query string, such as https://example.com/users
	query  map[string]string // the request's other query parameters, kept in every link
}

// offset returns how many rows come before the page, for a query written
// by hand: `... limit ? offset ?`, page.size, page.offset().
pub fn (p Page) offset() i64 {
	number := if p.number < 1 { 1 } else { p.number }
	size := if p.size < 1 { 1 } else { p.size }
	return i64(number - 1) * i64(size)
}

// url returns the URL of a page number.
pub fn (p Page) url(number int) string {
	mut pairs := []string{}
	mut keys := p.query.keys()
	keys.sort()
	for key in keys {
		if key != p.name {
			pairs << urllib.query_escape(key) + '=' + urllib.query_escape(p.query[key])
		}
	}
	pairs << urllib.query_escape(p.name) + '=' + number.str()
	return p.path + '?' + pairs.join('&')
}

// Link is one entry of a paginator's page links. A gap between page
// numbers has a label of "..." and no URL.
pub struct Link {
pub:
	url    ?string @[json_null]
	label  string
	page   ?int @[omitempty]
	active bool
}

// Paginator is one page of rows, with the total number of rows.
pub struct Paginator[T] {
pub:
	current_page   int
	data           []T
	first_page_url string
	from           ?int @[json_null]
	last_page      int
	last_page_url  string
	links          []Link
	next_page_url  ?string @[json_null]
	path           string
	per_page       int
	prev_page_url  ?string @[json_null]
	to             ?int @[json_null]
	total          i64
}

// SimplePaginator is one page of rows without a total, for "Previous" and
// "Next" links on a large table.
pub struct SimplePaginator[T] {
pub:
	current_page     int
	current_page_url string
	data             []T
	first_page_url   string
	from             ?int @[json_null]
	next_page_url    ?string @[json_null]
	path             string
	per_page         int
	prev_page_url    ?string @[json_null]
	to               ?int @[json_null]
}

fn last_page_of(total i64, size int) int {
	if total <= 0 || size <= 0 {
		return 1
	}
	return int((total + i64(size) - 1) / i64(size))
}

// links_for builds the page links: previous, the first two pages, the
// pages on each side of the current one, the last two pages, and next,
// with a "..." entry for each gap.
fn links_for(page Page, current int, last int, on_each_side int) []Link {
	mut numbers := []int{}
	for n in 1 .. last + 1 {
		if n <= 2 || n > last - 2 || (n >= current - on_each_side && n <= current + on_each_side) {
			numbers << n
		}
	}
	mut links := [
		Link{
			url:   if current > 1 { ?string(page.url(current - 1)) } else { ?string(none) }
			label: '&laquo; Previous'
			page:  if current > 1 { ?int(current - 1) } else { ?int(none) }
		},
	]
	mut previous := 0
	for n in numbers {
		if n - previous > 1 {
			links << Link{
				label: '...'
			}
		}
		links << Link{
			url:    ?string(page.url(n))
			label:  n.str()
			page:   ?int(n)
			active: n == current
		}
		previous = n
	}
	links << Link{
		url:   if current < last { ?string(page.url(current + 1)) } else { ?string(none) }
		label: 'Next &raquo;'
		page:  if current < last { ?int(current + 1) } else { ?int(none) }
	}
	return links
}

// new builds a paginator from one page of rows and the total row count.
pub fn new[T](items []T, total i64, page Page) Paginator[T] {
	return with_links[T](items, total, page, 3)
}

// with_links is new with a chosen number of page links on each side of the
// current page.
pub fn with_links[T](items []T, total i64, page Page, on_each_side int) Paginator[T] {
	current := if page.number < 1 { 1 } else { page.number }
	last := last_page_of(total, page.size)
	first_row := (current - 1) * page.size + 1
	return Paginator[T]{
		current_page:   current
		data:           items
		first_page_url: page.url(1)
		from:           if items.len > 0 { ?int(first_row) } else { ?int(none) }
		last_page:      last
		last_page_url:  page.url(last)
		links:          links_for(page, current, last, on_each_side)
		next_page_url:  if current < last { ?string(page.url(current + 1)) } else { ?string(none) }
		path:           page.path
		per_page:       page.size
		prev_page_url:  if current > 1 { ?string(page.url(current - 1)) } else { ?string(none) }
		to:             if items.len > 0 { ?int(first_row + items.len - 1) } else { ?int(none) }
		total:          total
	}
}

// simple builds a paginator without a total. Pass it one row more than the
// page holds, when there is one, so it knows whether another page follows.
pub fn simple[T](items []T, page Page) SimplePaginator[T] {
	current := if page.number < 1 { 1 } else { page.number }
	more := items.len > page.size
	shown := if more { items[..page.size] } else { items }
	first_row := (current - 1) * page.size + 1
	return SimplePaginator[T]{
		current_page:     current
		current_page_url: page.url(current)
		data:             shown
		first_page_url:   page.url(1)
		from:             if shown.len > 0 { ?int(first_row) } else { ?int(none) }
		next_page_url:    if more { ?string(page.url(current + 1)) } else { ?string(none) }
		path:             page.path
		per_page:         page.size
		prev_page_url:    if current > 1 { ?string(page.url(current - 1)) } else { ?string(none) }
		to:               if shown.len > 0 { ?int(first_row + shown.len - 1) } else { ?int(none) }
	}
}

// items returns the rows on the current page.
pub fn (p Paginator[T]) items() []T {
	return p.data
}

// has_more_pages reports whether another page follows this one.
pub fn (p Paginator[T]) has_more_pages() bool {
	return p.current_page < p.last_page
}

pub fn (p SimplePaginator[T]) items() []T {
	return p.data
}

pub fn (p SimplePaginator[T]) has_more_pages() bool {
	return p.next_page_url != none
}
