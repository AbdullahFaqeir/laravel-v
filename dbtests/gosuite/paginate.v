module gosuite

import context
import time
import laravel.db
import laravel.pagination
import laravel.schema

fn paginate_cases() []Case {
	return [
		Case{'paginate counts every row and reads one page', paginate_counts},
		Case{'cursor_paginate uses the returned integer cursor', cursor_integer},
		Case{'cursor_paginate walks tied rows forward and back', cursor_tied_rows},
		Case{'cursor_paginate filters every query of a union', cursor_union},
		Case{'cursor_paginate reads the first page for a value the column refuses', cursor_refused_value},
		Case{'cursor_paginate needs columns without NULL', cursor_without_null},
		Case{"cursor_paginate applies a union query's own limit first", cursor_union_limit},
		Case{'paginate counts a locked query', paginate_locked},
		Case{'cursor_paginate pages text types and JSON paths', cursor_text_and_json},
		Case{'cursor_paginate walks mixed directions forward and back', cursor_mixed_directions},
		Case{'cursor_paginate reads only the page deep in the order on PostgreSQL', cursor_deep_page},
		Case{"paging a joined query reads the ordered table's column", paging_a_joined_query},
	]
}

fn post_titles(posts []Post) []string {
	return posts.map(it.title)
}

fn paginate_counts(ctx context.Context) ! {
	// The page replaces the query's limit, and the count leaves it out.
	posts := db.table('dbtest_posts').order_by('votes').limit(1)

	second := posts.paginate[Post](ctx, pagination.Page{
		number: 2
		size:   2
	})!
	check(post_titles(second.items()) == ['Draft'] && second.total() == 3 && second.last_page() == 2,
		'page 2 holds ${post_titles(second.items())} of ${second.total()} on ${second.last_page()} pages, want [Draft] of 3 on 2')!

	past_the_end := posts.paginate[Post](ctx, pagination.Page{
		number: 9
		size:   2
	})!
	check(past_the_end.items().len == 0 && past_the_end.total() == 3, 'page 9 holds ${past_the_end.items()} of ${past_the_end.total()}, want nothing of 3')!

	groups := db.table('dbtest_posts').select('user_id').group_by('user_id').order_by('user_id').paginate[i64](ctx,
		pagination.Page{
		size: 10
	})!
	check(groups.total() == 1 && groups.items().len == 1, 'grouped rows paginate as ${groups.items()} of ${groups.total()}, want one group')!

	first := posts.simple_paginate[Post](ctx, pagination.Page{
		number: 1
		size:   2
	})!
	check(post_titles(first.items()) == ['Hello', 'Popular'] && first.has_more_pages(),
		'simple page 1 holds ${post_titles(first.items())}, more: ${first.has_more_pages()}')!
	last := posts.simple_paginate[Post](ctx, pagination.Page{
		number: 2
		size:   2
	})!
	check(post_titles(last.items()) == ['Draft'] && !last.has_more_pages(), 'simple page 2 holds ${post_titles(last.items())}, more: ${last.has_more_pages()}')!
}

fn cursor_integer(ctx context.Context) ! {
	votes := db.table('dbtest_posts').select('votes').order_by('votes')
	page := votes.cursor_paginate[int](ctx, pagination.Page{
		size: 1
	})!
	next := votes.cursor_paginate[int](ctx, pagination.Page{
		size:   1
		cursor: page.next_cursor()
	})!
	check(next.items() == [99], 'next page = ${next.items()}, want [99]')!
}

// through_text passes a cursor through its text, as a URL carries it to
// the next request.
fn through_text(cursor pagination.Cursor) !pagination.Cursor {
	if cursor.is_zero() {
		return cursor
	}
	return pagination.parse_cursor(cursor.str())
}

fn cursor_tied_rows(ctx context.Context) ! {
	user := db.table('dbtest_users').value[i64](ctx, 'id')!
	hour := time.hour
	for title, at in {
		'A': published
		'B': published.add(-hour)
		'C': published.add(-hour)
		'D': published.add(hour)
	} {
		insert(ctx, 'dbtest_posts', {
			'user_id':      user
			'title':        title
			'published_at': at
		})!
	}
	mut ids := map[string]i64{}
	for post in db.table('dbtest_posts').get[Post](ctx)! {
		ids[post.title] = post.id
	}

	// Hello, Popular, and A share a time, and B and C share another, so
	// the id decides their order. A and C have larger ids than the posts
	// they tie with.
	posts := db.table('dbtest_posts').where_not_null('published_at').or_where('title',
		'=', 'nothing').latest('published_at').order_by_desc('id')

	mut forward := [][]string{}
	mut page := posts.cursor_paginate[Post](ctx, pagination.Page{
		size: 2
	})!
	for {
		forward << post_titles(page.items())
		if !page.has_more_pages() {
			break
		}
		page = posts.cursor_paginate[Post](ctx, pagination.Page{
			size:   2
			cursor: through_text(page.next_cursor())!
		})!
	}
	check(forward == [['D', 'A'], ['Popular', 'Hello'], ['C', 'B']], 'pages forward are ${forward}')!
	check(page.next_page_url() == '' && !page.on_first_page(), 'the last page links to "${page.next_page_url()}", and is first: ${page.on_first_page()}')!
	last_previous := page.previous_cursor()
	check(last_previous.values['id'] or { pagination.CursorValue(false) } == pagination.CursorValue(ids['C'])
		&& last_previous.before, "the last page's previous cursor is ${last_previous}, want C's values pointing back")!

	mut back := [][]string{}
	for !page.on_first_page() {
		page = posts.cursor_paginate[Post](ctx, pagination.Page{
			size:   2
			cursor: through_text(page.previous_cursor())!
		})!
		back << post_titles(page.items())
		check(page.has_more_pages(), 'page ${post_titles(page.items())} read back has no next page')!
	}
	check(back == [['Popular', 'Hello'], ['D', 'A']], 'pages back are ${back}')!
	first := posts.cursor_paginate[Post](ctx, pagination.Page{
		size: 2
	})!
	check(first.next_page_url().contains('/?cursor='), "the next page's URL is ${first.next_page_url()}")!
}

fn walk_union(ctx context.Context, united db.Query) !([][]string, [][]string) {
	mut forward := [][]string{}
	mut back := [][]string{}
	mut page := united.cursor_paginate[Post](ctx, pagination.Page{
		size: 1
	})!
	for _ in 0 .. 5 {
		forward << post_titles(page.items())
		if !page.has_more_pages() {
			break
		}
		page = united.cursor_paginate[Post](ctx, pagination.Page{
			size:   1
			cursor: page.next_cursor()
		})!
	}
	for _ in 0 .. 5 {
		if page.on_first_page() {
			break
		}
		page = united.cursor_paginate[Post](ctx, pagination.Page{
			size:   1
			cursor: page.previous_cursor()
		})!
		back << post_titles(page.items())
	}
	return forward, back
}

fn cursor_union(ctx context.Context) ! {
	posts := db.table('dbtest_posts').select('id', 'title')
	mut forward, mut back := walk_union(ctx, posts.where('title', '=', 'Popular').union(posts.where('title',
		'<>', 'Popular')).order_by('id'))!
	check(forward == [['Hello'], ['Popular'], ['Draft']], 'pages forward are ${forward}')!
	check(back == [['Popular'], ['Hello']], 'pages back are ${back}')!

	// The limit picks the two posts with the fewest votes before the
	// cursor leaves out the ones before it.
	forward, back = walk_union(ctx, posts.where('title', '=', 'Popular').union(posts.order_by('votes').limit(2)).order_by('id'))!
	check(forward == [['Hello'], ['Popular']], 'pages forward with a limit are ${forward}')!
	check(back == [['Hello']], 'pages back with a limit are ${back}')!
}

struct Token {
	id        string
	issued_on string
}

fn cursor_refused_value(ctx context.Context) ! {
	dialect := db.dialect_of(ctx)!
	uuid := if dialect == .postgres { 'uuid' } else { 'char(36)' }
	db.exec(ctx, 'drop table if exists dbtest_tokens')!
	db.exec(ctx, 'create table dbtest_tokens (id ${uuid} primary key, issued_on date not null)')!
	defer {
		db.exec(ctx, 'drop table if exists dbtest_tokens') or {}
	}
	ids := ['0b5e9c1a-6d0f-4a5b-9a3e-1f2d3c4b5a61', '0b5e9c1a-6d0f-4a5b-9a3e-1f2d3c4b5a62',
		'0b5e9c1a-6d0f-4a5b-9a3e-1f2d3c4b5a63']
	for i, id in ids {
		db.table('dbtest_tokens').insert(ctx, {
			'id':        id
			'issued_on': '2026-11-0${1 + i}'
		})!
	}

	// The rows read both columns into strings, so each cursor value fits
	// its field, but PostgreSQL refuses "abc" as a uuid or a date.
	for columns in [['id'], ['issued_on', 'id']] {
		mut values := map[string]pagination.CursorValue{}
		for column in columns {
			values[column] = pagination.CursorValue('abc')
		}
		cursor := pagination.Cursor{
			values: values
		}
		// In a transaction, the refused query mustn't abort the
		// transaction's later queries.
		db.transaction(ctx, fn [columns, cursor, dialect, ids] (tx context.Context) ! {
			mut query := db.table('dbtest_tokens')
			for column in columns {
				query = query.order_by(column)
			}
			page := query.cursor_paginate[Token](tx, pagination.Page{
				size:   2
				cursor: cursor
			})!
			if dialect == .postgres {
				items := page.items()
				check(items.len == 2 && items[0].id == ids[0] && page.on_first_page(),
					'the cursor ${columns} read ${items}, want the first page')!
			}
			db.table('dbtest_tokens').count(tx)!
		}) or { return error('the cursor ${columns} failed: ${err.msg()}') }
	}
}

struct Titled {
	title string
}

fn cursor_without_null(ctx context.Context) ! {
	posts := db.table('dbtest_posts')
	ten := pagination.Page{
		size: 10
	}
	if _ := posts.latest('published_at').cursor_paginate[Post](ctx, ten) {
		return error('ordering by a column with NULL read a page, want an error')
	} else {
		check(err.msg().contains('NULL'), 'ordering by a column with NULL returned ${err.msg()}, want an error that names NULL')!
	}
	if _ := posts.order_by_raw('votes * 2').cursor_paginate[Post](ctx, ten) {
		return error('a raw order read a page, want an error')
	} else {
		check(err.msg().contains('columns only'), 'a raw order returned ${err.msg()}, want an error')!
	}
	// The page reads its keys itself, so a row needn't hold them.
	by_votes := posts.select('title').order_by('votes')
	titled := by_votes.cursor_paginate[Titled](ctx, pagination.Page{
		size: 2
	})!
	rest := by_votes.cursor_paginate[Titled](ctx, pagination.Page{
		size:   2
		cursor: titled.next_cursor()
	})!
	next_votes := titled.next_cursor().values['votes'] or { pagination.CursorValue(false) }
	check(rest.items().len == 1 && rest.items()[0].title == 'Draft'
		&& next_votes == pagination.CursorValue(i64(99)), 'rows without the ordered column paged to ${rest.items()} after ${titled.next_cursor().values}, want [Draft] after votes 99')!

	// A query without an order pages by id, and a cursor of another
	// order reads the first page.
	other := pagination.Cursor{
		values: {
			'title': pagination.CursorValue('Hello')
		}
	}
	first := posts.cursor_paginate[Post](ctx, pagination.Page{
		size:   2
		cursor: other
	})!
	check(post_titles(first.items()) == ['Hello', 'Popular'] && first.on_first_page(),
		'a cursor of another order read ${post_titles(first.items())}, want the first page')!

	titles_page := posts.select('title').order_by('title').cursor_paginate[string](ctx,
		pagination.Page{
		size: 2
	})!
	next := posts.select('title').order_by('title').cursor_paginate[string](ctx, pagination.Page{
		size:   2
		cursor: titles_page.next_cursor()
	})!
	check(next.items() == ['Popular'], 'single values page as ${titles_page.items()} then ${next.items()}')!
}

struct IdTitle {
	id    i64
	title string
}

fn cursor_union_limit(ctx context.Context) ! {
	posts := db.table('dbtest_posts').select('id', 'title')
	united := posts.where('votes', '<', 100).union(posts.where('votes', '>', 50)).order_by('id')
	two := pagination.Page{
		size: 2
	}
	first := united.cursor_paginate[IdTitle](ctx, two)!
	second := united.cursor_paginate[IdTitle](ctx, pagination.Page{
		size:   2
		cursor: first.next_cursor()
	})!
	check(second.items() == [IdTitle{3, 'Draft'}] && !second.has_more_pages(), 'page 2 holds ${second.items()}, more: ${second.has_more_pages()}, want Draft alone')!

	back := united.cursor_paginate[IdTitle](ctx, pagination.Page{
		size:   2
		cursor: second.previous_cursor()
	})!
	check(back.items() == [IdTitle{1, 'Hello'}, IdTitle{2, 'Popular'}], 'the page before page 2 holds ${back.items()}')!

	nested := posts.where('votes', '>', 400).union(posts.where('votes', '=', 99).union(posts.where('votes',
		'=', 12))).order_by('id')
	page := nested.cursor_paginate[IdTitle](ctx, pagination.Page{
		size:   2
		cursor: first.next_cursor()
	})!
	check(page.items() == [IdTitle{3, 'Draft'}], 'page 2 of a nested union holds ${page.items()}')!
}

fn paginate_locked(ctx context.Context) ! {
	db.transaction(ctx, fn (tx context.Context) ! {
		page := db.table('dbtest_posts').select('title').order_by('id').lock_for_update().paginate[string](tx,
			pagination.Page{
			number: 1
			size:   2
		})!
		check(page.total() == 3 && page.items() == ['Hello', 'Popular'], 'a locked page read ${page.items()} of ${page.total()}, want [Hello Popular] of 3')!
	})!
}

struct Event {
	id         string
	ip_address string
}

fn cursor_text_and_json(ctx context.Context) ! {
	dialect := db.dialect_of(ctx)!
	create(ctx, 'dbtest_cursor_events', fn (mut table schema.Blueprint) {
		table.uuid('id').primary()
		table.ip_address('ip_address')
		table.json('meta')
	})!
	defer {
		schema.drop_if_exists(ctx, 'dbtest_cursor_events') or {}
	}
	ids := ['019a6c1e-0001-7000-8000-000000000001', '019a6c1e-0002-7000-8000-000000000002',
		'019a6c1e-0003-7000-8000-000000000003']
	ips := ['10.0.0.1', '10.0.0.2', '10.0.0.3']
	tiers := ['alpha', 'beta', 'gamma']
	for i in 0 .. ids.len {
		db.table('dbtest_cursor_events').insert(ctx, {
			'id':         ids[i]
			'ip_address': ips[i]
			'meta':       '{"tier":"${tiers[i]}"}'
		})!
	}
	two := pagination.Page{
		size: 2
	}

	// Forward and backward cursor pagination by a uuid primary key.
	by_id := db.table('dbtest_cursor_events').order_by('id')
	first := by_id.cursor_paginate[Event](ctx, two)!
	second := by_id.cursor_paginate[Event](ctx, pagination.Page{
		size:   2
		cursor: pagination.parse_cursor(first.next_cursor().str())!
	})!
	check(second.items().len == 1 && second.items()[0].id == ids[2], 'second page = ${second.items()}, want [${ids[2]}]')!
	back := by_id.cursor_paginate[Event](ctx, pagination.Page{
		size:   2
		cursor: pagination.parse_cursor(second.previous_cursor().str())!
	})!
	check(back.items().len == 2 && back.items()[0].id == ids[0] && back.items()[1].id == ids[1],
		'previous page = ${back.items()}, want the first two')!

	// A malformed uuid cursor falls back to page 1 where the database
	// has a uuid type to refuse it with. V reads a uuid into a string,
	// which holds any text, so elsewhere the cursor is compared as text.
	bad := by_id.cursor_paginate[Event](ctx, pagination.Page{
		size:   2
		cursor: pagination.Cursor{
			values: {
				'id': pagination.CursorValue('not-a-uuid')
			}
		}
	})!
	check(bad.on_first_page(), 'an invalid uuid cursor is not on the first page')!
	if dialect == .postgres {
		check(bad.items().len == 2 && bad.items()[0].id == ids[0], 'an invalid uuid cursor read ${bad.items()}, want the first page')!
	}

	// A single text column pages by its own values.
	by_ip := db.table('dbtest_cursor_events').select('ip_address').order_by('ip_address')
	ip_page := by_ip.cursor_paginate[string](ctx, two)!
	ip_next := by_ip.cursor_paginate[string](ctx, pagination.Page{
		size:   2
		cursor: ip_page.next_cursor()
	})!
	check(ip_next.items() == [ips[2]], 'second page by address = ${ip_next.items()}, want [${ips[2]}]')!
	if dialect == .postgres {
		ip_bad := by_ip.cursor_paginate[string](ctx, pagination.Page{
			size:   2
			cursor: pagination.Cursor{
				values: {
					'ip_address': pagination.CursorValue('not-an-ip')
				}
			}
		})!
		check(ip_bad.on_first_page() && ip_bad.items().len == 2 && ip_bad.items()[0] == ips[0],
			'an invalid address cursor read ${ip_bad.items()}, want the first page')!
	}

	// Ordering by a JSON path works with cursor pagination.
	by_tier := db.table('dbtest_cursor_events').order_by('meta->tier').order_by('id')
	tier_first := by_tier.cursor_paginate[Event](ctx, two)!
	tier_second := by_tier.cursor_paginate[Event](ctx, pagination.Page{
		size:   2
		cursor: tier_first.next_cursor()
	})!
	check(tier_second.items().len == 1 && tier_second.items()[0].id == ids[2], 'second page by JSON path = ${tier_second.items()}, want [${ids[2]}]')!
}

fn cursor_mixed_directions(ctx context.Context) ! {
	create(ctx, 'dbtest_cursor_orders', fn (mut table schema.Blueprint) {
		table.id()
		table.integer('total')
	})!
	defer {
		schema.drop_if_exists(ctx, 'dbtest_cursor_orders') or {}
	}
	for total in [30, 10, 20, 10, 30, 20, 10] {
		insert(ctx, 'dbtest_cursor_orders', {
			'total': total
		})!
	}
	orders := db.table('dbtest_cursor_orders').select('id').order_by('total').order_by_desc('id')
	want := orders.pluck[i64](ctx, 'id')!

	mut forward := []i64{}
	mut page := orders.cursor_paginate[i64](ctx, pagination.Page{
		size: 2
	})!
	for {
		for id in page.items() {
			forward << id
		}
		if !page.has_more_pages() {
			break
		}
		page = orders.cursor_paginate[i64](ctx, pagination.Page{
			size:   2
			cursor: page.next_cursor()
		})!
	}
	check(forward == want, 'pages forward are ${forward}, and the whole order is ${want}')!

	mut back := page.items().clone()
	for !page.on_first_page() {
		page = orders.cursor_paginate[i64](ctx, pagination.Page{
			size:   2
			cursor: page.previous_cursor()
		})!
		mut joined := page.items().clone()
		for id in back {
			joined << id
		}
		back = joined.clone()
	}
	check(back == want, 'pages back are ${back}, and the whole order is ${want}')!
}

struct PlacedOrder {
	id        i64
	placed_at time.Time
	note      string
}

fn cursor_deep_page(ctx context.Context) ! {
	if db.dialect_of(ctx)! != .postgres {
		// Reads PostgreSQL's statistics for the transaction.
		return
	}
	create(ctx, 'dbtest_cursor_orders', fn (mut table schema.Blueprint) {
		table.id()
		table.timestamp('placed_at')
		table.string('note')
		table.index('placed_at', 'id')
	})!
	defer {
		schema.drop_if_exists(ctx, 'dbtest_cursor_orders') or {}
	}
	db.exec(ctx, "insert into dbtest_cursor_orders (placed_at, note) select cast(? as timestamp) + n * interval '1 minute', 'note' from generate_series(1, 10000) as n",
		published)!
	db.exec(ctx, 'analyze dbtest_cursor_orders')!

	// The cursor stands halfway down the newest-first order, past 5,000 rows.
	cursor := pagination.Cursor{
		values: {
			'placed_at': pagination.CursorValue(published.add(5000 * time.minute))
			'id':        pagination.CursorValue(i64(5000))
		}
	}
	db.transaction(ctx, fn [cursor] (tx context.Context) ! {
		page := db.table('dbtest_cursor_orders').latest('placed_at').order_by_desc('id').cursor_paginate[PlacedOrder](tx,
			pagination.Page{
			size:   10
			cursor: cursor
		})!
		items := page.items()
		check(items.len == 10 && items[0].id == 4999 && items[9].id == 4990, 'the page holds ${items.map(it.id)}, want orders 4999 to 4990')!

		read := db.select[i64](tx, 'select seq_tup_read + idx_tup_fetch from pg_stat_xact_user_tables where relname = ?',
			'dbtest_cursor_orders')!
		// The page's 10 rows, the row that shows another page follows, and
		// the cursor's own row, where the scan starts.
		check(read.len == 1 && read[0] <= 12, 'reading a page of 10 read ${read} rows, want 12 rather than the 5,000 before the cursor')!
	})!
}

// joined_authors gives Popular and Draft an author whose id, 50, no post
// has, and returns the posts joined with their authors, so a joined row
// holds the post's id and the author's id under the same name.
fn joined_authors(ctx context.Context) !db.Query {
	db.table('dbtest_users').insert(ctx, {
		'id':    50
		'name':  'Abigail'
		'email': 'abigail@laravel.com'
	})!
	db.table('dbtest_posts').where('id', '>', 1).update(ctx, {
		'user_id': 50
	})!
	return db.table('dbtest_posts').join('dbtest_users', 'dbtest_users.id', '=', 'dbtest_posts.user_id')
}

fn bounded_pages(mut pages db.Pages[Post]) ![][]string {
	mut got := [][]string{}
	for {
		page := pages.next()!
		if page.len == 0 {
			break
		}
		got << post_titles(page)
		if got.len > 3 {
			break
		}
	}
	return got
}

fn paging_a_joined_query(ctx context.Context) ! {
	joined := joined_authors(ctx)!

	mut ascending := joined.chunk_by_id[Post](ctx, 2, 'dbtest_posts.id')
	mut got := bounded_pages(mut ascending)!
	check(got == [['Hello', 'Popular'], ['Draft']], 'ascending pages are ${got}')!
	mut descending := joined.chunk_by_id_desc[Post](ctx, 2, 'dbtest_posts.id')
	got = bounded_pages(mut descending)!
	check(got == [['Draft', 'Popular'], ['Hello']], 'descending pages are ${got}')!
	mut bounded := joined.limit(2).chunk_by_id_desc[Post](ctx, 1, 'dbtest_posts.id')
	got = bounded_pages(mut bounded)!
	check(got == [['Draft'], ['Popular']], 'bounded descending pages are ${got}')!
	mut selected := joined.select('dbtest_posts.title', 'dbtest_posts.id', 'dbtest_users.id').chunk_by_id[Post](ctx,
		2, 'dbtest_posts.id')
	got = bounded_pages(mut selected)!
	check(got == [['Hello', 'Popular'], ['Draft']], 'pages of selected columns are ${got}')!

	two := pagination.Page{
		size: 2
	}
	every := joined.order_by('dbtest_posts.id')
	mut first := every.cursor_paginate[Post](ctx, two)!
	mut next := pagination.parse_cursor(first.next_cursor().str())!
	mut second := every.cursor_paginate[Post](ctx, pagination.Page{
		size:   2
		cursor: next
	})!
	mut back := every.cursor_paginate[Post](ctx, pagination.Page{
		size:   2
		cursor: second.previous_cursor()
	})!
	check(post_titles(first.items()) == ['Hello', 'Popular'] && post_titles(second.items()) == ['Draft']
		&& post_titles(back.items()) == ['Hello', 'Popular'] && back.on_first_page(), 'every column: pages are ${post_titles(first.items())}, ${post_titles(second.items())}, ${post_titles(back.items())}')!
	check(next.values.len == 1 && next.values['dbtest_posts.id'] or { pagination.CursorValue(false) } == pagination.CursorValue(i64(2)),
		'every column: the next cursor is ${next.values}')!

	// The author's id isn't the post's id, though its name is.
	by_author := joined.select('dbtest_posts.*').order_by_desc('dbtest_users.id').order_by('dbtest_posts.id')
	first = by_author.cursor_paginate[Post](ctx, two)!
	next = pagination.parse_cursor(first.next_cursor().str())!
	second = by_author.cursor_paginate[Post](ctx, pagination.Page{
		size:   2
		cursor: next
	})!
	back = by_author.cursor_paginate[Post](ctx, pagination.Page{
		size:   2
		cursor: second.previous_cursor()
	})!
	check(post_titles(first.items()) == ['Popular', 'Draft'] && post_titles(second.items()) == ['Hello']
		&& post_titles(back.items()) == ['Popular', 'Draft'] && back.on_first_page(), "another table's column: pages are ${post_titles(first.items())}, ${post_titles(second.items())}, ${post_titles(back.items())}")!
	check(next.values.len == 2
		&& next.values['dbtest_users.id'] or { pagination.CursorValue(false) } == pagination.CursorValue(i64(50))
		&& next.values['dbtest_posts.id'] or { pagination.CursorValue(false) } == pagination.CursorValue(i64(3)),
		"another table's column: the next cursor is ${next.values}")!
}

fn pagination_of(size int) pagination.Page {
	return pagination.Page{
		size: size
	}
}
